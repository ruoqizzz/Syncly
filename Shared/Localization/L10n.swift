import Foundation

/// Zero-bloat bilingual localization helper (Simplified Chinese + English).
/// Respects both iOS/visionOS Bundle localization (`en.lproj` / `zh-Hans.lproj`) and `-AppleLanguages` launch arguments.
enum L10n {
    static var isChinese: Bool {
        if let bundleLang = Bundle.main.preferredLocalizations.first?.lowercased(),
           !bundleLang.isEmpty {
            return bundleLang.hasPrefix("zh")
        }
        if let override = UserDefaults.standard.stringArray(forKey: "AppleLanguages")?.first?.lowercased() {
            return override.hasPrefix("zh")
        }
        let lang = Locale.preferredLanguages.first?.lowercased() ?? Locale.current.identifier.lowercased()
        return lang.hasPrefix("zh")
    }

    static func tr(_ zh: String, en: String) -> String {
        isChinese ? zh : en
    }
}
