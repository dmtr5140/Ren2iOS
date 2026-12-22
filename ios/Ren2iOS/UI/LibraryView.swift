import SwiftUI
import UniformTypeIdentifiers

struct MainHostRootView: View {
    @ObservedObject private var lockManager = AppLockManager.shared
    @ObservedObject private var store = CatalogStore.shared
    @ObservedObject private var appearance = AppearanceSettings.shared
    @ObservedObject private var l10n = LocalizationManager.shared

    @State private var selectedTab: Int = 0

    var body: some View {
        Group {
            if !lockManager.isUnlocked {
                LockOverlayView(lockManager: lockManager)
            } else {
                authenticatedTabs
                    .onAppear {
                        store.load()
                    }
            }
        }
        .preferredColorScheme(.dark)
    }

    @ViewBuilder
    private var authenticatedTabs: some View {
#if !REN2IOS_LEGACY && compiler(>=6.2)
        if #available(iOS 26.0, *), !appearance.liquidGlassEnabled {
            classicTabFallback
        } else {
            nativeTabView
        }
#else
        nativeTabView
#endif
    }

    private var nativeTabView: some View {
        TabView(selection: $selectedTab) {
            LibraryView()
                .tabItem {
                    Label(l10n.t("Игры", "Games"), systemImage: "gamecontroller.fill")
                }
                .tag(0)

            DiagnosticsView()
                .tabItem {
                    Label(l10n.t("Настройки", "Settings"), systemImage: "gearshape.fill")
                }
                .tag(1)
        }
    }

    private var classicTabFallback: some View {
        VStack(spacing: 0) {
            Group {
                if selectedTab == 0 {
                    LibraryView()
                } else {
                    DiagnosticsView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()
                .background(Color.white.opacity(0.14))

            HStack(spacing: 0) {
                classicTabButton(index: 0, title: l10n.t("Игры", "Games"), icon: "gamecontroller.fill")
                classicTabButton(index: 1, title: l10n.t("Настройки", "Settings"), icon: "gearshape.fill")
            }
            .padding(.top, 8)
            .padding(.bottom, 6)
            .background(Color(red: 0.08, green: 0.09, blue: 0.13))
        }
    }

    private func classicTabButton(index: Int, title: String, icon: String) -> some View {
        let isActive = selectedTab == index
        return Button {
            selectedTab = index
        } label: {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 19, weight: .medium))
                Text(title)
                    .font(.caption2.weight(.medium))
            }
            .foregroundColor(isActive ? Color(red: 0.45, green: 0.50, blue: 0.98) : Color.white.opacity(0.55))
            .frame(maxWidth: .infinity)
        }
    }
}

private enum LibraryAlertItem: Identifiable {
    case mismatch(ImportPrecheckResult)
    case error(String)

    var id: String {
        switch self {
        case .mismatch(let pre): return "mismatch-\(pre.sourceURL.path)"
        case .error(let msg): return "err-\(msg)"
        }
    }
}

struct LibraryView: View {
    @ObservedObject private var store = CatalogStore.shared
    @ObservedObject private var pendingImports = PendingImportManager.shared
    @ObservedObject private var l10n = LocalizationManager.shared

    @State private var settingsGame: GameEntry?

    @State private var isImporting = false
    @State private var importProgress: Double = 0
    @State private var importStatus: String = ""

    @State private var activeAlert: LibraryAlertItem?

    private let columns = [
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14),
    ]

    private var appDisplayTitle: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String) ?? "Ren2iOS"
    }

    var body: some View {
        NavigationView {
            ZStack {
                Color(red: 0.06, green: 0.07, blue: 0.10)
                    .ignoresSafeArea()

                VStack(spacing: 0) {
                    if isImporting {
                        importProgressBanner
                    }

                    if store.games.isEmpty && !isImporting {
                        emptyStateView
                    } else {
                        ScrollView {
                            LazyVGrid(columns: columns, spacing: 14) {
                                ForEach(store.games) { game in
                                    GameCardView(game: game)
                                        .onTapGesture {
                                            Ren2iOSLauncher.shared.launch(game: game)
                                        }
                                        .contextMenu {
                                            Button {
                                                NativePickerPresenter.shared.promptRename(currentTitle: game.title) { newName in
                                                    if let newName {
                                                        try? store.renameGame(id: game.id, newTitle: newName)
                                                    }
                                                }
                                            } label: {
                                                Label(l10n.t("Переименовать", "Rename"), systemImage: "pencil")
                                            }

                                            Button {
                                                settingsGame = game
                                            } label: {
                                                Label(l10n.t("Настройки / Обложка", "Settings / Cover"), systemImage: "slider.horizontal.3")
                                            }

                                            Menu(l10n.t("Клавиатура", "Keyboard")) {
                                                ForEach(KeyboardMode.allCases) { mode in
                                                    Button {
                                                        try? store.setKeyboardMode(id: game.id, mode: mode)
                                                    } label: {
                                                        if game.keyboardMode == mode {
                                                            Label(mode.displayName, systemImage: "checkmark")
                                                        } else {
                                                            Text(mode.displayName)
                                                        }
                                                    }
                                                }
                                            }

                                            Button(role: .destructive) {
                                                try? store.deleteGame(id: game.id)
                                            } label: {
                                                Label(l10n.t("Удалить", "Delete"), systemImage: "trash")
                                            }
                                        }
                                }
                            }
                            .padding(16)
                        }
                    }
                }
            }
            .navigationTitle(appDisplayTitle)
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        Button {
                            NativePickerPresenter.shared.pickArchiveCopy { handlePickOutcome($0) }
                        } label: {
                            Label(l10n.t("Выбрать файл (.zip / .apk)", "Choose File (.zip / .apk)"), systemImage: "doc.zipper")
                        }
                        Button {
                            NativePickerPresenter.shared.pickArchiveClassicImport { handlePickOutcome($0) }
                        } label: {
                            Label(l10n.t("Классический выбор (старые iOS)", "Classic Picker (older iOS)"), systemImage: "doc.badge.plus")
                        }
                        Button {
                            NativePickerPresenter.shared.pasteFileFromClipboard { handlePickOutcome($0) }
                        } label: {
                            Label(l10n.t("Вставить из буфера обмена", "Paste from Clipboard"), systemImage: "doc.on.clipboard")
                        }
                        Button {
                            NativePickerPresenter.shared.pickFolder { handlePickOutcome($0) }
                        } label: {
                            Label(l10n.t("Выбрать папку игры", "Choose Game Folder"), systemImage: "folder")
                        }
                    } label: {
                        Image(systemName: "plus")
                            .font(.title3.weight(.semibold))
                    }
                    .disabled(isImporting)
                }
            }
        }
        .navigationViewStyle(.stack)
        .onAppear {
            PendingImportManager.shared.scanDocumentsInbox()
            consumePendingImportIfReady()
        }
        .onChange(of: pendingImports.pendingQueueVersion) { _ in
            consumePendingImportIfReady()
        }
        .sheet(item: $settingsGame) { game in
            GameSettingsSheet(game: game) {
                settingsGame = nil
            }
        }
        .alert(item: $activeAlert) { item in
            switch item {
            case .mismatch(let pre):
                return Alert(
                    title: Text(pre.mismatchAlertTitle),
                    message: Text(pre.mismatchWarningMessage),
                    primaryButton: .default(Text(l10n.t("Всё равно импортировать", "Import Anyway"))) {
                        startImport(precheck: pre)
                    },
                    secondaryButton: .cancel(Text(l10n.t("Отмена", "Cancel"))) {
                        GameImporter.shared.cleanupTempImportIfNeeded(url: pre.sourceURL)
                        consumePendingImportIfReady()
                    }
                )
            case .error(let msg):
                return Alert(
                    title: Text(l10n.t("Ошибка", "Error")),
                    message: Text(msg),
                    dismissButton: .cancel(Text(l10n.t("ОК", "OK"))) {
                        consumePendingImportIfReady()
                    }
                )
            }
        }
    }

    private var importProgressBanner: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(importStatus)
                    .font(.caption.weight(.medium))
                    .foregroundColor(.white)
                Spacer()
                Text("\(Int(importProgress * 100))%")
                    .font(.caption.monospacedDigit())
                    .foregroundColor(.secondary)
            }
            ProgressView(value: importProgress)
                .tint(Color(red: 0.45, green: 0.50, blue: 0.98))
        }
        .padding(12)
        .ren2iosGlassCard(
            cornerRadius: 12,
            fallbackColor: Color.white.opacity(0.08)
        )
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    private var emptyStateView: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "gamecontroller.fill")
                .font(.system(size: 52))
                .foregroundColor(Color.white.opacity(0.28))
            Text(l10n.t("Библиотека пуста", "Library Is Empty"))
                .font(.headline)
                .foregroundColor(.white)
            Text(l10n.t("Выбери .zip / .apk любым удобным способом:", "Choose a .zip / .apk using any method:"))
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)

            VStack(spacing: 10) {
                Button {
                    NativePickerPresenter.shared.pickArchiveCopy { handlePickOutcome($0) }
                } label: {
                    Label(l10n.t("Выбрать файл (.zip / .apk)", "Choose File (.zip / .apk)"), systemImage: "doc.zipper")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.white)
                        .frame(maxWidth: 280)
                        .padding(.vertical, 12)
                        .background(Color(red: 0.38, green: 0.43, blue: 0.94))
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }

                Button {
                    NativePickerPresenter.shared.pickArchiveClassicImport { handlePickOutcome($0) }
                } label: {
                    Label(l10n.t("Классический выбор (старые iOS)", "Classic Picker (older iOS)"), systemImage: "doc.badge.plus")
                        .font(.subheadline.weight(.medium))
                        .foregroundColor(.white)
                        .frame(maxWidth: 280)
                        .padding(.vertical, 10)
                        .background(Color.white.opacity(0.10))
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }

                Button {
                    NativePickerPresenter.shared.pasteFileFromClipboard { handlePickOutcome($0) }
                } label: {
                    Label(l10n.t("Вставить файл из буфера", "Paste File from Clipboard"), systemImage: "doc.on.clipboard")
                        .font(.subheadline.weight(.medium))
                        .foregroundColor(.white)
                        .frame(maxWidth: 280)
                        .padding(.vertical, 10)
                        .background(Color.white.opacity(0.10))
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }

                Button {
                    NativePickerPresenter.shared.pickFolder { handlePickOutcome($0) }
                } label: {
                    Label(l10n.t("Выбрать папку игры", "Choose Game Folder"), systemImage: "folder")
                        .font(.subheadline.weight(.medium))
                        .foregroundColor(.white.opacity(0.85))
                        .frame(maxWidth: 280)
                        .padding(.vertical, 10)
                        .background(Color.white.opacity(0.07))
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
            .disabled(isImporting)
            .padding(.top, 4)

            Text(l10n.t(
                "Также можно открыть архив в «Файлах» → «Поделиться» → Ren2iOS.",
                "You can also open an archive in Files → Share → Ren2iOS."
            ))
                .font(.caption)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 36)
                .padding(.top, 4)
            Spacer()
        }
    }

    private func handlePickOutcome(_ outcome: FilePickOutcome) {
        switch outcome {
        case .picked(let url):
            handlePickedURL(url)
        case .cancelled:
            break
        case .failed(let message):
            activeAlert = .error(message)
        }
    }

    private func consumePendingImportIfReady() {
        guard !isImporting, activeAlert == nil, let nextURL = PendingImportManager.shared.dequeueNext() else {
            return
        }
        handlePickedURL(nextURL)
    }

    private func handlePickedURL(_ url: URL) {
        isImporting = true
        importProgress = 0.02
        importStatus = l10n.t("Анализ пакета...", "Analyzing package...")

        Task.detached(priority: .userInitiated) {
            do {
                let pre = try GameImporter.shared.precheck(url: url)
                await MainActor.run {
                    if pre.isMismatch {
                        self.isImporting = false
                        self.activeAlert = .mismatch(pre)
                    } else {
                        self.startImport(precheck: pre)
                    }
                }
            } catch {
                GameImporter.shared.cleanupTempImportIfNeeded(url: url)
                await MainActor.run {
                    self.isImporting = false
                    self.activeAlert = .error(error.localizedDescription)
                }
            }
        }
    }

    private func startImport(precheck: ImportPrecheckResult) {
        isImporting = true
        importProgress = 0.05
        importStatus = l10n.t("Импорт \(precheck.suggestedTitle)...", "Importing \(precheck.suggestedTitle)...")

        Task.detached(priority: .userInitiated) {
            do {
                _ = try await GameImporter.shared.importGame(precheck: precheck) { progress, msg in
                    Task { @MainActor in
                        self.importProgress = progress
                        self.importStatus = msg
                    }
                }
                await MainActor.run {
                    self.isImporting = false
                    self.consumePendingImportIfReady()
                }
            } catch {
                await MainActor.run {
                    self.isImporting = false
                    self.activeAlert = .error(error.localizedDescription)
                }
            }
        }
    }
}

private struct GameCardView: View {
    let game: GameEntry
    @ObservedObject private var store = CatalogStore.shared

    private var initials: String {
        let words = game.title.split(separator: " ")
        let chars = words.prefix(2).compactMap { $0.first }
        if chars.isEmpty { return "RN" }
        return String(chars).uppercased()
    }

    private var gradientColors: [Color] {
        let hash = abs(game.id.uuidString.hashValue)
        let palettes: [[Color]] = [
            [Color(red: 0.22, green: 0.26, blue: 0.56), Color(red: 0.12, green: 0.14, blue: 0.28)],
            [Color(red: 0.36, green: 0.20, blue: 0.48), Color(red: 0.16, green: 0.10, blue: 0.26)],
            [Color(red: 0.16, green: 0.34, blue: 0.44), Color(red: 0.08, green: 0.16, blue: 0.24)],
            [Color(red: 0.44, green: 0.24, blue: 0.24), Color(red: 0.20, green: 0.10, blue: 0.14)],
        ]
        return palettes[hash % palettes.count]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topTrailing) {
                if let img = store.loadCoverImage(for: game.id) {
                    Image(uiImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(height: 135)
                        .clipped()
                } else {
                    LinearGradient(
                        colors: gradientColors,
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    .frame(height: 135)
                    .overlay(
                        Text(initials)
                            .font(.system(size: 32, weight: .bold, design: .rounded))
                            .foregroundColor(Color.white.opacity(0.85))
                    )
                }

                Text(game.source.badgeText)
                    .font(.caption2.bold())
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .foregroundColor(game.source == .apk ? Color.green : Color.cyan)
                    .ren2iosGlassCapsule(fallbackColor: Color.black.opacity(0.65))
                    .padding(8)
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            Text(game.title)
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.white)
                .lineLimit(2)

            HStack {
                Text(ByteCountFormatter.string(fromByteCount: game.containerBytes, countStyle: .file))
                    .font(.caption2)
                    .foregroundColor(.secondary)
                Spacer()
                if game.effectiveKeyboardEnabled {
                    Image(systemName: "keyboard")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }
        }
        .padding(10)
        .ren2iosGlassCard(
            cornerRadius: 14,
            fallbackColor: Color(red: 0.11, green: 0.13, blue: 0.18),
            interactive: true
        )
    }
}
