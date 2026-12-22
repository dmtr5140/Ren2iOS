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
                summary: LocalizationManager.translateSync(
                    "embedded.mobileprovision не найден (unsigned или симулятор)",
                    "embedded.mobileprovision not found (unsigned or simulator)"
                )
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
                summary: LocalizationManager.translateSync(
                    "Не удалось распарсить Entitlements из embedded.mobileprovision",
                    "Failed to parse Entitlements from embedded.mobileprovision"
                )
            )
        }

        let entitlements = plist["Entitlements"] as? [String: Any] ?? [:]
        let groups = entitlements["com.apple.security.application-groups"] as? [String] ?? []

        if groups.isEmpty {
            return ProvisioningDiagnosticReport(
                provisioningFound: true,
                applicationGroups: [],
                groupTests: [],
                summary: LocalizationManager.translateSync(
                    "Профиль найден, но com.apple.security.application-groups отсутствует",
                    "Provisioning profile found, but com.apple.security.application-groups is absent"
                )
            )
        }

        let fm = FileManager.default
        let tests: [AppGroupDiagnostic] = groups.map { groupId in
            guard let containerURL = fm.containerURL(forSecurityApplicationGroupIdentifier: groupId) else {
                return AppGroupDiagnostic(
                    id: groupId,
                    containerPath: nil,
                    writable: false,
                    note: LocalizationManager.translateSync(
                        "containerURL == nil (нет доступа или несовпадающий профиль)",
                        "containerURL == nil (no access or mismatched profile)"
                    )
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
                    note: LocalizationManager.translateSync("Запись успешна", "Write succeeded")
                )
            } catch {
                return AppGroupDiagnostic(
                    id: groupId,
                    containerPath: containerURL.path,
                    writable: false,
                    note: LocalizationManager.translateSync(
                        "Ошибка записи: \(error.localizedDescription)",
                        "Write error: \(error.localizedDescription)"
                    )
                )
            }
        }

        let anyWritable = tests.contains { $0.writable }
        let summary = anyWritable
            ? LocalizationManager.translateSync(
                "Сертификат/профиль поддерживает App Group (\(groups.count) шт., запись проверена)",
                "Certificate/profile supports App Group (\(groups.count), write verified)"
            )
            : LocalizationManager.translateSync(
                "App Group указаны в профиле, но запись в контейнер недоступна",
                "App Group listed in profile, but container write failed"
            )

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
