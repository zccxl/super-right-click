import AppKit

/// 请访达代办
enum FinderBridge {
    private static let automationDenied = Problem(
        reason: L10n.text("没有允许超右控制访达（系统设置 → 隐私与安全性 → 自动化）")
    )

    /// 测试时可关掉，避免在跑测试时弹出访达窗口
    static var revealEnabled = true

    static var isFinderActive: Bool {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder"
    }

    /// 只在访达已经是前台 App 时选中新产物，不把用户从别的 App 抢走。
    static func revealIfFinderActive(_ urls: [URL]) {
        guard revealEnabled, !urls.isEmpty, isFinderActive else { return }
        let reveal = { NSWorkspace.shared.activateFileViewerSelecting(urls) }
        if Thread.isMainThread { reveal() } else { DispatchQueue.main.async(execute: reveal) }
    }

    /// 在访达里选中多个文件（AppleScript 兜底；需要自动化权限）。
    static func select(_ urls: [URL], activate: Bool = false) -> Problem? {
        guard !urls.isEmpty else { return nil }
        let script = """
            on run argv
                set targetItems to {}
                repeat with p in argv
                    try
                        set end of targetItems to (POSIX file p) as alias
                    end try
                end repeat
                with timeout of 10 seconds
                    tell application "Finder"
                        \(activate ? "activate" : "")
                        select targetItems
                    end tell
                end timeout
            end run
            """
        let result = Shell.run("/usr/bin/osascript", ["-e", script] + urls.map(\.path))
        guard !result.succeeded else { return nil }
        switch errorNumber(result.output) {
        case -1743: return automationDenied
        case -128: return Problem(reason: L10n.text("已取消"))
        default: return Problem(reason: L10n.text("访达没能选中这些文件"))
        }
    }

    // MARK: - 移动 / 复制

    /// 超右被隐私保护挡住的文件（其他 App 的文件夹等），访达往往可以动。
    /// 那里已经有同名的，访达会报错，不会覆盖。成功返回 nil
    static func transfer(_ source: URL, into folder: URL, mode: FileOps.Mode) -> Problem? {
        transferDetailed(source, into: folder, mode: mode).problem
    }

    /// 同 `transfer`，但额外尽量找回访达实际落盘的名字（重名时访达会自动加序号）。
    static func transferDetailed(_ source: URL, into folder: URL, mode: FileOps.Mode)
        -> (destination: FileSelection?, problem: Problem?) {
        let before = try? Set(FileManager.default.contentsOfDirectory(atPath: folder.path))
        let sourceIdentity = FileIdentity.capture(source)
        // 在后台另起进程做：拷大文件可能要很久。路径当参数传，名字里有引号也不会出错；
        // 转成文本交给访达自己去找，超右不用先碰那个文件
        let script = """
            on run argv
                set srcHFSPath to (POSIX file (item 1 of argv)) as text
                set destHFSPath to (POSIX file (item 2 of argv)) as text
                set shouldDuplicate to (item 3 of argv is "copy")
                with timeout of 86400 seconds
                    tell application "Finder"
                        if shouldDuplicate then
                            set placed to duplicate item srcHFSPath to folder destHFSPath
                        else
                            set placed to move item srcHFSPath to folder destHFSPath
                        end if
                        try
                            return POSIX path of (placed as alias)
                        on error
                            return ""
                        end try
                    end tell
                end timeout
            end run
            """
        let result = Shell.run("/usr/bin/osascript", ["-e", script, source.path, folder.path,
                                                      mode == .copy ? "copy" : "move"])
        guard result.succeeded else {
            switch errorNumber(result.output) {
            case -1743:
                return (nil, automationDenied)
            case -128: return (nil, Problem(reason: L10n.text("已取消")))
            case -15267, -48: return (nil, Problem(reason: L10n.text("那里已经有同名的文件")))
            default: return (nil, Problem(reason: L10n.text("macOS 不让超右访问它"), isPrivacyBlock: true))
            }
        }
        // osascript 额外写一个换行符，保留文件名本身的空白字符。
        let path = result.output.hasSuffix("\n") ? String(result.output.dropLast()) : result.output
        return (verifiedDestination(path, in: folder, mode: mode, before: before,
                                    sourceIdentity: sourceIdentity), nil)
    }

    static func verifiedDestination(_ path: String, in folder: URL, mode: FileOps.Mode,
                                    before: Set<String>?, sourceIdentity: FileIdentity?) -> FileSelection? {
        guard path.hasPrefix("/") else { return nil }
        let url = URL(fileURLWithPath: path).standardizedFileURL
        guard FileOps.Item(url.deletingLastPathComponent()).isSame(as: FileOps.Item(folder)),
              let placed = FileSelection(url) else { return nil }
        if mode == .move {
            guard let sourceIdentity else { return nil }
            if sourceIdentity.volume == placed.identity.volume {
                return placed.identity.sameFile(as: sourceIdentity) ? placed : nil
            }
        }
        guard let before, !before.contains(url.lastPathComponent) else { return nil }
        return placed
    }

    // MARK: - 废纸篓移回兜底

    /// 直接 moveItem 被权限/跨卷挡住时，请访达把废纸篓里的文件移回原目录。
    /// 成功返回 nil；失败返回给用户看的原因。
    static func restoreFromTrash(_ trashedURL: URL, to source: URL) -> Problem? {
        let destinationFolder = source.deletingLastPathComponent()
        let script = """
            on run argv
                set src to (POSIX file (item 1 of argv)) as alias
                set destFolder to (POSIX file (item 2 of argv)) as alias
                with timeout of 120 seconds
                    tell application "Finder"
                        move src to destFolder
                    end tell
                end timeout
            end run
            """
        let result = Shell.run("/usr/bin/osascript", ["-e", script, trashedURL.path, destinationFolder.path])
        guard !result.succeeded else { return nil }
        switch errorNumber(result.output) {
        case -1743:
            return automationDenied
        case -128: return Problem(reason: L10n.text("已取消"))
        case -15267, -48: return Problem(reason: L10n.text("原位置已经有同名文件了，没有覆盖"))
        case -1728: return Problem(reason: L10n.text("废纸篓里找不到它了"), isGone: true)
        default:
            return Problem(reason: L10n.text("访达没能把它移回原处，请打开废纸篓手动拖回"), isPrivacyBlock: true)
        }
    }

    /// osascript 把错误编号写在最后的括号里，例如 “(-15267)”
    private static func errorNumber(_ output: String) -> Int? {
        guard let open = output.lastIndex(of: "("), let close = output[open...].firstIndex(of: ")") else { return nil }
        return Int(output[output.index(after: open)..<close])
    }

    // MARK: - 按键

    static var running: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first
    }

    /// 替用户在访达里按一个键（需要辅助功能权限）。
    /// 按键只发给访达：就算用户这时切到了聊天窗口，也不会在那里按出一个回车。
    /// 默认只在访达还在最前面时按；和选中了什么无关的快捷键，在后台按也可以
    static func press(_ key: CGKeyCode, _ modifiers: CGEventFlags = [], onlyIfActive: Bool = true) -> Bool {
        guard AccessibilityPermission.isTrusted, let finder = running,
              finder.isActive || !onlyIfActive else { return false }
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down) else { return false }
            // 用户可能还按着 Control（Control + 点按 = 右键），不能混进来
            event.flags = modifiers
            event.postToPid(finder.processIdentifier)
        }
        return true
    }
}
