import Foundation

enum GameSourceType: String, Codable {
    case apk
    case pc

    var badgeText: String {
        switch self {
        case .apk: return "APK"
        case .pc: return "PC"
        }
    }
}

enum KeyboardMode: String, Codable, CaseIterable, Identifiable {
    case auto
    case always
    case hidden

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .auto: return LocalizationManager.translateSync("Авто", "Auto")
        case .always: return LocalizationManager.translateSync("Всегда показывать", "Always Show")
        case .hidden: return LocalizationManager.translateSync("Скрыть", "Hide")
        }
    }

    func isEnabled(for source: GameSourceType) -> Bool {
        switch self {
        case .auto: return source == .pc
        case .always: return true
        case .hidden: return false
        }
    }
}

struct GameEntry: Codable, Identifiable, Equatable {
    let id: UUID
    var title: String
    var source: GameSourceType
    var engineHint: String
    var importedAt: Date
    var keyboardMode: KeyboardMode
    var hasCover: Bool
    var containerBytes: Int64

    var effectiveKeyboardEnabled: Bool {
        keyboardMode.isEnabled(for: source)
    }
}

struct CatalogPayload: Codable {
    var games: [GameEntry]
}
