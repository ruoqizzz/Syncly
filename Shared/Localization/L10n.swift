import Foundation

/// Zero-bloat bilingual localization helper (Simplified Chinese + English).
/// Relies strictly on Bundle localization (`en.lproj` / `zh-Hans.lproj`) and `Locale.preferredLanguages`
/// (zero direct reads of system UserDefaults keys, keeping `PrivacyInfo.xcprivacy` CA92.1 strictly app-scoped).
enum L10n {
    static var isChinese: Bool {
        if let bundleLang = Bundle.main.preferredLocalizations.first?.lowercased(),
           !bundleLang.isEmpty {
            return bundleLang.hasPrefix("zh")
        }
        let lang = Locale.preferredLanguages.first?.lowercased() ?? Locale.current.identifier.lowercased()
        return lang.hasPrefix("zh")
    }

    static func tr(_ zh: String, en: String) -> String {
        isChinese ? zh : en
    }
}
