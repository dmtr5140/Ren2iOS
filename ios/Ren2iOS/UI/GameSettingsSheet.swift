import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct GameSettingsSheet: View {
    let game: GameEntry
    let onDismiss: () -> Void

    @ObservedObject private var store = CatalogStore.shared
    @State private var titleText: String = ""
    @State private var keyboardMode: KeyboardMode = .auto
    @State private var showDeleteConfirm = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("Название")) {
                    TextField("Название игры", text: $titleText)
                }

                Section(header: Text("Обложка")) {
                    Button("Выбрать из Фото") {
                        NativePickerPresenter.shared.pickPhoto { data in
                            if let data {
                                try? store.saveCover(for: game.id, rawImageData: data)
                            }
                        }
                    }
                    Button("Выбрать из Файлов") {
                        NativePickerPresenter.shared.pickFiles(types: [.image], asCopy: false) { url in
                            guard let url else { return }
                            let accessed = url.startAccessingSecurityScopedResource()
                            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                            if let data = try? Data(contentsOf: url) {
                                try? store.saveCover(for: game.id, rawImageData: data)
                            }
                        }
                    }
                }

                Section(
                    header: Text("Экранная клавиатура"),
                    footer: Text("«Авто» включает кнопку клавиатуры для PC-игр и скрывает для APK.")
                ) {
                    Picker("Режим", selection: $keyboardMode) {
                        ForEach(KeyboardMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Section(header: Text("Информация")) {
                    HStack {
                        Text("Источник")
                        Spacer()
                        Text(game.source.badgeText)
                            .foregroundColor(.secondary)
                    }
                    HStack {
                        Text("Движок")
                        Spacer()
                        Text(game.engineHint)
                            .foregroundColor(.secondary)
                    }
                    HStack {
                        Text("Размер на диске")
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount: game.containerBytes, countStyle: .file))
                            .foregroundColor(.secondary)
                    }
                }

                Section {
                    Button(role: .destructive) {
                        showDeleteConfirm = true
                    } label: {
                        HStack {
                            Spacer()
                            Text("Удалить игру и сохранения")
                            Spacer()
                        }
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
            .navigationTitle("Настройки игры")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { onDismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Сохранить") {
                        do {
                            try store.renameGame(id: game.id, newTitle: titleText)
                            try store.setKeyboardMode(id: game.id, mode: keyboardMode)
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
            }
            .alert("Удалить «\(game.title)»?", isPresented: $showDeleteConfirm) {
                Button("Удалить", role: .destructive) {
                    do {
                        try store.deleteGame(id: game.id)
                        onDismiss()
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
                Button("Отмена", role: .cancel) {}
            } message: {
                Text("Будут удалены игровые файлы, сохранения и обложка из зашифрованного хранилища.")
            }
        }
        .preferredColorScheme(.dark)
    }
}
