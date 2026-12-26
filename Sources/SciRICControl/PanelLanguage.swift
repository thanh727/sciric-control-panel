import Foundation

enum PanelLanguage: String, CaseIterable, Identifiable {
    case system, vi, en

    static let preference = "panel.language"

    var id: Self { self }

    func effective(preferredLanguages: [String] = Locale.preferredLanguages) -> PanelLanguage {
        guard self == .system else { return self }
        return Locale(identifier: preferredLanguages.first ?? "en").language.languageCode?.identifier == "vi" ? .vi : .en
    }

    static func initial(preferences: UserDefaults, domain: String?) -> Self {
        if let stored = preferences.string(forKey: preference), let saved = Self(rawValue: stored) {
            return saved
        }
        guard let domain, let keys = preferences.persistentDomain(forName: domain)?.keys else { return .system }
        let legacy = keys.contains("panel.appearance") || keys.contains("panel.issueNotifications")
            || keys.contains("NSWindow Frame control-panel")
        return legacy ? .vi : .system
    }

    var locale: Locale {
        switch effective() {
        case .vi: Locale(identifier: "vi_VN")
        case .system, .en: Locale(identifier: "en")
        }
    }

    func text(_ key: String, _ arguments: CVarArg..., bundle: Bundle = .main) -> String {
        let language = effective().rawValue
        let translations = bundle.path(forResource: language, ofType: "lproj").flatMap(Bundle.init(path:))
        let value = translations?.localizedString(forKey: key, value: nil, table: "Panel")
            ?? bundle.localizedString(forKey: key, value: nil, table: "Panel")
        return arguments.isEmpty ? value : String(format: value, locale: locale, arguments: arguments)
    }
}
