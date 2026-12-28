import Foundation

enum AppLanguage: String, Codable {
    case system
    case simplifiedChinese = "zh-Hans"
    case english = "en"

    private static let preferred: AppLanguage = Bundle.preferredLocalizations(
        from: ["en", "zh-Hans"], forPreferences: Locale.preferredLanguages
    ).first == "zh-Hans" ? .simplifiedChinese : .english

    var resolved: AppLanguage { self == .system ? Self.preferred : self }
}

/// Swift 中的中文原文也是 Localizable.strings 的查找键。用户输入只作为参数传入。
enum L10n {
    // 后台任务也会生成提示。只在启动或收到设置变更时切换，解码配置本身不改变界面。
    private static let lock = NSLock()
    private static var active = AppLanguage.system.resolved

    static var isChinese: Bool {
        lock.lock()
        defer { lock.unlock() }
        return active == .simplifiedChinese
    }

    @discardableResult
    static func apply(_ language: AppLanguage) -> Bool {
        let resolved = language.resolved
        lock.lock()
        defer { lock.unlock() }
        guard active != resolved else { return false }
        active = resolved
        return true
    }

    private static let english: Bundle? = Bundle.main.url(forResource: "en", withExtension: "lproj")
        .flatMap { Bundle(url: $0) }

    static func text(_ key: String, _ arguments: Any...) -> String {
        let format = isChinese ? key : translation(key)
        guard !arguments.isEmpty else { return format }
        return String(format: format, arguments: arguments.map { String(describing: $0) })
    }

    /// 只在调用方已核对内置项目的 ID 后使用，保留用户改过的名称。
    static func defaultName(_ saved: String, source: String, chinese: Bool) -> String {
        let translated = translation(source)
        guard saved == source || saved == translated else { return saved }
        return chinese ? source : translated
    }

    private static func translation(_ key: String) -> String {
        english?.localizedString(forKey: key, value: key, table: nil) ?? key
    }
}
