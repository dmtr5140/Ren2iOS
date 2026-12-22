import Foundation
import UIKit

/// Encrypted catalog (catalog.enc), encrypted covers (covers/<uuid>.enc), and vault container manager.
@MainActor
final class CatalogStore: ObservableObject {
    static let shared = CatalogStore()

    @Published private(set) var games: [GameEntry] = []
    @Published private(set) var lastError: String?

    private let fm = FileManager.default
    private var coverCache: [UUID: UIImage] = [:]

    var appSupportRoot: URL {
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        return base
    }

    var vaultRoot: URL {
        appSupportRoot.appendingPathComponent("vault", isDirectory: true)
    }

    var coversRoot: URL {
        appSupportRoot.appendingPathComponent("covers", isDirectory: true)
    }

    var catalogURL: URL {
        appSupportRoot.appendingPathComponent("catalog.enc", isDirectory: false)
    }

    private init() {}

    func ensureBaseDirectories() throws {
        for dir in [appSupportRoot, vaultRoot, coversRoot] {
            if !fm.fileExists(atPath: dir.path) {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            }
            applyProtection(to: dir)
        }
    }

    func load() {
        lastError = nil
        do {
            try ensureBaseDirectories()
            guard fm.fileExists(atPath: catalogURL.path) else {
                games = []
                return
            }
            let encrypted = try Data(contentsOf: catalogURL)
            let plaintext = try VaultCrypto.shared.open(encrypted)
            let payload = try JSONDecoder().decode(CatalogPayload.self, from: plaintext)
            games = payload.games.sorted { $0.importedAt > $1.importedAt }
        } catch {
            lastError = "Ошибка расшифровки каталога: \(error.localizedDescription)"
            games = []
        }
    }

    func save() throws {
        try ensureBaseDirectories()
        let payload = CatalogPayload(games: games)
        let plaintext = try JSONEncoder().encode(payload)
        let sealed = try VaultCrypto.shared.seal(plaintext)
        try sealed.write(to: catalogURL, options: [.atomic])
        applyProtection(to: catalogURL)
    }

    func containerURL(for id: UUID) -> URL {
        vaultRoot.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    func addGame(_ entry: GameEntry) throws {
        games.removeAll { $0.id == entry.id }
        games.insert(entry, at: 0)
        try save()
    }

    func renameGame(id: UUID, newTitle: String) throws {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = games.firstIndex(where: { $0.id == id }) else { return }
        games[idx].title = trimmed
        try save()
    }

    func setKeyboardMode(id: UUID, mode: KeyboardMode) throws {
        guard let idx = games.firstIndex(where: { $0.id == id }) else { return }
        games[idx].keyboardMode = mode
        try save()
    }

    func setUILayoutMode(id: UUID, mode: UILayoutMode) throws {
        guard let idx = games.firstIndex(where: { $0.id == id }) else { return }
        games[idx].uiLayoutMode = mode
        try save()
    }

    func saveCover(for id: UUID, rawImageData: Data) throws {
        guard let image = UIImage(data: rawImageData) else { return }
        let resized = resizeCover(image, maxSide: 512)
        guard let jpeg = resized.jpegData(compressionQuality: 0.85) else { return }

        try ensureBaseDirectories()
        let sealed = try VaultCrypto.shared.seal(jpeg)
        let coverURL = coversRoot.appendingPathComponent("\(id.uuidString).enc", isDirectory: false)
        try sealed.write(to: coverURL, options: [.atomic])
        applyProtection(to: coverURL)

        coverCache[id] = resized
        if let idx = games.firstIndex(where: { $0.id == id }) {
            games[idx].hasCover = true
            try save()
        }
    }

    func loadCoverImage(for id: UUID) -> UIImage? {
        if let cached = coverCache[id] {
            return cached
        }
        let coverURL = coversRoot.appendingPathComponent("\(id.uuidString).enc", isDirectory: false)
        guard let sealed = try? Data(contentsOf: coverURL),
              let plain = try? VaultCrypto.shared.open(sealed),
              let image = UIImage(data: plain)
        else {
            return nil
        }
        coverCache[id] = image
        return image
    }

    func updateContainerSize(id: UUID) throws {
        guard let idx = games.firstIndex(where: { $0.id == id }) else { return }
        games[idx].containerBytes = computeDirectorySize(containerURL(for: id))
        try save()
    }

    func resetGameData(id: UUID) throws {
        let container = containerURL(for: id)
        for sub in ["saves", "cache", "logs"] {
            let dir = container.appendingPathComponent(sub, isDirectory: true)
            if fm.fileExists(atPath: dir.path) {
                try fm.removeItem(at: dir)
            }
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            applyProtectionRecursively(at: dir)
        }
        let rootTraceback = container.appendingPathComponent("traceback.txt")
        if fm.fileExists(atPath: rootTraceback.path) {
            try fm.removeItem(at: rootTraceback)
        }
        try updateContainerSize(id: id)
    }

    func deleteGame(id: UUID) throws {
        let container = containerURL(for: id)
        if fm.fileExists(atPath: container.path) {
            try fm.removeItem(at: container)
        }
        let coverURL = coversRoot.appendingPathComponent("\(id.uuidString).enc", isDirectory: false)
        if fm.fileExists(atPath: coverURL.path) {
            try fm.removeItem(at: coverURL)
        }
        coverCache.removeValue(forKey: id)
        games.removeAll { $0.id == id }
        try save()
    }

    nonisolated func applyProtectionRecursively(at root: URL) {
        let fm = FileManager.default
        applyProtection(to: root)
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: nil,
            options: [],
            errorHandler: nil
        ) else {
            return
        }
        for case let itemURL as URL in enumerator {
            applyProtection(to: itemURL)
        }
    }

    nonisolated func applyProtection(to url: URL) {
        var mutableURL = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutableURL.setResourceValues(values)
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.complete],
            ofItemAtPath: url.path
        )
    }

    nonisolated func computeDirectorySize(_ url: URL) -> Int64 {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [],
            errorHandler: nil
        ) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
               vals.isRegularFile == true,
               let size = vals.fileSize
            {
                total += Int64(size)
            }
        }
        return total
    }

    func latestGameLogs() -> [(gameTitle: String, gameId: UUID, logText: String?, tracebackText: String?)] {
        games.compactMap { game in
            let container = containerURL(for: game.id)
            let logURL = container.appendingPathComponent("logs/log.txt")
            let tbURL = container.appendingPathComponent("logs/traceback.txt")
            let altTbURL = container.appendingPathComponent("traceback.txt")

            let logText = try? String(contentsOf: logURL, encoding: .utf8)
            let tbText = (try? String(contentsOf: tbURL, encoding: .utf8))
                ?? (try? String(contentsOf: altTbURL, encoding: .utf8))

            if logText == nil && tbText == nil {
                return nil
            }
            return (game.title, game.id, logText, tbText)
        }
    }

    private func resizeCover(_ image: UIImage, maxSide: CGFloat) -> UIImage {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return image }
        let scale = min(1.0, maxSide / max(size.width, size.height))
        let targetSize = CGSize(
            width: max(1, floor(size.width * scale)),
            height: max(1, floor(size.height * scale))
        )
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        return renderer.image { _ in
            UIColor(red: 0.08, green: 0.09, blue: 0.13, alpha: 1.0).setFill()
            UIRectFill(CGRect(origin: .zero, size: targetSize))
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
    }
}
