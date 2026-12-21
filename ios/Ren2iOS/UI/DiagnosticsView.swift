import SwiftUI
import UIKit

struct DiagnosticsView: View {
    @ObservedObject private var store = CatalogStore.shared
    @ObservedObject private var appearance = AppearanceSettings.shared

    @State private var report: ProvisioningDiagnosticReport?
    @State private var copiedBadge = false

    private var engineVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "Ren2iOSEngineVersion") as? String) ?? "unknown"
    }

    private var pyMajor: Int {
        (Bundle.main.object(forInfoDictionaryKey: "Ren2iOSPythonMajor") as? Int) ?? 0
    }

    private var sdlMajor: Int {
        (Bundle.main.object(forInfoDictionaryKey: "Ren2iOSSdlMajor") as? Int) ?? 0
    }

    private var bundleId: String {
        Bundle.main.bundleIdentifier ?? "unknown"
    }

    var body: some View {
        NavigationView {
            List {
#if !REN2IOS_LEGACY && compiler(>=6.2)
                if #available(iOS 26.0, *) {
                    Section(
                        header: Text("Оформление"),
                        footer: Text("Использует стиль Liquid Glass на iOS 26+.")
                    ) {
                        Toggle("Liquid Glass", isOn: $appearance.liquidGlassEnabled)
                    }
                }
#endif

                Section(header: Text("Хост Ren2iOS")) {
                    row("Bundle ID", bundleId)
                    row("Ren'Py", engineVersion)
                    row("Python", pyMajor == 2 ? "2.7" : (pyMajor == 3 ? "3.12" : "unknown"))
                    row("SDL", "SDL\(sdlMajor)")
                }

                Section(header: Text("App Group и Provisioning")) {
                    if let report {
                        Text(report.summary)
                            .font(.subheadline)
                        if report.applicationGroups.isEmpty {
                            Text("Список com.apple.security.application-groups пуст.")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        } else {
                            ForEach(report.groupTests) { test in
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(test.id)
                                            .font(.caption.monospaced())
                                        Spacer()
                                        Text(test.writable ? "OK" : "FAIL")
                                            .font(.caption.bold())
                                            .foregroundColor(test.writable ? .green : .orange)
                                    }
                                    Text(test.note)
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                }
                            }
                        }
                    }
                }

                Section(header: Text("Логи игр (log.txt / traceback.txt)")) {
                    let logs = store.latestGameLogs()
                    if logs.isEmpty {
                        Text("Логов пока нет. Запусти любую игру хотя бы один раз.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(logs, id: \.gameId) { item in
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text(item.gameTitle)
                                        .font(.headline)
                                    Spacer()
                                    Button("Скопировать лог") {
                                        let combined = [
                                            "=== \(item.gameTitle) ===",
                                            item.tracebackText.map { "--- traceback.txt ---\n\($0)" } ?? "",
                                            item.logText.map { "--- log.txt ---\n\($0)" } ?? "",
                                        ]
                                        .filter { !$0.isEmpty }
                                        .joined(separator: "\n\n")
                                        UIPasteboard.general.string = combined
                                        copiedBadge = true
                                    }
                                    .font(.caption)
                                }
                                if let tb = item.tracebackText, !tb.isEmpty {
                                    Text(String(tb.suffix(2500)))
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundColor(.orange)
                                }
                                if let log = item.logText, !log.isEmpty {
                                    Text(String(log.suffix(2500)))
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundColor(.secondary)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
            }
            .navigationTitle("Настройки")
            .navigationBarTitleDisplayMode(.large)
            .onAppear {
                report = ProvisioningInspector.inspect()
            }
            .alert("Скопировано", isPresented: $copiedBadge) {
                Button("ОК", role: .cancel) {}
            } message: {
                Text("Лог игры скопирован в буфер обмена.")
            }
        }
        .navigationViewStyle(.stack)
        .preferredColorScheme(.dark)
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(value)
                .foregroundColor(.secondary)
                .font(.subheadline.monospaced())
        }
    }
}
