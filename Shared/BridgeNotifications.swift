import Foundation

/// 主程序与按需加载的 SettingsUI.framework 之间的进程内通知契约。
/// 两边各自编译 Shared/，不能共享 Swift 静态单例，但共享同一个 Foundation NotificationCenter.default。
extension Notification.Name {
    static let srcCheckForUpdates = Notification.Name("com.zxl.superrightclick.checkForUpdates")
    static let srcAutomaticUpdatesChanged = Notification.Name("com.zxl.superrightclick.automaticUpdatesChanged")
    static let srcUpdateStatusChanged = Notification.Name("com.zxl.superrightclick.updateStatusChanged")
    static let srcRequestUpdateStatus = Notification.Name("com.zxl.superrightclick.requestUpdateStatus")

    /// 设置已保存。language 和 operationFeedback 跨模块传递各自的原始字符串值。
    static let srcConfigDidChange = Notification.Name("com.zxl.superrightclick.configDidChange")

    /// 设置窗口已打开时切换到指定页签；userInfo["pane"] 为 Pane.rawValue
    static let srcSelectSettingsPane = Notification.Name("com.zxl.superrightclick.selectSettingsPane")

    /// 批量改名窗口发起执行；userInfo["data"] 为 JSON 编码的 BatchRenameExecuteRequest
    static let srcBatchRenameExecute = Notification.Name("com.zxl.superrightclick.batchRename.execute")

    /// 主程序向批量改名窗口汇报进度；userInfo["data"] 为 JSON 编码的 BatchRenameProgressPayload
    static let srcBatchRenameProgress = Notification.Name("com.zxl.superrightclick.batchRename.progress")

    /// userInfo["data"] 为 JSON 编码的 BatchRenameFinishPayload。
    /// completedPaths 为成功项的原路径 [String]，completedDestinations 为原路径到实际落点的 [String: String]。
    static let srcBatchRenameFinish = Notification.Name("com.zxl.superrightclick.batchRename.finish")
    static let srcBatchRenameUndone = Notification.Name("com.zxl.superrightclick.batchRename.undone")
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
    var retryTargets: [String: RetryTarget]?

    struct RetryTarget: Codable, Equatable {
        let index: Int
        let name: String
    }

    func makePlan() -> BatchRenamePlan {
        let urls = files.map { URL(fileURLWithPath: $0.path) }
        // 重试仍由规则生成并校验文件名，不把通知中的名字直接拼成路径。
        // 目标是否已被占用交给 FileOps 按链/环独立检查、回滚，避免一组阻塞其余组。
        let plan = BatchRenamePlan.build(urls: urls, rules: rules, checkExistingOnDisk: retryTargets == nil,
                                         originalIndices: retryTargets?.mapValues(\.index) ?? [:])
        if let targets = retryTargets {
            guard plan.items.count == targets.count,
                  plan.items.allSatisfy({ targets[$0.sourceURL.path]?.name == $0.newName }) else {
                return BatchRenamePlan(items: [])
            }
        }
        return plan
    }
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
        var sourcePath: String?
    }

    var isAllSucceeded: Bool { failedItems.isEmpty && permissionDeniedFolder == nil }
}

/// 行始终按首次选区排列。每轮执行只使用待处理方案，完成记录只以原路径为键。
struct BatchRenameSession {
    private(set) var rows: [BatchRenameItem] = []
    private(set) var plan = BatchRenamePlan(items: [])
    private(set) var completedDestinations: [String: String] = [:]
    private(set) var undonePaths: Set<String> = []
    private var completedRequest: [String: String] = [:]
    private(set) var failures: [String: String] = [:]
    private(set) var lastRules: BatchRenameRules?
    private(set) var resultError: String?
    private var originalIndices: [String: Int] = [:]
    private var pending: [BatchRenameItem] = []

    var hasResults: Bool { lastRules != nil }
    var isFinished: Bool { hasResults && pending.isEmpty && resultError == nil }
    var blockingConflict: BatchRenameConflict? {
        plan.conflicts.first { conflict in
            if hasResults, case .occupiedByUnselected = conflict { return false }
            return true
        }
    }

    func preview(sources: BatchRenamePlan.Sources, rules: BatchRenameRules) -> BatchRenamePlan {
        guard hasResults else { return BatchRenamePlan.build(sources: sources, rules: rules) }
        if rules == lastRules { return BatchRenamePlan(items: pending) }
        return BatchRenamePlan.build(urls: pending.map(\.sourceURL), rules: rules,
                                     originalIndices: originalIndices)
    }

    mutating func updatePreview(_ preview: BatchRenamePlan) {
        plan = preview
        guard hasResults else {
            rows = preview.items
            return
        }
        for item in preview.items {
            if let index = originalIndices[item.sourceURL.path] { rows[index] = item }
        }
    }

    func request(files: [FileSelection], rules: BatchRenameRules) -> BatchRenameExecuteRequest {
        let requestID = UUID().uuidString
        guard hasResults else {
            return BatchRenameExecuteRequest(requestID: requestID, files: files, rules: rules)
        }
        var targets: [String: BatchRenameExecuteRequest.RetryTarget] = [:]
        for item in plan.changedItems {
            let path = item.sourceURL.path
            if let index = originalIndices[path], completedDestinations[path] == nil {
                targets[path] = .init(index: index, name: item.newName)
            }
        }
        return BatchRenameExecuteRequest(requestID: requestID, files: files.filter { targets[$0.path] != nil },
                                          rules: rules, retryTargets: targets)
    }

    mutating func finish(_ result: BatchRenameFinishPayload, rules: BatchRenameRules,
                         completedPaths: [String]?, destinations: [String: String]?) {
        if !hasResults {
            for (index, item) in rows.enumerated() { originalIndices[item.sourceURL.path] = index }
        }
        lastRules = rules
        let attempted = plan.changedItems
        let paths = Set(attempted.map { $0.sourceURL.path })
        // 旧版通知只可在全成或全败时推断结果；部分成功时不能按文件名猜测。
        let completed = Set(completedPaths ?? (result.succeededCount == paths.count ? Array(paths) : []))
        guard completed.count == result.succeededCount, completed.isSubset(of: paths) else {
            resultError = L10n.text("无法核实哪些文件已改名，请在访达中重新选择")
            plan = BatchRenamePlan(items: [])
            return
        }
        var reasons: [String: String] = [:]
        var byName: [String: String] = [:]
        for failure in result.failedItems {
            if let path = failure.sourcePath { reasons[path] = failure.reason }
            else { byName[failure.fileName] = failure.reason }
        }
        failures.removeAll()
        pending.removeAll()
        for item in attempted {
            let path = item.sourceURL.path
            if completed.contains(path) {
                completedDestinations[path] = destinations?[path] ?? item.destinationURL.path
                completedRequest[path] = result.requestID
            } else {
                pending.append(item)
                failures[path] = reasons[path] ?? byName[item.originalName] ?? L10n.text("同批里有冲突，未执行")
            }
        }
        plan = BatchRenamePlan(items: pending)
    }

    /// 仅撤销该轮实际恢复的行。用户主动撤销的文件不参与“仅重试失败项”。
    mutating func didUndo(requestID: String, paths: [String]) {
        for path in paths where completedRequest[path] == requestID {
            completedRequest.removeValue(forKey: path)
            completedDestinations.removeValue(forKey: path)
            undonePaths.insert(path)
        }
    }
}
