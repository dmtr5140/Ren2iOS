import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct GameSettingsSheet: View {
    let game: GameEntry
    let onDismiss: () -> Void

    @ObservedObject private var store = CatalogStore.shared
    @ObservedObject private var l10n = LocalizationManager.shared
    @State private var titleText: String = ""
    @State private var keyboardMode: KeyboardMode = .auto
    @State private var uiLayoutMode: UILayoutMode = .auto
    @State private var isImportingSaves = false
    @State private var showResetConfirm = false
    @State private var showDeleteConfirm = false
    @State private var statusMessage: String?
    @State private var errorMessage: String?

    private var currentGame: GameEntry {
        store.games.first(where: { $0.id == game.id }) ?? game
    }

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text(l10n.t("Название", "Title"))) {
                    TextField(l10n.t("Название игры", "Game title"), text: $titleText)
                }

                Section(header: Text(l10n.t("Обложка", "Cover"))) {
                    Button(l10n.t("Выбрать из Фото", "Choose from Photos")) {
                        NativePickerPresenter.shared.pickPhoto { data in
                            if let data {
                                try? store.saveCover(for: game.id, rawImageData: data)
                            }
                        }
                    }
                    Button(l10n.t("Выбрать из Файлов", "Choose from Files")) {
                        NativePickerPresenter.shared.pickFiles(types: [.image], asCopy: true) { url in
                            guard let url else { return }
                            defer { GameImporter.shared.cleanupTempImportIfNeeded(url: url) }
                            if let data = try? Data(contentsOf: url) {
                                try? store.saveCover(for: game.id, rawImageData: data)
                            }
                        }
                    }
                }

                Section(
                    header: Text(l10n.t("Экранная клавиатура", "On-Screen Keyboard")),
                    footer: Text(l10n.t(
                        "«Авто» включает кнопку клавиатуры для PC-игр и скрывает для APK.",
                        "\"Auto\" shows the keyboard overlay for PC games and hides it for APK."
                    ))
                ) {
                    Picker(l10n.t("Режим", "Mode"), selection: $keyboardMode) {
                        ForEach(KeyboardMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Section(
                    header: Text(l10n.t("Интерфейс игры", "Game UI Layout")),
                    footer: Text(l10n.t(
                        "«Авто» отключает phone-масштабирование для PC-игр, чтобы текст и меню не съезжали за рамку диалогового окна.",
                        "\"Auto\" uses desktop/tablet layout for PC games so dialogue text and menus do not overflow their boxes."
                    ))
                ) {
                    Picker(l10n.t("Разметка", "Layout"), selection: $uiLayoutMode) {
                        ForEach(UILayoutMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Section(
                    header: Text(l10n.t("Данные и сохранения", "Data & Saves")),
                    footer: Text(l10n.t(
                        "Можно импортировать .zip с сохранениями, отдельные .save / persistent или папку saves. Сброс удаляет только сохранения, кэш и логи — файлы самой игры остаются.",
                        "Import a .zip of saves, individual .save / persistent files, or a saves folder. Reset clears only saves, cache, and logs while keeping game files intact."
                    ))
                ) {
                    Button {
                        NativePickerPresenter.shared.pickFiles(types: [.item], asCopy: true) { url in
                            guard let url else { return }
                            importSaves(from: url, cleanupCopy: true)
                        }
                    } label: {
                        HStack {
                            Text(l10n.t("Импортировать сохранения (файл / .zip)", "Import Saves (File / .zip)"))
                            Spacer()
                            if isImportingSaves {
                                ProgressView()
                            }
                        }
                    }
                    .disabled(isImportingSaves)

                    Button(l10n.t("Импортировать сохранения (папка)", "Import Saves (Folder)")) {
                        NativePickerPresenter.shared.pickFolder { outcome in
                            switch outcome {
                            case .picked(let url):
                                importSaves(from: url, cleanupCopy: false)
                            case .cancelled:
                                break
                            case .failed(let msg):
                                errorMessage = msg
                            }
                        }
                    }
                    .disabled(isImportingSaves)

                    Button(role: .destructive) {
                        showResetConfirm = true
                    } label: {
                        Text(l10n.t("Сбросить сохранения и кэш", "Reset Saves & Cache"))
                    }
                    .disabled(isImportingSaves)
                }

                Section(header: Text(l10n.t("Информация", "Info"))) {
                    HStack {
                        Text(l10n.t("Источник", "Source"))
                        Spacer()
                        Text(currentGame.source.badgeText)
                            .foregroundColor(.secondary)
                    }
                    HStack {
                        Text(l10n.t("Движок", "Engine"))
                        Spacer()
                        Text(currentGame.engineHint)
                            .foregroundColor(.secondary)
                    }
                    HStack {
                        Text(l10n.t("Размер на диске", "Disk Size"))
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount: currentGame.containerBytes, countStyle: .file))
                            .foregroundColor(.secondary)
                    }
                }

                Section {
                    Button(role: .destructive) {
                        showDeleteConfirm = true
                    } label: {
                        HStack {
                            Spacer()
                            Text(l10n.t("Удалить игру и сохранения", "Delete Game & Saves"))
                            Spacer()
                        }
                    }
                }

                if let statusMessage {
                    Section {
                        Text(statusMessage)
                            .foregroundColor(.green)
                            .font(.caption)
                    }
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundColor(.red)
                            .font(.caption)
                    }
                }
            }
            .navigationTitle(l10n.t("Настройки игры", "Game Settings"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(l10n.t("Отмена", "Cancel")) { onDismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(l10n.t("Сохранить", "Save")) {
                        do {
                            try store.renameGame(id: game.id, newTitle: titleText)
                            try store.setKeyboardMode(id: game.id, mode: keyboardMode)
                            try store.setUILayoutMode(id: game.id, mode: uiLayoutMode)
                            onDismiss()
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
                }
            }
            .onAppear {
                titleText = game.title
                keyboardMode = game.keyboardMode
                uiLayoutMode = game.uiLayoutMode
            }
            .alert(l10n.t("Сбросить данные игры?", "Reset Game Data?"), isPresented: $showResetConfirm) {
                Button(l10n.t("Сбросить", "Reset"), role: .destructive) {
                    errorMessage = nil
                    statusMessage = nil
                    do {
                        try store.resetGameData(id: game.id)
                        statusMessage = l10n.t(
                            "Сохранения, кэш и логи игры очищены.",
                            "Game saves, cache, and logs cleared."
                        )
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
                Button(l10n.t("Отмена", "Cancel"), role: .cancel) {}
            } message: {
                Text(l10n.t(
                    "Будут удалены все сохранения, persistent, кэш и логи для «\(currentGame.title)». Сами файлы игры останутся на месте.",
                    "All saves, persistent data, cache, and logs for \"\(currentGame.title)\" will be deleted. Game files themselves remain intact."
                ))
            }
            .alert(l10n.t("Удалить «\(game.title)»?", "Delete \"\(game.title)\"?"), isPresented: $showDeleteConfirm) {
                Button(l10n.t("Удалить", "Delete"), role: .destructive) {
                    do {
                        try store.deleteGame(id: game.id)
                        onDismiss()
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
                Button(l10n.t("Отмена", "Cancel"), role: .cancel) {}
            } message: {
                Text(l10n.t(
                    "Будут удалены игровые файлы, сохранения и обложка из зашифрованного хранилища.",
                    "Game files, saves, and cover art will be permanently removed from the encrypted vault."
                ))
            }
        }
        .preferredColorScheme(.dark)
    }

    private func importSaves(from url: URL, cleanupCopy: Bool) {
        isImportingSaves = true
        errorMessage = nil
        statusMessage = nil
        let savesDir = store.containerURL(for: game.id).appendingPathComponent("saves", isDirectory: true)
        Task {
            defer {
                if cleanupCopy {
                    GameImporter.shared.cleanupTempImportIfNeeded(url: url)
                }
                isImportingSaves = false
            }
            do {
                let count = try await GameImporter.shared.importSaves(from: url, to: savesDir)
                try store.updateContainerSize(id: game.id)
                statusMessage = l10n.t(
                    "Импортировано файлов сохранений: \(count)",
                    "Imported save files: \(count)"
                )
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
