import PhotosUI
import UIKit
import UniformTypeIdentifiers

enum FilePickOutcome {
    case picked(URL)
    case cancelled
    case failed(String)
}

/// Presents UIKit document/photo pickers, clipboard file import, and alerts directly
/// without iOS 15 SwiftUI multi-sheet or auto-dismiss completion bugs.
@MainActor
final class NativePickerPresenter: NSObject {
    static let shared = NativePickerPresenter()

    private var activeCoordinator: AnyObject?

    private override init() {
        super.init()
    }

    func pickArchiveCopy(completion: @escaping (FilePickOutcome) -> Void) {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.data], asCopy: true)
        picker.allowsMultipleSelection = false
        picker.shouldShowFileExtensions = true
        presentDocumentPicker(picker, completion: completion)
    }

    func pickArchiveClassicImport(completion: @escaping (FilePickOutcome) -> Void) {
        let utis = ["public.data", "public.zip-archive", "public.archive", "public.item"]
        let picker = UIDocumentPickerViewController(documentTypes: utis, in: .import)
        picker.allowsMultipleSelection = false
        picker.shouldShowFileExtensions = true
        presentDocumentPicker(picker, completion: completion)
    }

    func pickFolder(completion: @escaping (FilePickOutcome) -> Void) {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
        picker.allowsMultipleSelection = false
        presentDocumentPicker(picker, completion: completion)
    }

    func pickFiles(types: [UTType], asCopy: Bool, completion: @escaping (URL?) -> Void) {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: asCopy)
        picker.allowsMultipleSelection = false
        picker.shouldShowFileExtensions = true
        presentDocumentPicker(picker) { outcome in
            switch outcome {
            case .picked(let url):
                completion(url)
            case .cancelled, .failed:
                completion(nil)
            }
        }
    }

    func pasteFileFromClipboard(completion: @escaping (FilePickOutcome) -> Void) {
        let pb = UIPasteboard.general

        if let directURL = pb.url, directURL.isFileURL {
            if let copied = copyToPasteStaging(sourceURL: directURL, fallbackName: directURL.lastPathComponent) {
                completion(.picked(copied))
                return
            }
        }

        let providers = pb.itemProviders
        let preferredTypes = [
            UTType.zip.identifier,
            UTType.archive.identifier,
            UTType.fileURL.identifier,
            UTType.data.identifier,
            UTType.item.identifier,
        ]

        if let provider = providers.first(where: { p in
            preferredTypes.contains(where: { p.hasItemConformingToTypeIdentifier($0) }) || !p.registeredTypeIdentifiers.isEmpty
        }) {
            let chosenType = preferredTypes.first(where: { provider.hasItemConformingToTypeIdentifier($0) })
                ?? provider.registeredTypeIdentifiers.first
                ?? UTType.data.identifier
            let suggestedName = provider.suggestedName

            provider.loadFileRepresentation(forTypeIdentifier: chosenType) { url, error in
                if let url {
                    let filename = Self.resolvedFilename(url: url, suggestedName: suggestedName)
                    if let staged = Self.copyToPasteStagingStatic(sourceURL: url, fallbackName: filename) {
                        DispatchQueue.main.async {
                            completion(.picked(staged))
                        }
                        return
                    }
                }
                provider.loadDataRepresentation(forTypeIdentifier: chosenType) { data, dataError in
                    if let data, !data.isEmpty {
                        let baseName = (suggestedName?.isEmpty == false ? suggestedName! : "clipboard-game")
                        let filename = baseName.contains(".") ? baseName : "\(baseName).zip"
                        if let staged = Self.writeDataToPasteStaging(data: data, filename: filename) {
                            DispatchQueue.main.async {
                                completion(.picked(staged))
                            }
                            return
                        }
                    }
                    let msg = dataError?.localizedDescription ?? error?.localizedDescription
                        ?? LocalizationManager.translateSync(
                            "Не удалось прочитать файл из буфера обмена.",
                            "Failed to read file from clipboard."
                        )
                    DispatchQueue.main.async {
                        completion(.failed(msg))
                    }
                }
            }
            return
        }

        for typeId in preferredTypes {
            if let data = pb.data(forPasteboardType: typeId), !data.isEmpty {
                if let staged = Self.writeDataToPasteStaging(data: data, filename: "clipboard-game.zip") {
                    completion(.picked(staged))
                    return
                }
            }
        }

        completion(.failed(LocalizationManager.translateSync(
            "В буфере обмена нет файла. В «Файлах» зажмите .zip или .apk, нажмите «Скопировать», затем вернитесь сюда.",
            "No file in clipboard. In Files, long-press a .zip or .apk, tap Copy, then return here."
        )))
    }

    func pickPhoto(completion: @escaping (Data?) -> Void) {
        var config = PHPickerConfiguration(photoLibrary: .shared())
        config.selectionLimit = 1
        config.filter = .images
        let picker = PHPickerViewController(configuration: config)
        let coordinator = PhotoCoordinator { [weak self] data in
            self?.activeCoordinator = nil
            completion(data)
        }
        picker.delegate = coordinator
        activeCoordinator = coordinator
        presentViewController(picker) { [weak self] in
            self?.activeCoordinator = nil
            completion(nil)
        }
    }

    func promptRename(currentTitle: String, completion: @escaping (String?) -> Void) {
        let alert = UIAlertController(
            title: LocalizationManager.translateSync("Переименовать", "Rename"),
            message: nil,
            preferredStyle: .alert
        )
        alert.addTextField { tf in
            tf.text = currentTitle
            tf.placeholder = LocalizationManager.translateSync("Название игры", "Game title")
            tf.clearButtonMode = .whileEditing
        }
        alert.addAction(UIAlertAction(title: LocalizationManager.translateSync("Отмена", "Cancel"), style: .cancel) { _ in
            completion(nil)
        })
        alert.addAction(UIAlertAction(title: LocalizationManager.translateSync("Сохранить", "Save"), style: .default) { _ in
            let text = alert.textFields?.first?.text
            completion(text)
        })
        presentViewController(alert) {
            completion(nil)
        }
    }

    private func presentDocumentPicker(
        _ picker: UIDocumentPickerViewController,
        completion: @escaping (FilePickOutcome) -> Void
    ) {
        let coordinator = DocumentCoordinator { [weak self] outcome in
            self?.activeCoordinator = nil
            completion(outcome)
        }
        picker.delegate = coordinator
        activeCoordinator = coordinator
        presentViewController(picker) { [weak self] in
            self?.activeCoordinator = nil
            completion(.failed(LocalizationManager.translateSync(
                "Не удалось открыть экран выбора файлов.",
                "Failed to present file picker."
            )))
        }
    }

    private func presentViewController(_ vc: UIViewController, onNoPresenter: @escaping () -> Void) {
        // Dispatch to next runloop tick so SwiftUI Menu / popover dismissal completes first on iOS 15.
        DispatchQueue.main.async { [weak self] in
            guard let presenter = self?.topmostViewController() else {
                onNoPresenter()
                return
            }
            presenter.present(vc, animated: true)
        }
    }

    private func topmostViewController() -> UIViewController? {
        var root = Ren2iOSLauncher.shared.currentRootViewController
        if root == nil {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            let activeScene = scenes.first(where: {
                $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive
            }) ?? scenes.first

            let windows = activeScene?.windows ?? UIApplication.shared.windows
            root = windows.first(where: { $0.isKeyWindow && !$0.isHidden })?.rootViewController
                ?? windows.first(where: { !$0.isHidden && $0.rootViewController != nil })?.rootViewController
        }

        var current = root
        while let presented = current?.presentedViewController {
            current = presented
        }
        return current
    }

    private func copyToPasteStaging(sourceURL: URL, fallbackName: String) -> URL? {
        Self.copyToPasteStagingStatic(sourceURL: sourceURL, fallbackName: fallbackName)
    }

    private nonisolated static func resolvedFilename(url: URL, suggestedName: String?) -> String {
        let candidate = url.lastPathComponent
        if !candidate.isEmpty, candidate.contains(".") {
            return candidate
        }
        if let suggestedName, !suggestedName.isEmpty {
            return suggestedName.contains(".") ? suggestedName : "\(suggestedName).zip"
        }
        return candidate.isEmpty ? "clipboard-game.zip" : candidate
    }

    private nonisolated static func copyToPasteStagingStatic(sourceURL: URL, fallbackName: String) -> URL? {
        let fm = FileManager.default
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer { if accessed { sourceURL.stopAccessingSecurityScopedResource() } }

        let dir = fm.temporaryDirectory
            .appendingPathComponent("ren2ios-paste", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent(fallbackName.isEmpty ? "clipboard-game.zip" : fallbackName)
        try? fm.removeItem(at: dest)
        do {
            try fm.copyItem(at: sourceURL, to: dest)
            return dest
        } catch {
            return nil
        }
    }

    private nonisolated static func writeDataToPasteStaging(data: Data, filename: String) -> URL? {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory
            .appendingPathComponent("ren2ios-paste", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent(filename)
        do {
            try data.write(to: dest, options: .atomic)
            return dest
        } catch {
            return nil
        }
    }

    private final class DocumentCoordinator: NSObject, UIDocumentPickerDelegate {
        private let completion: (FilePickOutcome) -> Void
        private var finished = false

        init(completion: @escaping (FilePickOutcome) -> Void) {
            self.completion = completion
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if let first = urls.first {
                finish(controller: controller, outcome: .picked(first))
            } else {
                finish(controller: controller, outcome: .failed(LocalizationManager.translateSync(
                    "Система не передала выбранный файл.",
                    "System did not return the selected file."
                )))
            }
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            finish(controller: controller, outcome: .cancelled)
        }

        private func finish(controller: UIDocumentPickerViewController, outcome: FilePickOutcome) {
            guard !finished else { return }
            finished = true
            // Do NOT gate completion on dismiss's completion block: on iOS 15 UIDocumentPickerViewController
            // starts dismissing itself before calling delegate, so dismiss(completion:) can be dropped.
            if !controller.isBeingDismissed && controller.presentingViewController != nil {
                controller.dismiss(animated: true, completion: nil)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [completion] in
                completion(outcome)
            }
        }
    }

    private final class PhotoCoordinator: NSObject, PHPickerViewControllerDelegate {
        private let completion: (Data?) -> Void
        private var finished = false

        init(completion: @escaping (Data?) -> Void) {
            self.completion = completion
        }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            guard !finished else { return }
            finished = true

            let finishWithData: (Data?) -> Void = { [completion] data in
                if !picker.isBeingDismissed && picker.presentingViewController != nil {
                    picker.dismiss(animated: true, completion: nil)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    completion(data)
                }
            }

            guard let provider = results.first?.itemProvider,
                  provider.canLoadObject(ofClass: UIImage.self)
            else {
                finishWithData(nil)
                return
            }

            provider.loadObject(ofClass: UIImage.self) { obj, _ in
                let data = (obj as? UIImage)?.jpegData(compressionQuality: 0.9)
                DispatchQueue.main.async {
                    finishWithData(data)
                }
            }
        }
    }
}
