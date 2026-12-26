import Foundation

/// Swift 中的中文原文也是 Localizable.strings 的查找键。用户输入只作为参数传入。
enum L10n {
    static let isChinese = Bundle.preferredLocalizations(
        from: ["en", "zh-Hans"], forPreferences: Locale.preferredLanguages
    ).first == "zh-Hans"

    private static let english: Bundle? = Bundle.main.url(forResource: "en", withExtension: "lproj")
        .flatMap { Bundle(url: $0) }

    static func text(_ key: String, _ arguments: Any...) -> String {
        let format = isChinese ? key : translation(key)
        guard !arguments.isEmpty else { return format }
        return String(format: format, arguments: arguments.map { String(describing: $0) })
    }

    /// 只在调用方已核对内置项目的 ID 后使用，保留用户改过的名称。
    static func defaultName(_ saved: String, source: String) -> String {
        let translated = translation(source)
        guard saved == source || saved == translated else { return saved }
        return isChinese ? source : translated
    }

    private static func translation(_ key: String) -> String {
        english?.localizedString(forKey: key, value: key, table: nil) ?? key
    }
}
