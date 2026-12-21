import SwiftUI
import UniformTypeIdentifiers

struct MainHostRootView: View {
    @ObservedObject private var lockManager = AppLockManager.shared
    @ObservedObject private var store = CatalogStore.shared
    @ObservedObject private var appearance = AppearanceSettings.shared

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
                    Label("Игры", systemImage: "gamecontroller.fill")
                }
                .tag(0)

            DiagnosticsView()
                .tabItem {
                    Label("Настройки", systemImage: "gearshape.fill")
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
                classicTabButton(index: 0, title: "Игры", icon: "gamecontroller.fill")
                classicTabButton(index: 1, title: "Настройки", icon: "gearshape.fill")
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

struct LibraryView: View {
    @ObservedObject private var store = CatalogStore.shared

    @State private var showFilePicker = false
    @State private var showFolderPicker = false
    @State private var pendingPickedURL: URL?
    @State private var settingsGame: GameEntry?
    @State private var renameTarget: GameEntry?
    @State private var renameText = ""

    @State private var isImporting = false
    @State private var importProgress: Double = 0
    @State private var importStatus: String = ""

    @State private var mismatchPrecheck: ImportPrecheckResult?
    @State private var alertMessage: String?

    private let columns = [
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14),
    ]

    private var appDisplayTitle: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String) ?? "Ren2iOS"
    }

    private var supportedArchiveTypes: [UTType] {
        var types: [UTType] = [.zip, .archive]
        for ext in ["apk", "xapk", "apks", "obb"] {
            if let ut = UTType(filenameExtension: ext) {
                types.append(ut)
            }
        }
        types.append(.item)
        return types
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
                                                renameTarget = game
                                                renameText = game.title
                                            } label: {
                                                Label("Переименовать", systemImage: "pencil")
                                            }

                                            Button {
                                                settingsGame = game
                                            } label: {
                                                Label("Настройки / Обложка", systemImage: "slider.horizontal.3")
                                            }

                                            Menu("Клавиатура") {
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
                                                Label("Удалить", systemImage: "trash")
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
                            showFilePicker = true
                        } label: {
                            Label("Импорт файла (.apk / .zip)", systemImage: "doc.zipper")
                        }
                        Button {
                            showFolderPicker = true
                        } label: {
                            Label("Импорт папки", systemImage: "folder")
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
        .sheet(isPresented: $showFilePicker, onDismiss: {
            if let url = pendingPickedURL {
                pendingPickedURL = nil
                handlePickedURL(url)
            }
        }) {
            DocumentPickerWrapper(types: supportedArchiveTypes, asCopy: false) { url in
                pendingPickedURL = url
            }
        }
        .sheet(isPresented: $showFolderPicker, onDismiss: {
            if let url = pendingPickedURL {
                pendingPickedURL = nil
                handlePickedURL(url)
            }
        }) {
            DocumentPickerWrapper(types: [.folder], asCopy: false) { url in
                pendingPickedURL = url
            }
        }
        .sheet(item: $settingsGame) { game in
            GameSettingsSheet(game: game) {
                settingsGame = nil
            }
        }
        .alert(
            mismatchPrecheck?.mismatchAlertTitle ?? "Несовместимая версия Ren'Py",
            isPresented: Binding(
                get: { mismatchPrecheck != nil },
                set: { if !$0 { mismatchPrecheck = nil } }
            )
        ) {
            Button("Отмена", role: .cancel) {
                mismatchPrecheck = nil
            }
            Button("Всё равно импортировать") {
                if let pre = mismatchPrecheck {
                    mismatchPrecheck = nil
                    startImport(precheck: pre)
                }
            }
        } message: {
            Text(mismatchPrecheck?.mismatchWarningMessage ?? "")
        }
        .alert("Переименовать", isPresented: Binding(
            get: { renameTarget != nil },
            set: { if !$0 { renameTarget = nil } }
        )) {
            TextField("Название", text: $renameText)
            Button("Отмена", role: .cancel) { renameTarget = nil }
            Button("Сохранить") {
                if let target = renameTarget {
                    try? store.renameGame(id: target.id, newTitle: renameText)
                }
                renameTarget = nil
            }
        }
        .alert("Ошибка", isPresented: Binding(
            get: { alertMessage != nil },
            set: { if !$0 { alertMessage = nil } }
        )) {
            Button("ОК", role: .cancel) { alertMessage = nil }
        } message: {
            Text(alertMessage ?? "")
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
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "gamecontroller.fill")
                .font(.system(size: 52))
                .foregroundColor(Color.white.opacity(0.28))
            Text("Библиотека пуста")
                .font(.headline)
                .foregroundColor(.white)
            Text("Нажми «+», чтобы импортировать .apk, .zip или распакованную папку игры из «Файлов».")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 36)
            Spacer()
        }
    }

    private func handlePickedURL(_ url: URL) {
        isImporting = true
        importProgress = 0.02
        importStatus = "Анализ пакета..."

        Task.detached(priority: .userInitiated) {
            do {
                let pre = try GameImporter.shared.precheck(url: url)
                await MainActor.run {
                    if pre.isMismatch {
                        self.isImporting = false
                        self.mismatchPrecheck = pre
                    } else {
                        self.startImport(precheck: pre)
                    }
                }
            } catch {
                await MainActor.run {
                    self.isImporting = false
                    self.alertMessage = error.localizedDescription
                }
            }
        }
    }

    private func startImport(precheck: ImportPrecheckResult) {
        isImporting = true
        importProgress = 0.05
        importStatus = "Импорт \(precheck.suggestedTitle)..."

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
                }
            } catch {
                await MainActor.run {
                    self.isImporting = false
                    self.alertMessage = error.localizedDescription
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
