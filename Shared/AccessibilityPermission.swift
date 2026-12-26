import Foundation
import ApplicationServices

/// 辅助功能权限（替用户在访达里按键时需要：新建后改名、切换显示隐藏文件）
enum AccessibilityPermission {
    static var isTrusted: Bool { AXIsProcessTrusted() }

    /// 弹出系统授权提示（系统只在前几次显示）
    static func promptIfNeeded() {
        _ = AXIsProcessTrustedWithOptions(
            [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    }
}
