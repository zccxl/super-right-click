import Foundation

/// 配置存储：~/Library/Application Support/SuperRightClick/config.json
///
/// 只有主程序读写这个文件；沙盒里的扩展每次弹菜单前经本地通道来取。
/// 读不懂的配置绝不直接覆盖：先给原文件留底，再换回上次的备份。
enum ConfigStore {
    /// 配置出过问题、已经自动处理时，用一句话告诉用户
    static var onTrouble: ((String) -> Void)?

    static let dirURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("SuperRightClick", isDirectory: true)
    static let configURL = dirURL.appendingPathComponent("config.json")
    /// 上一次成功保存的内容
    static var backupURL: URL { dirURL.appendingPathComponent("config.backup.json") }
    static var cutboardURL: URL { dirURL.appendingPathComponent("cutboard.json") }

    /// 右键请求来自多个线程；修复配置时不能两边同时动手
    private static let lock = NSLock()
    // 主程序和设置框架各有一份静态状态。只复用字节完全相同的配置，避免漏掉等长修改。
    private struct CachedRead {
        let data: Data
        let config: AppConfig
        let revision = UUID()
        // 旧文件没有 Winc 时，默认开关随安装状态变化。
        let detectedWinc: Bool?

        func matches(_ bytes: Data) -> Bool {
            guard data == bytes else { return false }
            guard let detectedWinc else { return true }
            return detectedWinc == OpenInApp.isInstalled(bundleID: wincBundleID)
        }
    }
    private static var lastRead: CachedRead?

    static func load() -> AppConfig {
        snapshot().config
    }

    /// 版本只在本次进程内有效。老扩展、主程序重启和读盘失败都会触发全量同步。
    static func snapshot() -> (config: AppConfig, revision: UUID?) {
        lock.lock()
        defer { lock.unlock() }

        let data: Data
        do {
            data = try Data(contentsOf: configURL)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            let fresh = makeDefault()
            _ = try? write(fresh)
            return (fresh, nil)
        } catch {
            // 只是暂时读不到（权限、磁盘忙），先用备份顶着，不要写回去
            AppLog.write(L10n.text("读取设置失败"), error: error)
            return (backup() ?? makeDefault(), nil)
        }

        if let lastRead, lastRead.matches(data) { return (lastRead.config, lastRead.revision) }
        lastRead = nil
        if let (config, losses, detectedWinc) = decode(data) {
            if losses.count > 0, let kept = keepDamaged(data) {
                _ = try? write(config)
                report(L10n.text("设置文件里有 %@ 项读不懂，已经跳过。原文件留在 %@", losses.count, kept.lastPathComponent))
            } else if losses.count == 0, !losses.usedDefaults, data.count <= 256 * 1024 {
                // 缺少列表的旧配置要重新探测系统目录及应用。大模板不常驻。
                lastRead = CachedRead(data: data, config: config, detectedWinc: detectedWinc)
            }
            return (config, lastRead?.revision)
        }

        let kept = keepDamaged(data)
        let restored = backup()
        let config = restored ?? makeDefault()
        // 留底没写成就先不动原文件
        if let kept {
            _ = try? write(config)
            report(L10n.text("设置文件损坏，已换回%@。原文件留在 %@", restored == nil ? L10n.text("默认设置") : L10n.text("上次保存的设置"), kept.lastPathComponent))
        }
        return (config, nil)
    }

    @discardableResult
    static func save(_ config: AppConfig) throws -> String? {
        lock.lock()
        defer { lock.unlock() }
        return try write(config)
    }

    private static func write(_ config: AppConfig) throws -> String? {
        try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(config)
        try data.write(to: configURL, options: .atomic)
        do {
            try data.write(to: backupURL, options: .atomic)
            return nil
        } catch {
            let warning = L10n.text("设置已保存，备份更新失败。下次保存时将重试。")
            report(warning)
            return warning
        }
    }

    private static func decode(_ data: Data) -> (config: AppConfig, losses: DecodeLosses, detectedWinc: Bool?)? {
        let losses = DecodeLosses()
        let decoder = JSONDecoder()
        decoder.userInfo[DecodeLosses.key] = losses
        guard var config = try? decoder.decode(AppConfig.self, from: data) else { return nil }
        let detectedWinc = addWincIfMissing(to: &config.openInApps)
        return (config, losses, detectedWinc)
    }

    private static func backup() -> AppConfig? {
        (try? Data(contentsOf: backupURL)).flatMap(decode)?.config
    }

    private static func keepDamaged(_ data: Data) -> URL? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let url = dirURL.appendingPathComponent("config-损坏-\(formatter.string(from: Date())).json")
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            AppLog.write(L10n.text("损坏的设置没能留底"), error: error)
            return nil
        }
    }

    private static func report(_ message: String) {
        AppLog.write(message)
        onTrouble?(message)
    }

    // MARK: 剪切暂存（主程序维护；扩展随配置一起取走）

    struct CutBoard: Codable {
        let id: UUID
        let files: [FileSelection]
    }

    static func readCutBoard() -> CutBoard? {
        guard let data = try? Data(contentsOf: cutboardURL) else { return nil }
        return try? JSONDecoder().decode(CutBoard.self, from: data)
    }

    static func readCutPaths() -> [String] {
        guard let data = try? Data(contentsOf: cutboardURL) else { return [] }
        if let board = try? JSONDecoder().decode(CutBoard.self, from: data) {
            return board.files.map(\.path)
        }
        // 旧暂存可显示、取消，缺少身份的文件要重新剪切。
        return (try? JSONDecoder().decode([String].self, from: data)) ?? []
    }

    @discardableResult
    static func writeCutBoard(_ files: [FileSelection]) throws -> CutBoard? {
        guard !files.isEmpty else {
            if FileManager.default.fileExists(atPath: cutboardURL.path) {
                try FileManager.default.removeItem(at: cutboardURL)
            }
            return nil
        }
        try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        let board = CutBoard(id: UUID(), files: files)
        try JSONEncoder().encode(board).write(to: cutboardURL, options: .atomic)
        return board
    }

    // MARK: 默认配置

    static func makeDefault() -> AppConfig {
        AppConfig(
            templates: defaultTemplates(),
            openInApps: defaultOpenApps(),
            folders: defaultFolders(),
            modules: ModuleToggles()
        )
    }

    static let templateDefaults = [
        TemplateItem(id: "tpl.txt", name: "文本文档", baseName: "新建文本文档", ext: "txt",
                     symbol: "doc.plaintext", kind: .builtin, builtinKey: "txt"),
        TemplateItem(id: "tpl.md", name: "Markdown", baseName: "新建Markdown", ext: "md",
                     symbol: "chevron.left.forwardslash.chevron.right", kind: .builtin, builtinKey: "md"),
        TemplateItem(id: "tpl.rtf", name: "RTF 文稿", baseName: "新建RTF文稿", ext: "rtf",
                     symbol: "doc.text", kind: .builtin, builtinKey: "rtf"),
        TemplateItem(id: "tpl.docx", name: "Word 文档", baseName: "新建Word文档", ext: "docx",
                     symbol: "doc.richtext", kind: .builtin, builtinKey: "docx"),
        TemplateItem(id: "tpl.xlsx", name: "Excel 表格", baseName: "新建Excel表格", ext: "xlsx",
                     symbol: "tablecells", kind: .builtin, builtinKey: "xlsx"),
        TemplateItem(id: "tpl.pptx", name: "PPT 演示文稿", baseName: "新建PPT演示文稿", ext: "pptx",
                     symbol: "rectangle.stack", kind: .builtin, builtinKey: "pptx"),
    ]

    static func defaultTemplates() -> [TemplateItem] {
        templateDefaults.map { item in
            var localized = item
            localized.name = L10n.text(item.name)
            localized.baseName = L10n.text(item.baseName)
            return localized
        }
    }

    static func defaultOpenApps() -> [OpenInApp] {
        let presets: [(id: String, name: String, symbol: String, bundleID: String, category: String)] = [
            ("terminal", L10n.text("终端"), "terminal", "com.apple.Terminal", "terminal"),
            ("iterm2", "iTerm2", "terminal", "com.googlecode.iterm2", "terminal"),
            ("ghostty", "Ghostty", "terminal", "com.mitchellh.ghostty", "terminal"),
            ("warp", "Warp", "terminal", "dev.warp.Warp-Stable", "terminal"),
            ("vscode", "VS Code", "chevron.left.forwardslash.chevron.right", "com.microsoft.VSCode", "editor"),
            ("cursor", "Cursor", "chevron.left.forwardslash.chevron.right", "com.todesktop.230313mzl4w4u92", "editor"),
        ]
        var apps = presets.map {
            OpenInApp(id: $0.id, name: $0.name, symbol: $0.symbol, bundleID: $0.bundleID,
                      category: $0.category, isEnabled: OpenInApp.isInstalled(bundleID: $0.bundleID))
        }
        addWincIfMissing(to: &apps)
        return apps
    }

    private static let wincBundleID = "com.deeix.winc"

    /// 旧配置保存的是完整列表。只补缺少的 Winc，保留已有条目的名称、顺序和开关。
    @discardableResult
    private static func addWincIfMissing(to apps: inout [OpenInApp]) -> Bool? {
        guard !apps.contains(where: { $0.id == "winc" || $0.bundleID == wincBundleID }) else { return nil }
        let installed = OpenInApp.isInstalled(bundleID: wincBundleID)
        apps.append(OpenInApp(id: "winc", name: "Winc", symbol: "chevron.left.forwardslash.chevron.right",
                              bundleID: wincBundleID, category: "editor", isEnabled: installed))
        return installed
    }

    static let folderDefaults = [("桌面", "Desktop"), ("下载", "Downloads"), ("文稿", "Documents")]

    static func defaultFolders() -> [FolderItem] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return folderDefaults
            .map { FolderItem(id: "folder." + $0.1, name: L10n.text($0.0), path: home.appendingPathComponent($0.1).path) }
            .filter { !$0.isMissing }
    }
}
