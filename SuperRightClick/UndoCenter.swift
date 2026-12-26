import Foundation

/// 最近一次成功、可撤销事务的记录与执行引擎。
///
/// 线程安全：后台任务完成后 `record`，主线程随时读 `currentTitle`；
/// `undo()` 串行执行，失败时保留可重试的剩余项，成功后清空。
final class UndoCenter {
    static let shared = UndoCenter()

    struct TransferItem {
        let source: URL
        let destination: URL
        let identity: FileIdentity
    }

    enum ProductKind {
        case copy
        case compress
        case extract
        case convertImages
        case mergePDFs
        case newFile
    }

    struct ProductItem {
        let url: URL
        let snapshot: FileSnapshot
        var identity: FileIdentity { snapshot.identity }
    }

    struct RenameItem {
        let oldURL: URL
        let newURL: URL
        let identity: FileIdentity
    }

    struct TrashItem {
        let source: URL
        let trashedURL: URL
        let identity: FileIdentity
    }

    enum Transaction {
        /// 移动 / 粘贴：把落盘文件移回原目录并恢复原名
        case transfer(verb: String, folder: URL, items: [TransferItem])
        /// 复制 / 压缩 / 解压 / 图片处理 / PDF 合并 / 新建：只回收仍属于本批次且未修改的产物
        case products(kind: ProductKind, title: String, items: [ProductItem])
        /// 批量改名：用同样的防冲突中间名策略逆向还原
        case batchRename(items: [RenameItem])
        /// 移到废纸篓：按 trashItem 返回的精确落点移回原处
        case trash(items: [TrashItem])
    }

    /// 生产环境用系统废纸篓；测试可替换成临时目录回收站，避免污染用户废纸篓。
    var trashHandler: (URL) throws -> URL? = { url in
        var resulting: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &resulting)
        return resulting as URL?
    }

    private let stateLock = NSLock()
    private let undoLock = NSLock()
    private var transaction: Transaction?
    private var transactionID = UUID().uuidString

    var current: (title: String, id: String)? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return transaction.map { (Self.title(for: $0), transactionID) }
    }

    var currentTitle: String? { current?.title }
    var hasUndo: Bool { current != nil }

    @discardableResult
    func record(_ transaction: Transaction) -> String {
        stateLock.lock()
        defer { stateLock.unlock() }
        self.transaction = transaction
        transactionID = UUID().uuidString
        return transactionID
    }

    func clear() {
        stateLock.lock()
        transaction = nil
        transactionID = UUID().uuidString
        stateLock.unlock()
    }

    /// 执行撤销。成功返回给 HUD 的完成文案；失败返回清晰原因。
    func undo(expectedID: String? = nil) -> Result<String, Problem> {
        undoLock.lock()
        defer { undoLock.unlock() }

        stateLock.lock()
        guard let tx = transaction else {
            stateLock.unlock()
            return .failure(Problem(reason: L10n.text("没有可撤销的操作")))
        }
        guard expectedID == nil || expectedID == transactionID else {
            stateLock.unlock()
            return .failure(Problem(reason: L10n.text("可撤销的操作已更新，请重新查看")))
        }
        let gen = transactionID
        stateLock.unlock()

        switch tx {
        case .transfer(let verb, let folder, let items):
            return undoTransfer(verb: verb, folder: folder, items: items, generation: gen)
        case .products(let kind, let title, let items):
            return undoProducts(kind: kind, title: title, items: items, generation: gen)
        case .batchRename(let items):
            return undoBatchRename(items: items, generation: gen)
        case .trash(let items):
            return undoTrash(items: items, generation: gen)
        }
    }

    // MARK: - 标题

    private static func title(for transaction: Transaction) -> String {
        switch transaction {
        case .transfer(let verb, let folder, let items):
            let place = L10n.text("「%@」", folder.lastPathComponent)
            if items.count == 1 {
                return L10n.text("%@「%@」到%@", verb, items[0].source.lastPathComponent, place)
            }
            return L10n.text("%@ %@ 项到%@", verb, items.count, place)
        case .products(_, let title, _):
            return title
        case .batchRename(let items):
            return L10n.text("批量改名 %@ 项", items.count)
        case .trash(let items):
            if items.count == 1 { return L10n.text("移到废纸篓「%@」", items[0].source.lastPathComponent) }
            return L10n.text("移到废纸篓 %@ 项", items.count)
        }
    }

    private func updateTransaction(_ newValue: Transaction?, ifGenerationMatches generation: String) {
        stateLock.lock()
        if self.transactionID == generation {
            transaction = newValue
            self.transactionID = UUID().uuidString
        }
        stateLock.unlock()
    }

    // MARK: - 移动 / 粘贴

    private func undoTransfer(verb: String, folder: URL, items: [TransferItem],
                              generation: String) -> Result<String, Problem> {
        var remaining: [TransferItem] = []
        var succeeded = 0
        var failures: [String] = []

        for item in items {
            let name = item.source.lastPathComponent
            guard let current = FileIdentity.capture(item.destination) else {
                failures.append(L10n.text("「%@」已经不在了", name))
                continue
            }
            guard current.sameFile(as: item.identity) else {
                failures.append(L10n.text("「%@」已经被别的文件替换了，没有动它", name))
                continue
            }
            if let existing = FileIdentity.capture(item.source) {
                if existing.sameFile(as: item.identity) {
                    succeeded += 1
                    continue
                }
                failures.append(L10n.text("原位置已经有同名文件「%@」了，没有覆盖", name))
                remaining.append(item)
                continue
            }
            do {
                try FileOps.moveExact(from: item.destination, to: item.source, expected: item.identity)
                succeeded += 1
            } catch {
                let problem = Problem(error)
                failures.append(L10n.text("「%@」没能移回：%@", name, problem.reason))
                remaining.append(item)
            }
        }

        if remaining.isEmpty {
            updateTransaction(nil, ifGenerationMatches: generation)
            if failures.isEmpty {
                let message = succeeded == 1 ? L10n.text("已移回「%@」", items[0].source.lastPathComponent) : L10n.text("已移回 %@ 项", succeeded)
                return .success(message)
            }
            let prefix = succeeded > 0 ? L10n.text("已移回 %@ 项；", succeeded) : ""
            return .failure(Problem(reason: prefix + failures.joined(separator: L10n.text("；"))))
        }
        updateTransaction(.transfer(verb: verb, folder: folder, items: remaining),
                          ifGenerationMatches: generation)
        let prefix = succeeded > 0 ? L10n.text("已移回 %@ 项；", succeeded) : ""
        return .failure(Problem(reason: prefix + failures.joined(separator: L10n.text("；"))))
    }

    // MARK: - 复制 / 生成产物

    private func undoProducts(kind: ProductKind, title: String, items: [ProductItem],
                              generation: String) -> Result<String, Problem> {
        var remaining: [ProductItem] = []
        var removed = 0
        var alreadyGone = 0
        var refused: [String] = []
        var retryableFailures: [String] = []

        for item in items {
            let name = item.url.lastPathComponent
            guard let current = FileIdentity.capture(item.url) else {
                alreadyGone += 1
                continue
            }
            guard current.sameFile(as: item.identity) else {
                refused.append(L10n.text("「%@」已经被别的文件替换了，没有删除", name))
                continue
            }
            guard current.unchangedContent(comparedTo: item.identity) else {
                refused.append(L10n.text("「%@」已经被修改过，没有删除", name))
                continue
            }
            // 已经有改动的目录不移动，避免打断它的使用者。移入隔离区后再核对一次。
            if current.isDirectory {
                do {
                    try item.snapshot.validate(item.url)
                } catch {
                    refused.append(L10n.text("无法确认「%@」的内容未变，已保留整个文件夹", name))
                    continue
                }
            }
            do {
                try FileOps.withVerifiedItem(item.url, expected: item.identity) { isolated in
                    try item.snapshot.validate(isolated)
                    _ = try trashHandler(isolated)
                }
                removed += 1
            } catch {
                let problem = Problem(error)
                retryableFailures.append(L10n.text("「%@」没能移到废纸篓：%@", name, problem.reason))
                remaining.append(item)
            }
        }

        if remaining.isEmpty {
            updateTransaction(nil, ifGenerationMatches: generation)
            if refused.isEmpty {
                return .success(productSuccessMessage(kind: kind, removed: removed,
                                                      alreadyGone: alreadyGone, items: items))
            }
            let prefix = removed > 0 ? L10n.text("已回收 %@ 项；", removed) : ""
            return .failure(Problem(reason: prefix + refused.joined(separator: L10n.text("；"))))
        }
        updateTransaction(.products(kind: kind, title: title, items: remaining),
                          ifGenerationMatches: generation)
        let all = refused + retryableFailures
        let prefix = removed > 0 ? L10n.text("已回收 %@ 项；", removed) : ""
        return .failure(Problem(reason: prefix + all.joined(separator: L10n.text("；"))))
    }

    private func productSuccessMessage(kind: ProductKind, removed: Int, alreadyGone: Int,
                                       items: [ProductItem]) -> String {
        if removed == 0, alreadyGone > 0 {
            switch kind {
            case .newFile: return L10n.text("新建的文件已经不在了")
            case .copy: return L10n.text("复制的文件已经不在了")
            default: return L10n.text("产物已经不在了")
            }
        }
        let name = items.first?.url.lastPathComponent ?? ""
        switch kind {
        case .copy:
            return removed == 1 ? L10n.text("已撤销复制的「%@」", name) : L10n.text("已撤销复制的 %@ 项", removed)
        case .compress:
            return removed == 1 ? L10n.text("已撤销压缩，回收了「%@」", name) : L10n.text("已撤销压缩，回收了 %@ 项", removed)
        case .extract:
            return removed == 1 ? L10n.text("已撤销解压，回收了「%@」", name) : L10n.text("已撤销解压，回收了 %@ 项", removed)
        case .convertImages:
            return L10n.text("已撤销图片处理，回收了 %@ 项", removed)
        case .mergePDFs:
            return removed == 1 ? L10n.text("已撤销 PDF 合并，回收了「%@」", name) : L10n.text("已撤销 PDF 合并，回收了 %@ 项", removed)
        case .newFile:
            return removed == 1 ? L10n.text("已撤销新建的「%@」", name) : L10n.text("已撤销新建的 %@ 项", removed)
        }
    }

    // MARK: - 批量改名

    private func undoBatchRename(items: [RenameItem], generation: String) -> Result<String, Problem> {
        var remaining: [RenameItem] = []
        var requests: [FileOps.RenameRequest] = []
        var requestItems: [String: RenameItem] = [:]
        var failures: [String] = []

        for item in items {
            let name = item.newURL.lastPathComponent
            guard let current = FileIdentity.capture(item.newURL) else {
                failures.append(L10n.text("「%@」已经不在了", name))
                continue
            }
            guard current.sameFile(as: item.identity) else {
                failures.append(L10n.text("「%@」已经被别的文件替换了，没有动它", name))
                continue
            }
            let request = FileOps.RenameRequest(source: item.newURL, destination: item.oldURL,
                                                expectedIdentity: item.identity)
            requests.append(request)
            requestItems[item.newURL.standardizedFileURL.path] = item
        }

        let result = FileOps.executeRenamePairs(requests)
        let succeeded = result.succeeded.count
        for failure in result.failed {
            let key = failure.source.standardizedFileURL.path
            guard let item = requestItems[key] else { continue }
            failures.append(L10n.text("「%@」没能恢复原名：%@", item.newURL.lastPathComponent, failure.problem.reason))
            if !failure.problem.isGone { remaining.append(item) }
        }
        let handled = Set(result.succeeded.map { $0.source.standardizedFileURL.path })
            .union(result.failed.map { $0.source.standardizedFileURL.path })
        for request in requests where !handled.contains(request.source.standardizedFileURL.path) {
            if let item = requestItems[request.source.standardizedFileURL.path] {
                remaining.append(item)
            }
        }

        if remaining.isEmpty {
            updateTransaction(nil, ifGenerationMatches: generation)
            if failures.isEmpty {
                let message = succeeded == 1
                    ? L10n.text("已恢复「%@」原名", items[0].oldURL.lastPathComponent)
                    : L10n.text("已恢复 %@ 项原名", succeeded)
                return .success(message)
            }
            let prefix = succeeded > 0 ? L10n.text("已恢复 %@ 项原名；", succeeded) : ""
            return .failure(Problem(reason: prefix + failures.joined(separator: L10n.text("；"))))
        }
        updateTransaction(.batchRename(items: remaining), ifGenerationMatches: generation)
        let prefix = succeeded > 0 ? L10n.text("已恢复 %@ 项原名；", succeeded) : ""
        return .failure(Problem(reason: prefix + failures.joined(separator: L10n.text("；"))))
    }

    // MARK: - 移到废纸篓

    private func undoTrash(items: [TrashItem], generation: String) -> Result<String, Problem> {
        var remaining: [TrashItem] = []
        var succeeded = 0
        var failures: [String] = []

        for item in items {
            let name = item.source.lastPathComponent
            guard let current = FileIdentity.capture(item.trashedURL) else {
                failures.append(L10n.text("「%@」已经不在废纸篓里了", name))
                continue
            }
            guard current.sameFile(as: item.identity) else {
                failures.append(L10n.text("废纸篓里的「%@」已经被别的文件替换了，没有动它", name))
                continue
            }
            if let existing = FileIdentity.capture(item.source) {
                if existing.sameFile(as: item.identity) {
                    succeeded += 1
                    continue
                }
                failures.append(L10n.text("原位置已经有同名文件「%@」了，没有覆盖", name))
                remaining.append(item)
                continue
            }
            do {
                try FileOps.restoreFromTrash(trashedURL: item.trashedURL, to: item.source)
                succeeded += 1
            } catch {
                let problem = Problem(error)
                if problem.isGone {
                    failures.append(L10n.text("「%@」已经不在废纸篓里了", name))
                } else {
                    let hint = problem.isPrivacyBlock || problem == .noPermission
                        ? L10n.text("。可以在「系统设置 → 隐私与安全性 → 完整磁盘访问权限」里允许超右，或打开废纸篓手动拖回")
                        : ""
                    failures.append(L10n.text("「%@」没能移回原处：%@%@", name, problem.reason, hint))
                    remaining.append(item)
                }
            }
        }

        if remaining.isEmpty {
            updateTransaction(nil, ifGenerationMatches: generation)
            if failures.isEmpty {
                let message = succeeded == 1 ? L10n.text("已移回「%@」", items[0].source.lastPathComponent) : L10n.text("已移回 %@ 项", succeeded)
                return .success(message)
            }
            let prefix = succeeded > 0 ? L10n.text("已移回 %@ 项；", succeeded) : ""
            return .failure(Problem(reason: prefix + failures.joined(separator: L10n.text("；"))))
        }
        updateTransaction(.trash(items: remaining), ifGenerationMatches: generation)
        let prefix = succeeded > 0 ? L10n.text("已移回 %@ 项；", succeeded) : ""
        return .failure(Problem(reason: prefix + failures.joined(separator: L10n.text("；"))))
    }
}
