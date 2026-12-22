import SwiftUI
import UIKit

struct DiagnosticsView: View {
    @ObservedObject private var store = CatalogStore.shared
    @ObservedObject private var appearance = AppearanceSettings.shared
    @ObservedObject private var l10n = LocalizationManager.shared

    @State private var report: ProvisioningDiagnosticReport?
    @State private var copiedBadge = false

    private var appDisplayName: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String) ?? "Ren2iOS"
    }

    private var appShortVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.0"
    }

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
                Section(header: Text(l10n.t("Язык / Language", "Language"))) {
                    Picker(l10n.t("Язык интерфейса", "App Language"), selection: $l10n.selectedLanguageRaw) {
                        ForEach(AppLanguage.allCases) { lang in
                            Text(lang.displayName(isRussian: l10n.isRussian)).tag(lang.rawValue)
                        }
                    }
                    .pickerStyle(.segmented)
                }

#if !REN2IOS_LEGACY && compiler(>=6.2)
                if #available(iOS 26.0, *) {
                    Section(
                        header: Text(l10n.t("Оформление", "Appearance")),
                        footer: Text(l10n.t(
                            "Использует стиль Liquid Glass на iOS 26+.",
                            "Uses the Liquid Glass style on iOS 26+."
                        ))
                    ) {
                        Toggle("Liquid Glass", isOn: $appearance.liquidGlassEnabled)
                    }
                }
#endif

                Section(header: Text(l10n.t("Хост Ren2iOS", "Ren2iOS Host"))) {
                    row("Bundle ID", bundleId)
                    row("Ren'Py", engineVersion)
                    row("Python", pyMajor == 2 ? "2.7" : (pyMajor == 3 ? "3.12" : "unknown"))
                    row("SDL", "SDL\(sdlMajor)")
                }

                Section(header: Text(l10n.t("App Group и Provisioning", "App Group & Provisioning"))) {
                    if let report {
                        Text(report.summary)
                            .font(.subheadline)
                        if report.applicationGroups.isEmpty {
                            Text(l10n.t(
                                "Список com.apple.security.application-groups пуст.",
                                "com.apple.security.application-groups is empty."
                            ))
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

                Section(header: Text(l10n.t("Логи игр (log.txt / traceback.txt)", "Game Logs (log.txt / traceback.txt)"))) {
                    let logs = store.latestGameLogs()
                    if logs.isEmpty {
                        Text(l10n.t(
                            "Логов пока нет. Запусти любую игру хотя бы один раз.",
                            "No logs yet. Launch any game at least once."
                        ))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(logs, id: \.gameId) { item in
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text(item.gameTitle)
                                        .font(.headline)
                                    Spacer()
                                    Button(l10n.t("Скопировать лог", "Copy Log")) {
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

                Section(header: Text(l10n.t("О программе", "About"))) {
                    NavigationLink {
                        AboutAppView(
                            appDisplayName: appDisplayName,
                            appShortVersion: appShortVersion,
                            engineVersion: engineVersion,
                            pyMajor: pyMajor,
                            sdlMajor: sdlMajor,
                            bundleId: bundleId
                        )
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "info.circle.fill")
                                .font(.title2)
                                .foregroundColor(Color(red: 0.45, green: 0.50, blue: 0.98))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(appDisplayName)
                                    .font(.subheadline.weight(.semibold))
                                Text("\(l10n.t("Версия", "Version")) \(appShortVersion) • Ren'Py \(engineVersion)")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
            .navigationTitle(l10n.t("Настройки", "Settings"))
            .navigationBarTitleDisplayMode(.large)
            .onAppear {
                report = ProvisioningInspector.inspect()
            }
            .onChange(of: l10n.selectedLanguageRaw) { _ in
                report = ProvisioningInspector.inspect()
            }
            .alert(l10n.t("Скопировано", "Copied"), isPresented: $copiedBadge) {
                Button(l10n.t("ОК", "OK"), role: .cancel) {}
            } message: {
                Text(l10n.t("Лог игры скопирован в буфер обмена.", "Game log copied to clipboard."))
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

private struct AboutAppView: View {
    @ObservedObject private var l10n = LocalizationManager.shared

    let appDisplayName: String
    let appShortVersion: String
    let engineVersion: String
    let pyMajor: Int
    let sdlMajor: Int
    let bundleId: String

    var body: some View {
        List {
            Section {
                VStack(spacing: 10) {
                    Image(systemName: "gamecontroller.fill")
                        .font(.system(size: 44))
                        .foregroundColor(Color(red: 0.48, green: 0.53, blue: 0.99))
                        .padding(14)
                        .background(Color.white.opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))

                    Text(appDisplayName)
                        .font(.title2.bold())

                    Text("\(l10n.t("Версия", "Version")) \(appShortVersion) • Ren'Py \(engineVersion)")
                        .font(.subheadline)
                        .foregroundColor(.secondary)

                    Text(l10n.t(
                        "Личный автономный Ren'Py-плеер для iOS (sideload). Все игры, сохранения и обложки хранятся строго локально на устройстве без телеметрии и сетевых запросов.",
                        "Personal offline Ren'Py player for iOS (sideload). All games, saves, and covers stay strictly local on your device with zero telemetry or network requests."
                    ))
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.top, 2)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            }

            Section(header: Text(l10n.t("Технические сведения", "Technical Details"))) {
                detailRow(l10n.t("Движок", "Engine"), "Ren'Py \(engineVersion)")
                detailRow("Python", pyMajor == 2 ? "2.7" : (pyMajor == 3 ? "3.12" : "unknown"))
                detailRow("SDL", "SDL\(sdlMajor)")
                detailRow("Bundle ID", bundleId)
            }

            Section(header: Text(l10n.t("Возможности и приватность", "Features & Privacy"))) {
                Label(
                    l10n.t(
                        "Импорт .apk, .zip, .xapk/.apks/.obb и папок game/",
                        "Imports .apk, .zip, .xapk/.apks/.obb & game/ folders"
                    ),
                    systemImage: "doc.zipper"
                )
                .font(.subheadline)
                Label(
                    l10n.t(
                        "Шифрование каталога и обложек: AES-256-GCM + Keychain",
                        "Encrypted catalog & covers: AES-256-GCM + Keychain"
                    ),
                    systemImage: "lock.shield"
                )
                .font(.subheadline)
                Label(
                    l10n.t(
                        "Блокировка Face ID / Touch ID и заглушка App Switcher",
                        "Face ID / Touch ID lock & App Switcher privacy shield"
                    ),
                    systemImage: "faceid"
                )
                .font(.subheadline)
                Label(
                    l10n.t(
                        "Оверлей клавиатуры и автоповорот в горизонтальный режим",
                        "Keyboard overlay & automatic landscape lock for games"
                    ),
                    systemImage: "keyboard"
                )
                .font(.subheadline)
            }

            if let repoURL = URL(string: "https://github.com/dmtr5140/Ren2iOS") {
                Section(header: Text(l10n.t("Исходный код", "Source Code"))) {
                    Link(destination: repoURL) {
                        HStack {
                            Label("GitHub — dmtr5140/Ren2iOS", systemImage: "chevron.left.forwardslash.chevron.right")
                            Spacer()
                            Image(systemName: "arrow.up.right.square")
                                .foregroundColor(.secondary)
                        }
                    }
                }
            }
        }
        .navigationTitle(l10n.t("О программе", "About"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func detailRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(value)
                .foregroundColor(.secondary)
                .font(.subheadline.monospaced())
        }
    }
}
