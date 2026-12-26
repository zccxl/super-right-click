import AppKit

/// 新建文件后，在访达里选中它并进入改名状态：
/// AppleScript 选中文件 → 模拟回车（访达里对选中项按回车就是改名）
enum RenameBridge {
    enum Outcome {
        case renaming
        /// 文件建好了，但没能进入改名，原因给用户看
        case stopped(String)
    }

    static func begin(_ url: URL, attempt: Int = 0, done: @escaping (Outcome) -> Void) {
        if let error = select(url) {
            // -1743：用户没有允许控制访达，再试也没用
            guard error != -1743 else {
                return done(.stopped(L10n.text("要新建后直接改名，请允许超右控制访达（系统设置 → 隐私与安全性 → 自动化）")))
            }
            // 文件刚写好时访达可能还没看到它，等一下再试
            guard attempt < 5 else { return done(.stopped(L10n.text("访达没有响应，没能直接进入改名"))) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { begin(url, attempt: attempt + 1, done: done) }
            return
        }
        guard AccessibilityPermission.isTrusted else {
            AccessibilityPermission.promptIfNeeded()
            return done(.stopped(L10n.text("要新建后直接改名，请在「辅助功能」里允许超右")))
        }
        // 等访达把文件选中、显示出来
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { pressReturn(attempt: 0, done: done) }
    }

    private static func pressReturn(attempt: Int, done: @escaping (Outcome) -> Void) {
        let returnKey: CGKeyCode = 36
        if FinderBridge.press(returnKey) { return done(.renaming) }
        // 访达还没到前台；一直没来说明用户已经在忙别的，就不打扰了
        guard attempt < 10 else { return done(.stopped(L10n.text("访达不在前台，没有进入改名"))) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { pressReturn(attempt: attempt + 1, done: done) }
    }

    /// 成功返回 nil，否则返回 AppleScript 错误编号
    private static func select(_ url: URL) -> Int? {
        let path = url.path
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        var error: NSDictionary?
        NSAppleScript(source: """
            with timeout of 5 seconds
                tell application "Finder"
                    activate
                    select POSIX file "\(path)"
                end tell
            end timeout
            """)?.executeAndReturnError(&error)
        guard let error else { return nil }
        let number = error[NSAppleScript.errorNumber] as? Int ?? 0
        AppLog.write(L10n.text("在访达里选中文件失败（%@）", number))
        return number
    }
}
