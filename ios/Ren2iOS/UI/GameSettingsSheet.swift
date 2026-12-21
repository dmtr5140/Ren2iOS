import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct GameSettingsSheet: View {
    let game: GameEntry
    let onDismiss: () -> Void

    @ObservedObject private var store = CatalogStore.shared
    @State private var titleText: String = ""
    @State private var keyboardMode: KeyboardMode = .auto
    @State private var showPhotoPicker = false
    @State private var showCoverFilePicker = false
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
                        showPhotoPicker = true
                    }
                    Button("Выбрать из Файлов") {
                        showCoverFilePicker = true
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
            .sheet(isPresented: $showPhotoPicker) {
                CoverPhotoPicker { data in
                    if let data {
                        try? store.saveCover(for: game.id, rawImageData: data)
                    }
                }
            }
            .sheet(isPresented: $showCoverFilePicker) {
                DocumentPickerWrapper(types: [.image], asCopy: false) { url in
                    guard let url else { return }
                    let accessed = url.startAccessingSecurityScopedResource()
                    defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                    if let data = try? Data(contentsOf: url) {
                        try? store.saveCover(for: game.id, rawImageData: data)
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

struct CoverPhotoPicker: UIViewControllerRepresentable {
    let onPicked: (Data?) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPicked: onPicked)
    }

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration(photoLibrary: .shared())
        config.selectionLimit = 1
        config.filter = .images
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {}

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let onPicked: (Data?) -> Void

        init(onPicked: @escaping (Data?) -> Void) {
            self.onPicked = onPicked
        }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            picker.dismiss(animated: true)
            guard let provider = results.first?.itemProvider,
                  provider.canLoadObject(ofClass: UIImage.self)
            else {
                onPicked(nil)
                return
            }
            provider.loadObject(ofClass: UIImage.self) { obj, _ in
                let data = (obj as? UIImage)?.jpegData(compressionQuality: 0.9)
                DispatchQueue.main.async {
                    self.onPicked(data)
                }
            }
        }
    }
}

struct DocumentPickerWrapper: UIViewControllerRepresentable {
    let types: [UTType]
    let asCopy: Bool
    let onPicked: (URL?) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPicked: onPicked)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: asCopy)
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPicked: (URL?) -> Void

        init(onPicked: @escaping (URL?) -> Void) {
            self.onPicked = onPicked
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onPicked(urls.first)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onPicked(nil)
        }
    }
}
