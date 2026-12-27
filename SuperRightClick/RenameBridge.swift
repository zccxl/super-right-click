import AppKit

/// 新建文件后，在访达里选中它并进入改名状态：
/// AppleScript 选中文件 → 模拟回车（访达里对选中项按回车就是改名）
enum RenameBridge {
    enum Outcome {
        case renaming
        /// 文件建好了，但没能进入改名，原因给用户看
        case stopped(String)
    }

    private static let queue = DispatchQueue(label: "com.zxl.superrightclick.rename", qos: .userInitiated)
    private static var latest = UUID()

    static func begin(_ url: URL, expected: FileIdentity?, done: @escaping (Outcome) -> Void) {
        let id = UUID()
        latest = id
        guard FinderBridge.isFinderActive else {
            return done(.stopped(L10n.text("访达不在前台，没有进入改名")))
        }
        guard let expected else { return done(.stopped(L10n.text("无法核实选区，请在访达中重新选择"))) }
        guard AccessibilityPermission.isTrusted else {
            AccessibilityPermission.promptIfNeeded()
            return done(.stopped(L10n.text("要新建后直接改名，请在「辅助功能」里允许超右")))
        }
        let deadline = DispatchTime.now() + 3
        queue.async {
            guard DispatchTime.now() < deadline, FileIdentity.capture(url)?.sameFile(as: expected) == true else {
                DispatchQueue.main.async {
                    if latest == id { done(.stopped(L10n.text("访达窗口或选区已变化，已跳过改名"))) }
                }
                return
            }
            let result = Shell.run("/usr/bin/osascript", ["-e", selectionScript, url.path])
            let unchanged = FileIdentity.capture(url)?.sameFile(as: expected) == true
            DispatchQueue.main.async {
                guard latest == id else { return }
                if !result.succeeded, FinderBridge.errorNumber(result.output) == -1743 {
                    done(.stopped(L10n.text("要新建后直接改名，请允许超右控制访达（系统设置 → 隐私与安全性 → 自动化）")))
                } else if !result.succeeded || DispatchTime.now() >= deadline {
                    done(.stopped(L10n.text("访达没有响应，没能直接进入改名")))
                } else if result.output.trimmingCharacters(in: .whitespacesAndNewlines) == "outside" {
                    done(.stopped(L10n.text("文件在「%@」中，请在该文件夹中改名", url.deletingLastPathComponent().lastPathComponent)))
                } else if unchanged, result.output.trimmingCharacters(in: .whitespacesAndNewlines) == "ready",
                          FinderBridge.press(36) {
                    done(.renaming)
                } else {
                    done(.stopped(L10n.text("访达窗口或选区已变化，已跳过改名")))
                }
            }
        }
    }

    // 参数单独传入，文件名中的引号及换行不参与脚本解析。等待期间切换窗口或选区时放弃按键。
    static let selectionScript = """
        on run argv
            set createdFile to (POSIX file (item 1 of argv)) as alias
            with timeout of 2 seconds
                tell application "Finder"
                    if not frontmost then return "inactive"
                    set originalFolder to insertion location as alias
                    if (container of createdFile as alias) is not originalFolder then return "outside"
                    select createdFile
                    delay 0.2
                    if not frontmost then return "inactive"
                    if (insertion location as alias) is not originalFolder then return "changed"
                    set picked to selection as alias list
                    if (count of picked) is not 1 then return "changed"
                    if (item 1 of picked) is not createdFile then return "changed"
                    return "ready"
                end tell
            end timeout
        end run
        """
}
