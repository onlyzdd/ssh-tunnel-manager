import SwiftUI

/// In-app language. Labels on the switch stay fixed so the other language
/// is always recognizable.
enum AppLanguage: String, CaseIterable, Identifiable {
    case zh
    case en

    var id: String { rawValue }

    var locale: Locale {
        Locale(identifier: self == .zh ? "zh-Hans" : "en")
    }

    var controlTitle: String {
        switch self {
        case .zh: return "中文"
        case .en: return "English"
        }
    }
}

enum AppTheme: String, CaseIterable, Identifiable {
    case light
    case dark

    var id: String { rawValue }

    var colorScheme: ColorScheme {
        self == .dark ? .dark : .light
    }
}

/// Language and theme chosen in the window. Both are written to UserDefaults
/// as soon as they change, and views read them directly so the switch is immediate.
@MainActor
@Observable
final class AppSettings {
    private enum Key {
        static let language = "ui.language"
        static let theme = "ui.theme"
    }

    var language: AppLanguage {
        didSet { UserDefaults.standard.set(language.rawValue, forKey: Key.language) }
    }

    var theme: AppTheme {
        didSet { UserDefaults.standard.set(theme.rawValue, forKey: Key.theme) }
    }

    init() {
        if let raw = UserDefaults.standard.string(forKey: Key.language),
           let stored = AppLanguage(rawValue: raw) {
            language = stored
        } else {
            let preferred = Locale.preferredLanguages.first ?? ""
            language = preferred.hasPrefix("zh") ? .zh : .en
        }
        if let raw = UserDefaults.standard.string(forKey: Key.theme),
           let stored = AppTheme(rawValue: raw) {
            theme = stored
        } else {
            theme = .light
        }
    }

    /// Catalog lookup for the selected language. Does not follow the system
    /// language, so the in-app switch updates the next render.
    func localized(_ key: String.LocalizationValue) -> String {
        String(localized: key, locale: language.locale)
    }
}

@MainActor
protocol AppLocalized {
    var settings: AppSettings { get }
}

extension AppLocalized {
    func t(_ key: String.LocalizationValue) -> String {
        settings.localized(key)
    }
}
