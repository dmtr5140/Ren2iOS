import PhotosUI
import UIKit
import UniformTypeIdentifiers

/// Presents UIKit document/photo pickers and alerts directly from the topmost UIViewController,
/// avoiding iOS 15 SwiftUI multi-sheet / representation dismissal bugs.
@MainActor
final class NativePickerPresenter: NSObject {
    static let shared = NativePickerPresenter()

    private var activeCoordinator: AnyObject?

    private override init() {
        super.init()
    }

    func pickFiles(types: [UTType], asCopy: Bool, completion: @escaping (URL?) -> Void) {
        guard let presenter = topmostViewController() else {
            completion(nil)
            return
        }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: asCopy)
        picker.allowsMultipleSelection = false
        let coordinator = DocumentCoordinator { [weak self] url in
            self?.activeCoordinator = nil
            completion(url)
        }
        picker.delegate = coordinator
        activeCoordinator = coordinator
        presenter.present(picker, animated: true)
    }

    func pickPhoto(completion: @escaping (Data?) -> Void) {
        guard let presenter = topmostViewController() else {
            completion(nil)
            return
        }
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
        presenter.present(picker, animated: true)
    }

    func promptRename(currentTitle: String, completion: @escaping (String?) -> Void) {
        guard let presenter = topmostViewController() else {
            completion(nil)
            return
        }
        let alert = UIAlertController(title: "Переименовать", message: nil, preferredStyle: .alert)
        alert.addTextField { tf in
            tf.text = currentTitle
            tf.placeholder = "Название игры"
            tf.clearButtonMode = .whileEditing
        }
        alert.addAction(UIAlertAction(title: "Отмена", style: .cancel) { _ in
            completion(nil)
        })
        alert.addAction(UIAlertAction(title: "Сохранить", style: .default) { _ in
            let text = alert.textFields?.first?.text
            completion(text)
        })
        presenter.present(alert, animated: true)
    }

    private func topmostViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let activeScene = scenes.first(where: {
            $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive
        }) ?? scenes.first

        let windows = activeScene?.windows ?? UIApplication.shared.windows
        let root = windows.first(where: { $0.isKeyWindow && !$0.isHidden })?.rootViewController
            ?? windows.first(where: { !$0.isHidden && $0.rootViewController != nil })?.rootViewController

        var current = root
        while let presented = current?.presentedViewController {
            current = presented
        }
        return current
    }

    private final class DocumentCoordinator: NSObject, UIDocumentPickerDelegate {
        private let completion: (URL?) -> Void
        private var finished = false

        init(completion: @escaping (URL?) -> Void) {
            self.completion = completion
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            finish(controller: controller, url: urls.first)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            finish(controller: controller, url: nil)
        }

        private func finish(controller: UIDocumentPickerViewController, url: URL?) {
            guard !finished else { return }
            finished = true
            if controller.presentingViewController != nil {
                controller.dismiss(animated: true) { [completion] in
                    completion(url)
                }
            } else {
                DispatchQueue.main.async { [completion] in
                    completion(url)
                }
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
                if picker.presentingViewController != nil {
                    picker.dismiss(animated: true) {
                        completion(data)
                    }
                } else {
                    DispatchQueue.main.async {
                        completion(data)
                    }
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
