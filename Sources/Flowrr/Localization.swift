import FlowrrKit
import Foundation

enum AppLocalization {
    private static let nativeLanguagesKey = "AppleLanguages"
    private static let managedLanguageKey = "flowrr.managedNativeLanguage"

    static func prepareForLaunch() {
        updateNativeLanguage(FlowrrLanguage.configured(in: .standard))
        _ = FlowrrLanguage.current
    }

    /// 立即生效新语言：写入偏好、同步 AppKit 原生语言配置并广播语言变更通知。
    @MainActor
    static func apply(_ selection: FlowrrLanguage, defaults: UserDefaults = .standard) {
        defaults.set(selection.rawValue, forKey: FlowrrLanguage.preferenceKey)
        updateNativeLanguage(selection, defaults: defaults)
        NotificationCenter.default.post(name: FlowrrLanguage.didChangeNotification, object: selection.resolved)
    }

    // Write only the application's language domain, so AppKit can load it on the next launch.
    static func updateNativeLanguage(_ selection: FlowrrLanguage, defaults: UserDefaults = .standard) {
        if selection == .system {
            if let managed = defaults.string(forKey: managedLanguageKey),
               defaults.stringArray(forKey: nativeLanguagesKey) == [managed] {
                defaults.removeObject(forKey: nativeLanguagesKey)
            }
            defaults.removeObject(forKey: managedLanguageKey)
        } else {
            defaults.set([selection.rawValue], forKey: nativeLanguagesKey)
            defaults.set(selection.rawValue, forKey: managedLanguageKey)
        }
    }
}

extension ThemeID {
    func localizedTitle(language: FlowrrLanguage = .current) -> String {
        FlowrrStrings.text("theme.\(rawValue)", language: language, fallback: rawValue.capitalized)
    }
}

extension NodeColor {
    var localizedTitle: String {
        FlowrrStrings.text("nodeColor.\(rawValue)", fallback: rawValue.capitalized)
    }
}

func L(_ key: String) -> String {
    FlowrrStrings.text(key)
}

func L(_ key: String, _ arguments: CVarArg...) -> String {
    let language = FlowrrLanguage.current
    return String(format: FlowrrStrings.text(key, language: language),
                  locale: language.locale, arguments: arguments)
}
