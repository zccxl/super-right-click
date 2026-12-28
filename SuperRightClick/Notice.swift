import Foundation

/// 给用户看的一条提示（支持进度条与可撤销操作按钮）
struct Notice: Equatable {
    enum Kind: Equatable { case success, info, attention, working, failure }

    var kind: Kind
    var title: String
    var detail: String?
    /// 显示几秒；不写就按字数估算（可撤销提示默认至少 3.5 秒）
    var seconds: Double?
    /// 进度条 0.0...1.0（仅 working 态使用，nil 表示不确定进度）
    var progress: Double?
    var jobID: Int?
    /// 主动查询的结果本身就是用户要查看的内容。
    var isQueryResult = false
    /// 若此条提示代表可撤销的成功操作，点击浮层右侧「撤销」按钮时调用
    /// 参数为回调：撤销完成后返回更新后的文案（成功标题或失败 Problem），浮层原地刷新
    var undoLabel: String?
    var onUndo: ((@escaping (Result<String, Problem>) -> Void) -> Void)?

    var isUndoable: Bool { onUndo != nil }

    func shouldShow(in mode: OperationFeedback) -> Bool {
        if isQueryResult { return true }
        switch mode {
        case .all: return true
        case .issuesOnly: return kind == .failure || kind == .attention
        case .off: return false
        }
    }

    static func == (lhs: Notice, rhs: Notice) -> Bool {
        lhs.kind == rhs.kind && lhs.title == rhs.title && lhs.detail == rhs.detail
            && lhs.seconds == rhs.seconds && lhs.progress == rhs.progress && lhs.jobID == rhs.jobID
            && lhs.isQueryResult == rhs.isQueryResult
            && lhs.undoLabel == rhs.undoLabel && lhs.isUndoable == rhs.isUndoable
    }

    var duration: Double {
        if let seconds { return seconds }
        if isUndoable { return 3.6 }
        let reading = Double(title.count + (detail?.count ?? 0)) * 0.1
        switch kind {
        case .success, .working: return min(max(detail == nil ? 1.6 : 2.4, reading), 4)
        case .info, .attention: return min(max(2.4, reading), 6)
        case .failure: return min(max(4.5, reading + 1.5), 10)
        }
    }
}

extension Notice {
    typealias Failure = (name: String, problem: Problem)

    /// 一批里有没办成的：说清楚成了几项、哪几项没成、为什么
    static func failure(_ verb: String, done: Int = 0, _ failed: [Failure]) -> Notice {
        let title: String
        if done > 0 {
            title = L10n.text("%1$@了 %2$@ 项，另外 %3$@ 项没能%1$@", verb, done, failed.count)
        } else if failed.count == 1 {
            title = L10n.text("「%@」没能%@", failed[0].name, verb)
        } else {
            title = L10n.text("%@ 项都没能%@", failed.count, verb)
        }
        let reasons = Set(failed.map(\.problem.reason))
        let detail: String
        if reasons.count == 1, done == 0 {
            detail = failed[0].problem.reason
        } else {
            let shown = failed.prefix(3).map { L10n.text("%@：%@", $0.name, $0.problem.reason) }
            let more = failed.count > shown.count ? [L10n.text("还有 %@ 项", failed.count - shown.count)] : []
            detail = (shown + more).joined(separator: "\n")
        }
        return Notice(kind: .failure, title: title, detail: detail)
    }
}

/// 移动、复制或粘贴一批文件的结果
struct TransferReport {
    let verb: String
    let folder: URL
    var done: [URL] = []
    /// 源 URL 到实际落盘 URL 的映射（供 UndoCenter 精确回退）
    var transfers: [UndoCenter.TransferItem] = []
    var copies: [UndoCenter.ProductItem] = []
    /// 因为重名而换了名字的，现在的位置
    var renamed: [URL] = []
    /// 本来就在目标文件夹里的
    var alreadyThere: [URL] = []
    var skipped: [URL] = []
    var failed: [(source: URL, problem: Problem)] = []

    var notice: Notice {
        let place = L10n.text("「%@」", folder.lastPathComponent)
        guard failed.isEmpty else {
            return .failure(verb, done: done.count, failed.map { ($0.source.lastPathComponent, $0.problem) })
        }
        if done.isEmpty {
            guard !alreadyThere.isEmpty else {
                return Notice(kind: .info, title: L10n.text("已跳过 %@ 项", skipped.count))
            }
            let what = alreadyThere.count == 1 ? L10n.text("「%@」", alreadyThere[0].lastPathComponent) : L10n.text("这 %@ 项", alreadyThere.count)
            return Notice(kind: .info, title: L10n.text("%@已经在%@里了", what, place))
        }
        let title = done.count == 1 ? L10n.text("已%@到%@", verb, place) : L10n.text("已%@ %@ 项到%@", verb, done.count, place)
        var details: [String] = []
        if done.count == 1, let new = renamed.first {
            details.append(L10n.text("那里有同名的，已改名为「%@」", new.lastPathComponent))
        } else if !renamed.isEmpty {
            details.append(L10n.text("其中 %@ 项重名，已自动加上序号", renamed.count))
        }
        if !skipped.isEmpty { details.append(L10n.text("已跳过 %@ 项", skipped.count)) }
        if !alreadyThere.isEmpty { details.append(L10n.text("另外 %@ 项本来就在那里", alreadyThere.count)) }
        return Notice(kind: .success, title: title, detail: details.isEmpty ? nil : details.joined(separator: "\n"))
    }
}
