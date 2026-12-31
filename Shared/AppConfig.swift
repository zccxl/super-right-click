import AppKit

// MARK: - 数据模型
//
// 已有字段不要删：2.0.0 / 2.1.0 缺一个字段就会把整份设置重置成默认值，
// 想换回旧版的人会因此丢掉自己的设置。新增字段一律走宽松解码并提供默认值。

enum OpenAppLaunchMode: String, Codable {
    case openPath
    case workingDirectory

    /// 认不出的值按 openPath 处理，不让一个字段拖垮整份配置
    init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? ""
        self = Self(rawValue: raw) ?? .openPath
    }
}

struct OpenInApp: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var symbol: String
    var bundleID: String
    /// 只为 2.0.0 保留；现在所有 App 都是把文件夹直接交给它打开
    var launchMode: OpenAppLaunchMode = .openPath
    /// "terminal" 或 "editor"
    var category: String
    var isEnabled: Bool

    static func isInstalled(bundleID: String) -> Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil
    }
}

struct TemplateItem: Codable, Identifiable, Equatable {
    enum Kind: String, Codable {
        case builtin, suffix

        // 兼容旧配置里的 "custom"（文件模板），统一按后缀条目处理
        init(from decoder: Decoder) throws {
            let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? ""
            self = raw == "builtin" ? .builtin : .suffix
        }
    }
    var id: String
    /// 菜单显示名
    var name: String
    /// 新文件名前缀（重名时自动追加序号）
    var baseName: String
    var ext: String
    var symbol: String
    var kind: Kind
    var builtinKey: String?
    var customPath: String?
    /// 后缀条目的初始内容（如 py 的 shebang）；nil = 空文件
    var initialContent: String?
    var isEnabled: Bool = true

    /// 菜单和设置里显示的名字
    var title: String { kind == .suffix ? ".\(ext)" : name }
}

struct FolderItem: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var path: String
    var isEnabled: Bool = true

    /// 文件夹被删掉、改名，或者所在的磁盘没接上。会访问磁盘，界面上改用 FolderProbe。
    var isMissing: Bool {
        FolderProbe.readStatus(path).isMissing
    }
}

/// 在后台查询目录是否可用。断开的网络磁盘会让查询卡住很久，界面只读上次结果，不在主线程等。
final class FolderProbe {
    struct Status: Equatable, Codable {
        /// 确认「还是同一个文件夹」：路径相同但删掉重建过，编号就会变
        struct Identity: Equatable, Codable {
            let volume: dev_t
            let inode: ino_t
            let birthSec: Int
            let birthNsec: Int
        }
        /// nil 表示找不到，或者不是文件夹
        var identity: Identity?
        var isMissing: Bool { identity == nil }
    }

    typealias Report = (String, Status) -> Void

    static let shared = FolderProbe()

    private let read: (String) -> Status
    private let queue = DispatchQueue(label: "com.zxl.superrightclick.folder-probe",
                                      qos: .userInitiated, attributes: .concurrent)
    private let lock = NSLock()
    private var known: [String: Status] = [:]
    private var waiting: [String: [Report]] = [:]

    init(read: @escaping (String) -> Status = FolderProbe.readStatus) {
        self.read = read
    }

    /// 上次查到的结果；还没查过时为 nil
    func status(_ path: String) -> Status? {
        lock.lock()
        defer { lock.unlock() }
        return known[path]
    }

    /// 每查完一个目录就在主线程回调一次。同一路径正在查时直接等那次的结果，
    /// 同一个磁盘上的目录依次查，卡住的磁盘最多占一个线程，也不耽误其他磁盘。
    func refresh(_ paths: [String], report: Report? = nil) {
        lock.lock()
        let fresh = Set(paths).filter { path in
            let start = waiting[path] == nil
            if start { waiting[path] = [] }
            if let report { waiting[path]?.append(report) }
            return start
        }
        lock.unlock()
        for group in Dictionary(grouping: fresh, by: Self.volumeName).values {
            queue.async {
                for path in group { self.finish(path, self.read(path)) }
            }
        }
    }

    private func finish(_ path: String, _ status: Status) {
        lock.lock()
        known[path] = status
        let reports = waiting.removeValue(forKey: path) ?? []
        lock.unlock()
        if !reports.isEmpty {
            DispatchQueue.main.async { reports.forEach { $0(path, status) } }
        }
    }

    private static func volumeName(_ path: String) -> String {
        let parts = path.split(separator: "/", maxSplits: 2)
        return parts.count > 1 && parts[0] == "Volumes" ? String(parts[1]) : ""
    }

    fileprivate static func readStatus(_ path: String) -> Status {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return Status() }
        return Status(identity: .init(volume: info.st_dev, inode: info.st_ino,
                                      birthSec: info.st_birthtimespec.tv_sec,
                                      birthNsec: info.st_birthtimespec.tv_nsec))
    }
}

/// 快捷面板全局热键（Carbon keyCode + Carbon modifierFlags）
struct HotKeySpec: Codable, Equatable {
    /// Carbon 虚拟键码（默认 15 = R）
    var keyCode: UInt32
    /// Carbon 修饰键掩码：cmdKey=0x0100, shiftKey=0x0200, optionKey=0x0800, controlKey=0x1000
    var modifiers: UInt32

    static let cmdMask: UInt32 = 0x0100
    static let shiftMask: UInt32 = 0x0200
    static let optionMask: UInt32 = 0x0800
    static let controlMask: UInt32 = 0x1000

    /// 默认 ⌥R（只在访达里生效，避免和系统输入法、ChatGPT 冲突）
    static let defaultQuickPanel = HotKeySpec(keyCode: 15, modifiers: optionMask)

    var displayString: String {
        var parts = ""
        if modifiers & Self.controlMask != 0 { parts += "⌃" }
        if modifiers & Self.optionMask != 0 { parts += "⌥" }
        if modifiers & Self.shiftMask != 0 { parts += "⇧" }
        if modifiers & Self.cmdMask != 0 { parts += "⌘" }
        return parts + Self.keyName(for: keyCode)
    }

    static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var mask: UInt32 = 0
        if flags.contains(.command) { mask |= cmdMask }
        if flags.contains(.shift) { mask |= shiftMask }
        if flags.contains(.option) { mask |= optionMask }
        if flags.contains(.control) { mask |= controlMask }
        return mask
    }

    static func keyName(for keyCode: UInt32) -> String {
        let map: [UInt32: String] = [
            0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V",
            11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T",
            18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9", 26: "7",
            27: "-", 28: "8", 29: "0", 30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P",
            37: "L", 38: "J", 39: "'", 40: "K", 41: ";", 42: "\\", 43: ",", 44: "/", 45: "N",
            46: "M", 47: ".", 48: "Tab", 49: L10n.text("空格"), 50: "`",
            36: "↩", 51: "⌫", 53: "Esc",
        ]
        return map[keyCode] ?? "#\(keyCode)"
    }
}

/// 快捷面板连按记忆与近期目录记录
struct LastUsedChoices: Codable, Equatable {
    var pathFormat: PathCopyFormat = .shell
    var imagePreset: ImageProcessPreset = .jpg
    var imageQuality: Double = 0.85
    var moveFolderPath: String?
    var copyFolderPath: String?
    var openFolderPath: String?
    /// 最近用过的目录路径（最新在前，最多保留 8 条；前 2 条用于数字键 1–2 与菜单置顶）
    var recentFolderPaths: [String] = []

    /// 面板打开时各档位的质量。上次用过的档位沿用上次的值，其余和右键菜单一样用默认值。
    /// 3.1.2 及更早版本所有档位共用 0.85，会把它记到压缩和 HEIC 名下，这种记录不算用户选过。
    func quality(for preset: ImageProcessPreset) -> Double {
        guard preset == imagePreset, preset.supportsQuality, preset == .jpg || imageQuality != 0.85 else {
            return preset.defaultQuality
        }
        return imageQuality
    }

    /// 目录从列表移除后，最近使用和连按记录都不再提到它
    mutating func forgetFolder(_ path: String) {
        recentFolderPaths.removeAll { $0 == path }
        for key in Self.folderKeys where self[keyPath: key] == path { self[keyPath: key] = nil }
    }

    /// 目录重新定位后，记录跟到新位置
    mutating func relocateFolder(from old: String, to new: String) {
        var seen = Set<String>()
        recentFolderPaths = recentFolderPaths.map { $0 == old ? new : $0 }.filter { seen.insert($0).inserted }
        for key in Self.folderKeys where self[keyPath: key] == old { self[keyPath: key] = new }
    }

    private static let folderKeys: [WritableKeyPath<LastUsedChoices, String?>] =
        [\.moveFolderPath, \.copyFolderPath, \.openFolderPath]
}

/// 连按 S / C / G 的目标：只认上次用过的那一个，不可用时不换成别的目录
enum RememberedFolder: Equatable {
    case unused
    case ready(FolderItem)
    case disabled(FolderItem)
    /// 已不在常用目录里
    case removed
}

/// 快捷面板 1–5 数字槽位（1–2 最近使用，3–5 固定目录）
struct FolderSlot: Equatable, Identifiable {
    let number: Int // 1...5
    let isRecent: Bool
    let folder: FolderItem?

    var id: Int { number }
}

struct ModuleToggles: Codable, Equatable {
    var newFile = true
    var openTerminal = true
    var openEditor = true
    var batchRename = true
    var media = true
    var delivery = true
    var moveTo = true
    var copyTo = true
    var cutPaste = true
    var tools = true
    var quickFolders = true
    var compress = true
    var copyFile = true
    var undo = true
    var delete = true

    /// 全部功能键的规范顺序（moduleOrder 的兜底/补齐基准）
    static let canonicalOrder = [
        "newFile", "openTerminal", "openEditor", "batchRename", "media", "delivery",
        "compress", "copyFile", "moveTo", "copyTo", "cutPaste",
        "undo", "delete", "quickFolders", "tools",
    ]

    private static let keyPaths: [String: WritableKeyPath<ModuleToggles, Bool>] = [
        "newFile": \.newFile, "openTerminal": \.openTerminal, "openEditor": \.openEditor,
        "batchRename": \.batchRename, "media": \.media, "delivery": \.delivery,
        "moveTo": \.moveTo, "copyTo": \.copyTo, "cutPaste": \.cutPaste, "tools": \.tools,
        "quickFolders": \.quickFolders, "compress": \.compress, "copyFile": \.copyFile,
        "undo": \.undo, "delete": \.delete,
    ]

    subscript(key: String) -> Bool {
        get { Self.keyPaths[key].map { self[keyPath: $0] } ?? false }
        set {
            guard let path = Self.keyPaths[key] else { return }
            self[keyPath: path] = newValue
        }
    }
}

enum OperationFeedback: String, Codable {
    case all, issuesOnly, off
}

struct AppConfig: Codable, Equatable {
    var templates: [TemplateItem]
    var openInApps: [OpenInApp]
    var folders: [FolderItem]
    var modules: ModuleToggles
    var language: AppLanguage = .system
    var operationFeedback: OperationFeedback = .all
    /// 新建文件后是否自动打开
    var autoOpenNewFile: Bool = true
    /// 创建后是否在访达中进入重命名（优先于自动打开）
    var autoRenameNewFile: Bool = true
    /// 右键菜单顶层功能顺序（folders 数组顺序即「移动到/复制到/常用目录」子菜单顺序）
    var moduleOrder: [String] = ModuleToggles.canonicalOrder

    // MARK: v3 新增字段（均带默认值，向后兼容 2.x）

    /// 快捷面板全局热键（默认 ⌥R，仅在访达前台生效）
    var quickPanelHotKey: HotKeySpec = .defaultQuickPanel
    /// 是否启用快捷面板快捷键
    var quickPanelEnabled: Bool = true
    /// 主力终端 id（nil 时自动取第一个已启用的已安装终端）
    var primaryTerminalID: String?
    /// 主力编辑器 id（nil 时自动取第一个已启用的已安装编辑器）
    var primaryEditorID: String?
    /// 快捷面板连按记忆与近期目录
    var lastChoices: LastUsedChoices = LastUsedChoices()

    /// 把一项功能拖到新位置。两种右键菜单显示的功能不完全一样，
    /// 所以只挪这一项，其余功能（包括当前看不到的）之间的顺序都不变。
    /// - Parameter visible: 当前这份菜单里能看到的功能，按显示顺序
    mutating func move(module key: String, to index: Int, among visible: [String]) {
        var shown = visible.filter { $0 != key }
        guard visible.contains(key), !shown.isEmpty else { return }
        shown.insert(key, at: min(max(index, 0), shown.count))
        guard shown != visible, let position = shown.firstIndex(of: key) else { return }
        moduleOrder.removeAll { $0 == key }
        if position > 0, let previous = moduleOrder.firstIndex(of: shown[position - 1]) {
            moduleOrder.insert(key, at: previous + 1)
        } else if let next = moduleOrder.firstIndex(of: shown[position + 1]) {
            moduleOrder.insert(key, at: next)
        }
    }

    // MARK: - 快捷面板与菜单辅助查询

    /// 按「前 2 个最近使用 + 其余固定顺序」排列可用目录
    func orderedFoldersForQuickAccess(includeMissing: Bool = false) -> [FolderItem] {
        let enabled = folders.filter { $0.isEnabled && (includeMissing || !$0.isMissing) }
        var recent: [FolderItem] = []
        for path in lastChoices.recentFolderPaths {
            if let match = enabled.first(where: { $0.path == path }), !recent.contains(where: { $0.path == path }) {
                recent.append(match)
            }
            if recent.count == 2 { break }
        }
        let recentPaths = Set(recent.map(\.path))
        let rest = enabled.filter { !recentPaths.contains($0.path) }
        return recent + rest
    }

    /// 快捷面板数字键 1–5：1、2 为最近用过的目录，3–5 为固定常用目录（不重复 1、2）
    func quickPanelFolderSlots(probe: FolderProbe = .shared) -> [FolderSlot] {
        let enabled = folders.filter(\.isEnabled)
        var recent: [FolderItem] = []
        for path in lastChoices.recentFolderPaths {
            if folders.contains(where: { $0.path == path && !$0.isEnabled }) { continue }
            if let item = enabled.first(where: { $0.path == path }), !recent.contains(where: { $0.path == path }) {
                recent.append(item)
            } else if recent.count < 2, !recent.contains(where: { $0.path == path }) {
                let url = URL(fileURLWithPath: path, isDirectory: true)
                let fallback = FolderItem(id: "recent." + path, name: url.lastPathComponent, path: path, isEnabled: true)
                if probe.status(path)?.isMissing != true { recent.append(fallback) }
            }
            if recent.count == 2 { break }
        }
        // 不足 2 个最近目录时，由常用目录顺延补位到 1、2，保证 1–5 尽量可用
        let usedInRecent = Set(recent.map(\.path))
        var fixedPool = enabled.filter { !usedInRecent.contains($0.path) }
        while recent.count < 2, !fixedPool.isEmpty {
            recent.append(fixedPool.removeFirst())
        }
        var slots: [FolderSlot] = []
        for idx in 0..<2 {
            let item = idx < recent.count ? recent[idx] : nil
            slots.append(FolderSlot(number: idx + 1, isRecent: true, folder: item))
        }
        for idx in 0..<3 {
            let item = idx < fixedPool.count ? fixedPool[idx] : nil
            slots.append(FolderSlot(number: idx + 3, isRecent: false, folder: item))
        }
        return slots
    }

    /// 获取主力终端或主力编辑器（优先用户指定，否则按常见主力顺序找已启用且已安装的）
    func primaryApp(category: String) -> OpenInApp? {
        let candidates = openInApps.filter {
            $0.category == category && $0.isEnabled && OpenInApp.isInstalled(bundleID: $0.bundleID)
        }
        return primaryApp(category: category, among: candidates)
    }

    func primaryApp(category: String, among candidates: [OpenInApp]) -> OpenInApp? {
        let preferredID = category == "terminal" ? primaryTerminalID : primaryEditorID
        if let preferredID, let exact = candidates.first(where: { $0.id == preferredID }) {
            return exact
        }
        let defaults = category == "terminal" ? ["ghostty", "iterm2", "warp", "terminal"] : ["cursor", "vscode"]
        for id in defaults {
            if let match = candidates.first(where: { $0.id == id }) { return match }
        }
        return candidates.first
    }

    func rememberedFolder(forPath path: String?) -> RememberedFolder {
        guard let path, !path.isEmpty else { return .unused }
        guard let folder = folders.first(where: { $0.path == path }) else { return .removed }
        return folder.isEnabled ? .ready(folder) : .disabled(folder)
    }

    /// 上次用过、现在仍在列表里并且已启用的目录
    func folderItem(forPath path: String?) -> FolderItem? {
        guard case .ready(let folder) = rememberedFolder(forPath: path) else { return nil }
        return folder
    }

    /// W 可选的模板：只含已启用的，同一后缀取排在前面的那个，和新建时写入的内容一致
    var newFileChoices: [(ext: String, baseName: String)] {
        var seen = Set<String>()
        return templates.filter(\.isEnabled).compactMap { template in
            let ext = template.ext.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            return seen.insert(ext).inserted ? (ext, template.baseName) : nil
        }
    }
}

// MARK: - 宽松解码
//
// 配置里有一项认不出来，就只丢这一项（或用默认值），不能让整份配置作废。

/// 解码时丢掉了几项；ConfigStore 据此决定要不要给原文件留底
final class DecodeLosses {
    static let key = CodingUserInfoKey(rawValue: "decodeLosses")!
    var count = 0
    var usedDefaults = false
}

private struct Lossy<Element: Decodable>: Decodable {
    let value: Element?

    init(from decoder: Decoder) throws {
        value = try? Element(from: decoder)
        if value == nil { (decoder.userInfo[DecodeLosses.key] as? DecodeLosses)?.count += 1 }
    }
}

private extension KeyedDecodingContainer {
    func value<T: Decodable>(_ key: Key, or fallback: @autoclosure () -> T) -> T {
        (try? decode(T.self, forKey: key)) ?? fallback()
    }
}

extension OpenInApp {
    mutating func localizeName(chinese: Bool) {
        if id == "terminal", bundleID == "com.apple.Terminal" {
            name = L10n.defaultName(name, source: "终端", chinese: chinese)
        }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        bundleID = try c.decode(String.self, forKey: .bundleID)
        name = c.value(.name, or: id)
        symbol = c.value(.symbol, or: "app")
        launchMode = c.value(.launchMode, or: .openPath)
        category = c.value(.category, or: "editor")
        isEnabled = c.value(.isEnabled, or: true)
        if decoder.codingPath.isEmpty { localizeName(chinese: L10n.isChinese) }
    }
}

extension TemplateItem {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        ext = try c.decode(String.self, forKey: .ext)
        name = c.value(.name, or: ext)
        baseName = c.value(.baseName, or: L10n.text("未命名"))
        symbol = c.value(.symbol, or: "doc.fill")
        kind = c.value(.kind, or: .suffix)
        builtinKey = try? c.decodeIfPresent(String.self, forKey: .builtinKey)
        customPath = try? c.decodeIfPresent(String.self, forKey: .customPath)
        initialContent = try? c.decodeIfPresent(String.self, forKey: .initialContent)
        isEnabled = c.value(.isEnabled, or: true)
        if decoder.codingPath.isEmpty { localizeName(chinese: L10n.isChinese) }
    }

    mutating func localizeName(chinese: Bool) {
        let templateID = id
        if kind == .builtin, let original = ConfigStore.templateDefaults.first(where: { $0.id == templateID }),
           original.builtinKey == builtinKey, original.ext == ext {
            name = L10n.defaultName(name, source: original.name, chinese: chinese)
            baseName = L10n.defaultName(baseName, source: original.baseName, chinese: chinese)
        }
    }
}

extension FolderItem {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        path = try c.decode(String.self, forKey: .path)
        name = c.value(.name, or: (path as NSString).lastPathComponent)
        isEnabled = c.value(.isEnabled, or: true)
        if decoder.codingPath.isEmpty { localizeName(chinese: L10n.isChinese) }
    }

    mutating func localizeName(chinese: Bool) {
        let folderID = id
        if let original = ConfigStore.folderDefaults.first(where: { "folder." + $0.1 == folderID }) {
            name = L10n.defaultName(name, source: original.0, chinese: chinese)
        }
    }
}

extension HotKeySpec {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        keyCode = c.value(.keyCode, or: Self.defaultQuickPanel.keyCode)
        modifiers = c.value(.modifiers, or: Self.defaultQuickPanel.modifiers)
    }
}

extension LastUsedChoices {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pathFormat = c.value(.pathFormat, or: .shell)
        imagePreset = c.value(.imagePreset, or: .jpg)
        imageQuality = c.value(.imageQuality, or: 0.85)
        moveFolderPath = try? c.decodeIfPresent(String.self, forKey: .moveFolderPath)
        copyFolderPath = try? c.decodeIfPresent(String.self, forKey: .copyFolderPath)
        openFolderPath = try? c.decodeIfPresent(String.self, forKey: .openFolderPath)
        recentFolderPaths = c.value(.recentFolderPaths, or: [])
    }
}

extension ModuleToggles {
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        for key in c.allKeys {
            self[key.stringValue] = c.value(key, or: true)
        }
    }
}

extension AppConfig {
    /// 访达进程的首选语言可能与主程序不同，传递主程序实际采用的语言。
    var finderConfig: AppConfig {
        var copy = self
        copy.language = language.resolved
        // 菜单只把模板 ID 发回主程序。正文和源文件路径不进入扩展及其偏好设置。
        for index in copy.templates.indices
        where copy.templates[index].initialContent != nil || copy.templates[index].customPath != nil {
            copy.templates[index].initialContent = nil
            copy.templates[index].customPath = nil
        }
        return copy
    }

    /// 单独解码的项目用当前语言，整份配置按自己的语言统一转换，避免切换时混用两种文字。
    mutating func localizeDefaults() {
        let chinese = language.resolved == .simplifiedChinese
        for index in templates.indices { templates[index].localizeName(chinese: chinese) }
        for index in openInApps.indices { openInApps[index].localizeName(chinese: chinese) }
        for index in folders.indices { folders[index].localizeName(chinese: chinese) }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let losses = decoder.userInfo[DecodeLosses.key] as? DecodeLosses

        func list<T: Decodable>(_ key: CodingKeys, or fallback: () -> [T]) -> [T] {
            guard c.contains(key) else {
                losses?.usedDefaults = true
                return fallback()
            }
            guard let items = try? c.decode([Lossy<T>].self, forKey: key) else {
                losses?.count += 1
                return fallback()
            }
            return items.compactMap(\.value)
        }

        templates = list(.templates, or: ConfigStore.defaultTemplates)
        openInApps = list(.openInApps, or: ConfigStore.defaultOpenApps)
        folders = list(.folders, or: ConfigStore.defaultFolders)
        modules = c.value(.modules, or: ModuleToggles())
        language = c.value(.language, or: .system)
        operationFeedback = c.value(.operationFeedback, or: .all)
        autoOpenNewFile = c.value(.autoOpenNewFile, or: true)
        autoRenameNewFile = c.value(.autoRenameNewFile, or: true)
        quickPanelHotKey = c.value(.quickPanelHotKey, or: .defaultQuickPanel)
        quickPanelEnabled = c.value(.quickPanelEnabled, or: true)
        primaryTerminalID = try? c.decodeIfPresent(String.self, forKey: .primaryTerminalID)
        primaryEditorID = try? c.decodeIfPresent(String.self, forKey: .primaryEditorID)
        lastChoices = c.value(.lastChoices, or: LastUsedChoices())

        // 保留已有顺序，去掉重复和不认识的，把缺的补到末尾
        var order: [String] = []
        let saved: [String] = c.value(.moduleOrder, or: [])
        for key in saved + ModuleToggles.canonicalOrder
        where ModuleToggles.canonicalOrder.contains(key) && !order.contains(key) {
            order.append(key)
        }
        moduleOrder = order
        localizeDefaults()
    }
}
