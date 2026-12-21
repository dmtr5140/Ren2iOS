import Foundation

struct AppGroupDiagnostic: Identifiable {
    let id: String
    let containerPath: String?
    let writable: Bool
    let note: String
}

struct ProvisioningDiagnosticReport {
    let provisioningFound: Bool
    let applicationGroups: [String]
    let groupTests: [AppGroupDiagnostic]
    let summary: String
}

/// Inspects embedded.mobileprovision for App Group entitlements and verifies container write access.
enum ProvisioningInspector {
    static func inspect() -> ProvisioningDiagnosticReport {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision") else {
            return ProvisioningDiagnosticReport(
                provisioningFound: false,
                applicationGroups: [],
                groupTests: [],
                summary: "embedded.mobileprovision не найден (unsigned или симулятор)"
            )
        }

        guard let raw = try? Data(contentsOf: url),
              let plistData = extractPlistData(from: raw),
              let plist = try? PropertyListSerialization.propertyList(
                  from: plistData,
                  options: [],
                  format: nil
              ) as? [String: Any]
        else {
            return ProvisioningDiagnosticReport(
                provisioningFound: true,
                applicationGroups: [],
                groupTests: [],
                summary: "Не удалось распарсить Entitlements из embedded.mobileprovision"
            )
        }

        let entitlements = plist["Entitlements"] as? [String: Any] ?? [:]
        let groups = entitlements["com.apple.security.application-groups"] as? [String] ?? []

        if groups.isEmpty {
            return ProvisioningDiagnosticReport(
                provisioningFound: true,
                applicationGroups: [],
                groupTests: [],
                summary: "Профиль найден, но com.apple.security.application-groups отсутствует"
            )
        }

        let fm = FileManager.default
        let tests: [AppGroupDiagnostic] = groups.map { groupId in
            guard let containerURL = fm.containerURL(forSecurityApplicationGroupIdentifier: groupId) else {
                return AppGroupDiagnostic(
                    id: groupId,
                    containerPath: nil,
                    writable: false,
                    note: "containerURL == nil (нет доступа или несовпадающий профиль)"
                )
            }
            let probe = containerURL.appendingPathComponent(".ren2ios_probe_\(UUID().uuidString)")
            do {
                try Data("ok".utf8).write(to: probe, options: [.atomic])
                try fm.removeItem(at: probe)
                return AppGroupDiagnostic(
                    id: groupId,
                    containerPath: containerURL.path,
                    writable: true,
                    note: "Запись успешна"
                )
            } catch {
                return AppGroupDiagnostic(
                    id: groupId,
                    containerPath: containerURL.path,
                    writable: false,
                    note: "Ошибка записи: \(error.localizedDescription)"
                )
            }
        }

        let anyWritable = tests.contains { $0.writable }
        let summary = anyWritable
            ? "Сертификат/профиль поддерживает App Group (\(groups.count) шт., запись проверена)"
            : "App Group указаны в профиле, но запись в контейнер недоступна"

        return ProvisioningDiagnosticReport(
            provisioningFound: true,
            applicationGroups: groups,
            groupTests: tests,
            summary: summary
        )
    }

    private static func extractPlistData(from cmsData: Data) -> Data? {
        let startMarker = Data("<plist".utf8)
        let endMarker = Data("</plist>".utf8)
        guard let startRange = cmsData.range(of: startMarker),
              let endRange = cmsData.range(of: endMarker, in: startRange.lowerBound..<cmsData.endIndex)
        else {
            return nil
        }
        return cmsData.subdata(in: startRange.lowerBound..<endRange.upperBound)
    }
}
