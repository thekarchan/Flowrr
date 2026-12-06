import Foundation

public enum FlowrrLanguage: String, CaseIterable, Sendable {
    case system
    case simplifiedChinese = "zh-Hans"
    case traditionalChinese = "zh-Hant"
    case english = "en"

    public static let preferenceKey = "appLanguage"
    public static let didChangeNotification = Notification.Name("app.flowrr.languageDidChange")
    public static let preferenceAtLaunch = configured(in: .standard)
    public static var current: FlowrrLanguage { configured(in: .standard).resolved }

    public static func configured(in defaults: UserDefaults) -> FlowrrLanguage {
        defaults.string(forKey: preferenceKey).flatMap(Self.init(rawValue:)) ?? .system
    }

    public static func bestMatch(for identifier: String) -> FlowrrLanguage {
        let components = identifier.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" })
        guard let first = components.first else { return .english }
        if first == "yue" { return .traditionalChinese }
        guard first == "zh" else { return .english }
        if components.contains("hant") { return .traditionalChinese }
        if components.contains("hans") { return .simplifiedChinese }
        let traditionalRegions: Set<Substring> = ["tw", "hk", "mo"]
        return components.contains { traditionalRegions.contains($0) } ? .traditionalChinese : .simplifiedChinese
    }

    public var resolved: FlowrrLanguage {
        self == .system ? Self.systemLanguage : self
    }

    public var locale: Locale { Locale(identifier: resolved.rawValue) }

    private static let systemLanguage = supportedMatch(for: Locale.preferredLanguages)

    static func supportedMatch(for identifiers: [String]) -> FlowrrLanguage {
        for identifier in identifiers {
            let language = identifier.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first
            if language == "en" || language == "zh" || language == "yue" { return bestMatch(for: identifier) }
        }
        return .english
    }
}

public enum FlowrrStrings {
    private static let mainCatalogs: [FlowrrLanguage: Bundle] = Dictionary(
        uniqueKeysWithValues: FlowrrLanguage.allCases.compactMap { language in
            guard language != .system, let bundle = catalog(for: language, in: .main) else { return nil }
            return (language, bundle)
        }
    )

    public static func text(
        _ key: String, language: FlowrrLanguage = .current, bundle: Bundle = .main, fallback: String? = nil
    ) -> String {
        let resolved = language.resolved
        let translated = bundle === Bundle.main ? mainCatalogs[resolved] : catalog(for: resolved, in: bundle)
        if let translated {
            return translated.localizedString(forKey: key, value: fallback ?? key, table: nil)
        }
        return fallback ?? key
    }

    public static func format(_ key: String, fallback: String? = nil, _ arguments: CVarArg...) -> String {
        let language = FlowrrLanguage.current
        let format = text(key, language: language, fallback: fallback)
        return String(format: format, locale: language.locale, arguments: arguments)
    }

    private static func catalog(for language: FlowrrLanguage, in bundle: Bundle) -> Bundle? {
        bundle.url(forResource: language.rawValue, withExtension: "lproj").flatMap(Bundle.init(url:))
    }
}
