import Foundation
import SwiftUI

enum AppLanguage: String, CaseIterable, Identifiable {
    case system
    case ru
    case en

    var id: String { rawValue }

    func displayName(isRussian: Bool) -> String {
        switch self {
        case .system:
            return isRussian ? "Системный (Авто)" : "System (Auto)"
        case .ru:
            return "Русский"
        case .en:
            return "English"
        }
    }
}

@MainActor
final class LocalizationManager: ObservableObject {
    static let shared = LocalizationManager()

    static let defaultsKey = "ren2ios.appLanguage"

    @AppStorage(LocalizationManager.defaultsKey)
    var selectedLanguageRaw: String = AppLanguage.system.rawValue {
        willSet { objectWillChange.send() }
    }

    var selectedLanguage: AppLanguage {
        get { AppLanguage(rawValue: selectedLanguageRaw) ?? .system }
        set { selectedLanguageRaw = newValue.rawValue }
    }

    var isRussian: Bool {
        Self.resolveIsRussian(raw: selectedLanguageRaw)
    }

    func t(_ ru: String, _ en: String) -> String {
        isRussian ? ru : en
    }

    nonisolated static func translateSync(_ ru: String, _ en: String) -> String {
        let raw = UserDefaults.standard.string(forKey: defaultsKey) ?? AppLanguage.system.rawValue
        return resolveIsRussian(raw: raw) ? ru : en
    }

    private nonisolated static func resolveIsRussian(raw: String) -> Bool {
        switch AppLanguage(rawValue: raw) ?? .system {
        case .ru:
            return true
        case .en:
            return false
        case .system:
            let preferred = Locale.preferredLanguages.first?.lowercased() ?? "en"
            return preferred.hasPrefix("ru")
        }
    }

    private init() {}
}
