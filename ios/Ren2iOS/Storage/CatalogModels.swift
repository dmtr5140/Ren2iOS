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

enum UILayoutMode: String, Codable, CaseIterable, Identifiable {
    case auto
    case desktop
    case phone

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .auto: return LocalizationManager.translateSync("Авто", "Auto")
        case .desktop: return LocalizationManager.translateSync("ПК", "Desktop")
        case .phone: return LocalizationManager.translateSync("Телефон", "Phone")
        }
    }

    func usesDesktopLayout(for source: GameSourceType) -> Bool {
        switch self {
        case .auto: return source == .pc
        case .desktop: return true
        case .phone: return false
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
    var uiLayoutMode: UILayoutMode
    var hasCover: Bool
    var containerBytes: Int64

    var effectiveKeyboardEnabled: Bool {
        keyboardMode.isEnabled(for: source)
    }

    var effectiveDesktopLayout: Bool {
        uiLayoutMode.usesDesktopLayout(for: source)
    }

    init(
        id: UUID,
        title: String,
        source: GameSourceType,
        engineHint: String,
        importedAt: Date,
        keyboardMode: KeyboardMode,
        uiLayoutMode: UILayoutMode = .auto,
        hasCover: Bool,
        containerBytes: Int64
    ) {
        self.id = id
        self.title = title
        self.source = source
        self.engineHint = engineHint
        self.importedAt = importedAt
        self.keyboardMode = keyboardMode
        self.uiLayoutMode = uiLayoutMode
        self.hasCover = hasCover
        self.containerBytes = containerBytes
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, source, engineHint, importedAt, keyboardMode, uiLayoutMode, hasCover, containerBytes
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        source = try c.decode(GameSourceType.self, forKey: .source)
        engineHint = try c.decode(String.self, forKey: .engineHint)
        importedAt = try c.decode(Date.self, forKey: .importedAt)
        keyboardMode = try c.decode(KeyboardMode.self, forKey: .keyboardMode)
        uiLayoutMode = try c.decodeIfPresent(UILayoutMode.self, forKey: .uiLayoutMode) ?? .auto
        hasCover = try c.decode(Bool.self, forKey: .hasCover)
        containerBytes = try c.decode(Int64.self, forKey: .containerBytes)
    }
}

struct CatalogPayload: Codable {
    var games: [GameEntry]
}
