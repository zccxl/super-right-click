import Foundation

/// 主程序与按需加载的 SettingsUI.framework 之间的进程内通知契约。
/// 两边各自编译 Shared/，不能共享 Swift 静态单例，但共享同一个 Foundation NotificationCenter.default。
extension Notification.Name {
    static let srcCheckForUpdates = Notification.Name("com.zxl.superrightclick.checkForUpdates")
    static let srcAutomaticUpdatesChanged = Notification.Name("com.zxl.superrightclick.automaticUpdatesChanged")
    static let srcUpdateStatusChanged = Notification.Name("com.zxl.superrightclick.updateStatusChanged")
    static let srcRequestUpdateStatus = Notification.Name("com.zxl.superrightclick.requestUpdateStatus")

    /// 设置界面保存了配置（热键、目录、开关等变更），主程序立即刷新热键与状态
    static let srcConfigDidChange = Notification.Name("com.zxl.superrightclick.configDidChange")

    /// 设置窗口已打开时切换到指定页签；userInfo["pane"] 为 Pane.rawValue
    static let srcSelectSettingsPane = Notification.Name("com.zxl.superrightclick.selectSettingsPane")

    /// 批量改名窗口发起执行；userInfo["data"] 为 JSON 编码的 BatchRenameExecuteRequest
    static let srcBatchRenameExecute = Notification.Name("com.zxl.superrightclick.batchRename.execute")

    /// 主程序向批量改名窗口汇报进度；userInfo["data"] 为 JSON 编码的 BatchRenameProgressPayload
    static let srcBatchRenameProgress = Notification.Name("com.zxl.superrightclick.batchRename.progress")

    /// 主程序向批量改名窗口汇报完成/失败；userInfo["data"] 为 JSON 编码的 BatchRenameFinishPayload
    static let srcBatchRenameFinish = Notification.Name("com.zxl.superrightclick.batchRename.finish")
}

enum UpdatePreferences {
    static let automatic = "updates.automatic"
    static var installedVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "–"
    }
}

struct BatchRenameExecuteRequest: Codable, Equatable {
    var requestID: String
    var files: [FileSelection]
    var rules: BatchRenameRules
}

struct BatchRenameProgressPayload: Codable, Equatable {
    var requestID: String
    var completed: Int
    var total: Int
}

struct BatchRenameFinishPayload: Codable, Equatable {
    var requestID: String
    var succeededCount: Int
    var failedItems: [FailedItem]
    var privacyBlockedPath: String?
    var permissionDeniedFolder: String?

    struct FailedItem: Codable, Equatable {
        var fileName: String
        var reason: String
    }

    var isAllSucceeded: Bool { failedItems.isEmpty && permissionDeniedFolder == nil }
}
