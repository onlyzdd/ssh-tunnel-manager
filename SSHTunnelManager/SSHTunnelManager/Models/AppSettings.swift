import AppKit
import ObjectiveC
import SwiftUI

/// In-app language. The switch's own titles stay fixed so the other language
/// is always recognizable; every other string goes through SwiftUI.
enum AppLanguage: String, CaseIterable, Identifiable {
    case zh
    case en

    var id: String { rawValue }

    /// `zh-Hans` matches the string catalog and the compiled .lproj.
    var locale: Locale {
        Locale(identifier: lprojCode)
    }

    var lprojCode: String {
        self == .zh ? "zh-Hans" : "en"
    }

    var controlTitle: String {
        switch self {
        case .zh: return "中文"
        case .en: return "English"
        }
    }

    /// Lookup that follows the bundle installed for `ui.language`.
    /// Used for values stored as data, such as a new tunnel's name.
    static func string(_ key: String) -> String {
        Bundle.main.localizedString(forKey: key, value: key, table: nil)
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

private struct UILanguageKey: EnvironmentKey {
    static let defaultValue = AppLanguage.en
}

extension EnvironmentValues {
    /// Selected language. Views that show catalog strings read this so SwiftUI
    /// rebuilds them the moment the switch changes.
    var uiLanguage: AppLanguage {
        get { self[UILanguageKey.self] }
        set { self[UILanguageKey.self] = newValue }
    }
}

/// `String(localized:locale:)` does not select a string-catalog language. The
/// locale only formats interpolations; the words come from the bundle's
/// launch language. SwiftUI `Text("…")` / `Button("…")` resolve through
/// `Bundle.localizedString(forKey:value:table:)`, so the selected language
/// has to own that lookup.
private final class SelectedLanguageBundle: Bundle, @unchecked Sendable {
    private static let cacheLock = NSLock()
    nonisolated(unsafe) private static var cachedCode: String?
    nonisolated(unsafe) private static var cachedBundle: Bundle?

    override func localizedString(forKey key: String, value: String?, table tableName: String?) -> String {
        let code = ActiveLanguage.current
        if let bundle = Self.languageBundle(code: code, host: self) {
            return bundle.localizedString(forKey: key, value: value ?? key, table: tableName)
        }
        // Development language: the catalog key is the English string.
        // Falling through to super would follow the Mac's language instead.
        return value ?? key
    }

    /// One Bundle per language. Building a new one per lookup stats the app
    /// bundle and re-reads the strings file, and the detail form does that
    /// for every label whenever the sidebar selection changes.
    private static func languageBundle(code: String, host: Bundle) -> Bundle? {
        cacheLock.lock()
        if cachedCode == code {
            let bundle = cachedBundle
            cacheLock.unlock()
            return bundle
        }
        cacheLock.unlock()

        let found: Bundle?
        if let path = host.path(forResource: code, ofType: "lproj") {
            found = Bundle(path: path)
        } else {
            found = nil
        }

        cacheLock.lock()
        cachedCode = code
        cachedBundle = found
        cacheLock.unlock()
        return found
    }
}

private enum ActiveLanguage {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var code = "en"

    static var current: String {
        lock.lock()
        defer { lock.unlock() }
        return code
    }

    static func set(_ code: String) {
        lock.lock()
        defer { lock.unlock() }
        self.code = code
    }
}

private enum BundleLocalization {
    private static let install: Void = {
        object_setClass(Bundle.main, SelectedLanguageBundle.self)
    }()

    static func apply(_ language: AppLanguage) {
        _ = install
        ActiveLanguage.set(language.lprojCode)
        UserDefaults.standard.set([language.lprojCode], forKey: "AppleLanguages")
    }
}

/// Language and theme. Both are written to UserDefaults as soon as they change.
@MainActor
@Observable
final class AppSettings {
    private enum Key {
        static let language = "ui.language"
        static let theme = "ui.theme"
    }

    var language: AppLanguage {
        didSet {
            UserDefaults.standard.set(language.rawValue, forKey: Key.language)
            BundleLocalization.apply(language)
            refreshVisibleChrome()
        }
    }

    var theme: AppTheme {
        didSet { UserDefaults.standard.set(theme.rawValue, forKey: Key.theme) }
    }

    /// Same locale SwiftUI uses for the selected language.
    var locale: Locale { language.locale }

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
        BundleLocalization.apply(language)
    }

    /// Window title and the File menu are created outside the SwiftUI tree.
    func refreshVisibleChrome() {
        let title = AppLanguage.string("SSH Tunnel Manager")
        let newTunnel = AppLanguage.string("New Tunnel")
        for window in NSApp.windows where window.canBecomeMain {
            window.title = title
        }
        if let menu = NSApp.mainMenu {
            retitle(menu, titles: ["New Tunnel", "新隧道"], to: newTunnel)
        }
    }

    private func retitle(_ menu: NSMenu, titles: Set<String>, to title: String) {
        for item in menu.items {
            if titles.contains(item.title) {
                item.title = title
            }
            if let submenu = item.submenu {
                retitle(submenu, titles: titles, to: title)
            }
        }
    }
}
