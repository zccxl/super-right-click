import Darwin
import Foundation

/// 文件操作本身：只动文件，不弹提示。都可能很慢，要在后台线程调用。
///
/// 两条原则：绝不覆盖已有的文件；没做完就当没做，不留半截东西。
enum FileOps {
    enum Mode { case move, copy }

    enum Outcome {
        /// 现在在哪
        case done(URL)
        /// 要移动的东西本来就在那里
        case alreadyThere
        case failed(Problem)
    }

    // MARK: - 移动 / 复制

    static func transfer(_ source: URL, into folder: URL, mode: Mode,
                         expected: FileIdentity? = nil,
                         onCommit: ((URL, FileIdentity, FileSnapshot?) -> Void)? = nil) -> Outcome {
        if let expected, FileIdentity.capture(source)?.sameFile(as: expected) != true {
            return .failed(Problem(reason: L10n.text("「%@」已被替换，请重新剪切", source.lastPathComponent), isGone: true))
        }
        let item = Item(source, followLinks: false)
        guard item != .missing else { return .failed(.gone) }
        guard Item(folder).isFolder != false else {
            return .failed(Problem(reason: L10n.text("找不到「%@」这个文件夹", folder.lastPathComponent)))
        }
        if item.isFolder == true, isInside(folder, source) {
            return .failed(Problem(reason: L10n.text("不能放进它自己里面")))
        }
        if mode == .move, Item(source.deletingLastPathComponent()).isSame(as: Item(folder)) {
            return .alreadyThere
        }
        do {
            return .done(try place(source, item, into: folder, mode: mode, expected: expected, onCommit: onCommit))
        } catch {
            return .failed(explain(Problem(error), source: source, folder: folder, mode: mode))
        }
    }

    private static func place(_ source: URL, _ item: Item, into folder: URL, mode: Mode,
                              expected: FileIdentity?, onCommit: ((URL, FileIdentity, FileSnapshot?) -> Void)?) throws -> URL {
        let name = splitName(source)
        if mode == .move, item.volume == Item(folder).volume {
            func move(_ current: URL) throws -> URL {
                let identity = FileIdentity.capture(current)
                let destination = try firstFreeName(name.base, name.ext, in: folder) {
                    try moveExclusive(from: current, to: $0)
                }
                if let identity { onCommit?(destination, identity, nil) }
                return destination
            }
            guard let expected else { return try move(source) }
            return try withVerifiedItem(source, expected: expected, operation: move)
        }
        let original = mode == .move ? try FileSnapshot(source, expected: nil) : nil
        if let expected, original?.identity.sameFile(as: expected) != true { throw Problem.gone }
        let result = try staged(in: folder) { temporary in
            try FileManager.default.copyItem(at: source, to: temporary)
            guard let identity = FileIdentity.capture(temporary) else { throw Problem.gone }
            let snapshot = mode == .copy ? try? FileSnapshot(temporary, expected: identity) : nil
            let destination = try firstFreeName(name.base, name.ext, in: folder) {
                try moveExclusive(from: temporary, to: $0)
            }
            if let original { try removeCopiedSource(source, original: original) }
            onCommit?(destination, identity, snapshot)
            return destination
        }
        return result
    }

    private static func removeCopiedSource(_ source: URL, original: FileSnapshot) throws {
        do {
            try withVerifiedItem(source, expected: original.identity) { isolated in
                try original.validate(isolated)
                try removeIsolated(isolated)
            }
        } catch {
            throw Problem(reason: L10n.text("已经复制过去，原件未能移除（%@）", Problem(error).reason))
        }
    }

    /// 权限问题要说清楚是哪一头不让动
    private static func explain(_ problem: Problem, source: URL, folder: URL, mode: Mode) -> Problem {
        if problem == .noPermission {
            if isReadOnly(folder) { return .cannotWrite(folder) }
            let parent = source.deletingLastPathComponent()
            if mode == .move, isReadOnly(parent) {
                return Problem(reason: L10n.text("「%@」里的文件不允许移走", parent.lastPathComponent))
            }
        }
        if problem.isPrivacyBlock, mode == .move, let locked = locked(source) { return locked }
        return problem
    }

    /// 在 folder 里写东西失败的原因
    static func explain(_ error: Error, writingIn folder: URL) -> Problem {
        let problem = Problem(error)
        if problem == .noPermission { return .cannotWrite(folder) }
        if problem.isGone, Item(folder) == .missing { return Problem(reason: L10n.text("这个文件夹已经不在了")) }
        return problem
    }

    static func isReadOnly(_ folder: URL) -> Bool {
        access(folder.path, W_OK) != 0 && errno == EACCES
    }

    static func locked(_ url: URL) -> Problem? {
        guard (try? url.resourceValues(forKeys: [.isUserImmutableKey]))?.isUserImmutable == true else { return nil }
        return Problem(reason: L10n.text("文件被锁定了，先在「显示简介」里取消「已锁定」"))
    }

    // MARK: - 新建 / 删除 / 隐藏

    static func createFile(_ base: String, _ ext: String, contents: Data, in folder: URL) throws -> Output {
        do {
            return try staged(in: folder) { temporary in
                try contents.write(to: temporary, options: .withoutOverwriting)
                return try publish(temporary, base: base, ext: ext, in: folder)
            }
        } catch {
            throw explain(error, writingIn: folder)
        }
    }

    /// 按用户输入的完整文件名创建（如 `clean.py`）。先写隐藏临时文件，再用
    /// `renamex_np(RENAME_EXCL)` 原子落位；重名自动变成 `clean 2.py`，绝不覆盖。
    static func createFileNamed(_ name: String, contents: Data, in folder: URL) throws -> Output {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != ".", trimmed != ".." else {
            throw Problem(reason: L10n.text("文件名不能为空"))
        }
        if trimmed.rangeOfCharacter(from: CharacterSet(charactersIn: "/:\u{0}")) != nil {
            throw Problem(reason: L10n.text("文件名不能包含 / 或 :"))
        }
        let split = splitFileName(trimmed)
        return try createFile(split.base, split.ext, contents: contents, in: folder)
    }

    /// 移到废纸篓，并精确记下系统返回的落点（撤销时靠它移回原处）。
    /// 不要用 NSWorkspace.recycle：它不返回落点，无法可靠撤销。
    static func trash(_ url: URL) throws -> (trashed: URL?, identity: FileIdentity) {
        guard let identity = FileIdentity.capture(url) else { throw Problem.gone }
        if let locked = locked(url) { throw locked }
        var resulting: NSURL?
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: &resulting)
        } catch {
            throw Problem(error)
        }
        return (resulting as URL?, identity)
    }

    /// 把废纸篓里的文件移回原处。先尝试 `moveItem`，
    /// 遇到权限/跨卷问题再交给访达兜底。
    static func restoreFromTrash(trashedURL: URL, to source: URL) throws {
        guard Item(trashedURL, followLinks: false) != .missing else { throw Problem.gone }
        guard Item(source, followLinks: false) == .missing else {
            throw Problem(reason: L10n.text("原位置已经有同名文件「%@」了，没有覆盖", source.lastPathComponent))
        }
        guard Item(source.deletingLastPathComponent()).isFolder != false else {
            throw Problem(reason: L10n.text("原来的文件夹已经不在了"))
        }
        do {
            try FileManager.default.moveItem(at: trashedURL, to: source)
        } catch {
            let problem = Problem(error)
            let code = Problem.code(of: error)
            if problem.isPrivacyBlock || problem == .noPermission || code == EXDEV {
                if let fallback = FinderBridge.restoreFromTrash(trashedURL, to: source) {
                    throw fallback
                }
                return
            }
            throw problem
        }
    }

    /// 先独占移入同卷私有目录，再核验实际移入的对象。恢复失败时保留现场。
    static func withVerifiedItem<T>(_ url: URL, expected: FileIdentity,
                                    operation: (URL) throws -> T) throws -> T {
        guard FileIdentity.capture(url)?.sameFile(as: expected) == true else {
            throw Problem(reason: L10n.text("「%@」已变化，请重新选择", url.lastPathComponent), isGone: true)
        }
        let staging = url.deletingLastPathComponent()
            .appendingPathComponent(".超右核验-\(UUID().uuidString)", isDirectory: true)
        guard mkdir(staging.path, 0o700) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        // 只移除空目录。任何异常都不得递归清理待核验的文件。
        defer { _ = rmdir(staging.path) }
        let isolated = staging.appendingPathComponent(url.lastPathComponent, isDirectory: expected.isDirectory)
        try moveExclusive(from: url, to: isolated)
        do {
            guard FileIdentity.capture(isolated)?.sameFile(as: expected) == true else {
                throw Problem(reason: L10n.text("「%@」已被替换，请重新选择", url.lastPathComponent), isGone: true)
            }
            return try operation(isolated)
        } catch {
            let recovery = restoreOrRecover(from: isolated, to: url)
            if let problem = recovery.problem {
                throw Problem(reason: L10n.text("%@，请检查「%@」%@", Problem(error).reason, (recovery.url ?? isolated).path, problem.reason))
            }
            throw error
        }
    }

    static func removeForever(_ url: URL, expected: FileIdentity) throws {
        try withVerifiedItem(url, expected: expected) { isolated in
            try removeIsolated(isolated)
        }
    }

    private static func removeIsolated(_ url: URL) throws {
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            throw locked(url) ?? Problem(error)
        }
    }

    /// 切换单个文件的隐藏状态，返回切换后是否隐藏
    static func toggleHidden(_ url: URL) throws -> Bool {
        guard !url.lastPathComponent.hasPrefix(".") else {
            throw Problem(reason: L10n.text("名字以点开头的文件，系统总是隐藏的"))
        }
        do {
            var target = url
            var values = URLResourceValues()
            let hidden = try url.resourceValues(forKeys: [.isHiddenKey]).isHidden == true
            values.isHidden = !hidden
            try target.setResourceValues(values)
            return !hidden
        } catch {
            throw Problem(error)
        }
    }

    // MARK: - 统计

    struct Summary {
        var files = 0
        var folders = 0
        var bytes: Int64 = 0
    }

    static func summarize(_ urls: [URL]) -> Summary {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .fileAllocatedSizeKey]
        var summary = Summary()
        for url in urls {
            let children = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys))
            var next: URL? = url
            while let item = next {
                let values = try? item.resourceValues(forKeys: keys)
                summary.bytes += Int64(values?.fileAllocatedSize ?? 0)
                if values?.isDirectory == true {
                    summary.folders += 1
                } else {
                    summary.files += 1
                }
                next = children?.nextObject() as? URL
            }
        }
        return summary
    }

    // MARK: - 起名字

    /// 文件夹没有扩展名：「release-1.2.3」里的点只是名字的一部分
    static func splitName(_ url: URL) -> (base: String, ext: String) {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        let isFolder = values?.isDirectory == true && values?.isPackage != true
        let name = url.lastPathComponent
        let ext = isFolder ? "" : url.pathExtension
        // 不用 deletingPathExtension：遇到「第1.2节 说明」，它会把后半截当扩展名删掉，
        // pathExtension 却说没有扩展名，名字就少了一段
        return ext.isEmpty ? (name, "") : (String(name.dropLast(ext.count + 1)), ext)
    }

    /// 只按最后一个扩展名拆分一个完整文件名（不访问磁盘）
    static func splitFileName(_ name: String) -> (base: String, ext: String) {
        let ext = URL(fileURLWithPath: "/" + name).pathExtension
        if ext.isEmpty { return (name, "") }
        return (String(name.dropLast(ext.count + 1)), ext)
    }

    /// 只预览下一个可用名字，不真正写入（供图片体积估算使用）
    static func nextFreeName(_ base: String, _ ext: String, in folder: URL,
                             caseSensitive: Bool? = nil, reserved: Set<String> = []) -> String {
        let sensitive = caseSensitive ?? BatchRenamePlan.isCaseSensitiveVolume(folder)
        for index in 1...9999 {
            let name = (index == 1 ? base : "\(base) \(index)") + (ext.isEmpty ? "" : ".\(ext)")
            if !reserved.isEmpty, reserved.contains(BatchRenamePlan.normalizedKey(name, caseSensitive: sensitive)) { continue }
            switch Item(folder.appendingPathComponent(name, isDirectory: false), followLinks: false) {
            case .found: continue
            case .missing, .unknown: return name
            }
        }
        return (base.isEmpty ? L10n.text("未命名") : base) + (ext.isEmpty ? "" : ".\(ext)")
    }

    /// 依次试「名字」「名字 2」「名字 3」…，用第一个没被占的。
    /// 判断有没有重名以真正写入时为准，两个操作同时进行也不会互相覆盖
    static func firstFreeName(_ base: String, _ ext: String, in folder: URL,
                              _ write: (URL) throws -> Void) throws -> URL {
        for index in 1...9999 {
            let name = (index == 1 ? base : "\(base) \(index)") + (ext.isEmpty ? "" : ".\(ext)")
            let target = folder.appendingPathComponent(name)
            var info = stat()
            if lstat(target.path, &info) == 0 { continue }
            guard errno == ENOENT else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            do {
                try write(target)
                return target
            } catch where Problem.isNameTaken(error) {
                continue
            }
        }
        throw Problem(reason: L10n.text("同名的文件太多了"))
    }

    // MARK: - 原子改名

    /// 在对用户可见之前记录产物内容。无法核实的产物可以正常使用，但不提供撤销。
    struct Output {
        let url: URL
        let snapshot: FileSnapshot?

        var undoItem: UndoCenter.ProductItem? {
            guard let snapshot else { return nil }
            return UndoCenter.ProductItem(url: url, snapshot: snapshot)
        }
    }

    static func publish(_ temporary: URL, base: String, ext: String, in folder: URL) throws -> Output {
        let snapshot = try? FileSnapshot(temporary, expected: nil)
        let url = try firstFreeName(base, ext, in: folder) {
            try moveExclusive(from: temporary, to: $0)
        }
        return Output(url: url, snapshot: snapshot)
    }

    /// 原子改名且绝不覆盖目标：目标已存在时返回 EEXIST。
    static func moveExclusive(from source: URL, to destination: URL) throws {
        let result = source.path.withCString { src in
            destination.path.withCString { dst in
                renamex_np(src, dst, UInt32(RENAME_EXCL))
            }
        }
        if result != 0 {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    /// 仅大小写/Unicode 规范化不同的改名：目标在磁盘上就是同一个文件，用 rename 即可。
    static func renameSameFile(from source: URL, to destination: URL) throws {
        if rename(source.path, destination.path) != 0 {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    /// 精确移动到指定名字（不自动编号）。同卷原子 rename；跨卷先复制到隐藏临时名再落位。
    static func moveExact(from source: URL, to destination: URL, expected: FileIdentity) throws {
        guard Item(source, followLinks: false) != .missing else { throw Problem.gone }
        guard Item(destination, followLinks: false) == .missing else {
            throw Problem(reason: L10n.text("那里已经有同名的文件「%@」了，没有覆盖", destination.lastPathComponent))
        }
        let sourceItem = Item(source, followLinks: false)
        let destinationFolder = destination.deletingLastPathComponent()
        if sourceItem.volume == Item(destinationFolder).volume {
            try withVerifiedItem(source, expected: expected) { isolated in
                try moveExclusive(from: isolated, to: destination)
            }
            return
        }
        let original = try FileSnapshot(source, expected: nil)
        guard original.identity.sameFile(as: expected) else { throw Problem.gone }
        try staged(in: destinationFolder) { temporary in
            try FileManager.default.copyItem(at: source, to: temporary)
            try moveExclusive(from: temporary, to: destination)
        }
        try removeCopiedSource(source, original: original)
    }

    struct RenameRequest {
        let source: URL
        let destination: URL
        let expectedIdentity: FileIdentity?

        init(source: URL, destination: URL, expectedIdentity: FileIdentity? = nil) {
            self.source = source
            self.destination = destination
            self.expectedIdentity = expectedIdentity
        }
    }

    struct RenameSuccess {
        let source: URL
        let destination: URL
        let identity: FileIdentity
    }

    struct RenameFailure {
        let source: URL
        let destination: URL
        let problem: Problem
    }

    struct RenameExecutionResult {
        var succeeded: [RenameSuccess] = []
        var failed: [RenameFailure] = []
        var total: Int = 0
        var completed: Int = 0

        var privacyBlockedPath: String? {
            failed.first(where: { $0.problem.isPrivacyBlock })?.source.path
        }

        var permissionDeniedFolder: String? {
            failed.first(where: {
                $0.problem.isWriteDenied
            })?.source.deletingLastPathComponent().path
        }
    }

    /// 执行任意改名映射（批量改名与撤销共用）。
    /// 每个链/环分量独立原子执行：环先全部移到隐藏中间名，链按目标先空出的顺序；
    /// 分量内任一步失败就只回滚该分量，绝不把文件留在隐藏临时名。
    static func executeRenamePairs(_ requests: [RenameRequest],
                                   progress: ((Int, Int) -> Void)? = nil) -> RenameExecutionResult {
        var result = RenameExecutionResult(total: requests.count)
        guard !requests.isEmpty else {
            progress?(0, 0)
            return result
        }
        let pairs = requests.map { BatchRenamePair(source: $0.source, destination: $0.destination) }
        let components = BatchRenameTopology.components(for: pairs)
        var requestBySource: [String: RenameRequest] = [:]
        for request in requests {
            let key = request.source.standardizedFileURL.path
            if requestBySource[key] == nil { requestBySource[key] = request }
        }

        var completed = 0
        for component in components {
            let componentRequests = component.pairs.compactMap {
                requestBySource[$0.source.standardizedFileURL.path]
            }
            guard !componentRequests.isEmpty else { continue }
            let outcome = executeRenameComponent(componentRequests, needsStaging: component.needsStaging)
            result.succeeded.append(contentsOf: outcome.succeeded)
            result.failed.append(contentsOf: outcome.failed)
            completed += componentRequests.count
            result.completed = completed
            progress?(completed, result.total)
        }
        return result
    }

    /// 执行预览阶段算好的批量改名方案
    static func executeBatchRename(_ plan: BatchRenamePlan,
                                   selection: [FileSelection]? = nil,
                                   progress: ((Int, Int) -> Void)? = nil) -> RenameExecutionResult {
        let changes = plan.changedItems
        guard plan.canExecute else {
            var result = RenameExecutionResult(total: plan.changedCount)
            for item in changes {
                let reason = item.conflict?.message ?? L10n.text("没有需要改名的文件")
                result.failed.append(RenameFailure(source: item.sourceURL, destination: item.destinationURL,
                                                   problem: Problem(reason: reason)))
            }
            result.completed = result.total
            progress?(result.completed, result.total)
            return result
        }
        let expected = Dictionary((selection ?? []).map { ($0.path, $0.identity) },
                                  uniquingKeysWith: { first, _ in first })
        if selection != nil, changes.contains(where: { expected[$0.sourceURL.path] == nil }) {
            var result = RenameExecutionResult(total: plan.changedCount)
            result.failed = changes.map {
                RenameFailure(source: $0.sourceURL, destination: $0.destinationURL,
                              problem: Problem(reason: L10n.text("选区已变化，请重新选择")))
            }
            result.completed = result.total
            progress?(result.completed, result.total)
            return result
        }
        let requests = changes.map {
            RenameRequest(source: $0.sourceURL, destination: $0.destinationURL,
                          expectedIdentity: expected[$0.sourceURL.path])
        }
        return executeRenamePairs(requests, progress: progress)
    }

    private struct RenameComponentOutcome {
        var succeeded: [RenameSuccess] = []
        var failed: [RenameFailure] = []
    }

    private static func executeRenameComponent(_ requests: [RenameRequest],
                                               needsStaging: Bool) -> RenameComponentOutcome {
        var outcome = RenameComponentOutcome()
        var identities: [String: FileIdentity] = [:]

        // 执行前复查：原文件存在、未锁定、身份与记录一致。
        for request in requests {
            let key = request.source.standardizedFileURL.path
            guard let current = FileIdentity.capture(request.source) else {
                return failedComponent(requests, failing: request, problem: .gone)
            }
            if let locked = locked(request.source) {
                return failedComponent(requests, failing: request, problem: locked)
            }
            if let expected = request.expectedIdentity, !current.sameFile(as: expected) {
                return failedComponent(
                    requests, failing: request,
                    problem: Problem(reason: L10n.text("「%@」已经被别的文件替换了，没有动它", request.source.lastPathComponent),
                                     isGone: true))
            }
            identities[key] = current
        }

        // 第一阶段：环内成员先原子移到同目录唯一隐藏中间名。
        var staged: [String: URL] = [:]
        if needsStaging {
            for request in requests {
                let key = request.source.standardizedFileURL.path
                let temporary = request.source.deletingLastPathComponent()
                    .appendingPathComponent(".超右改名临时-\(UUID().uuidString)")
                do {
                    try moveExclusive(from: request.source, to: temporary)
                    staged[key] = temporary
                } catch {
                    let problem = Problem(error)
                    var rollbackProblems: [String: Problem] = [:]
                    for (stagedKey, temp) in staged {
                        guard let original = requests.first(where: {
                            $0.source.standardizedFileURL.path == stagedKey
                        })?.source else { continue }
                        let restored = restoreOrRecover(from: temp, to: original)
                        if let rollback = restored.problem { rollbackProblems[stagedKey] = rollback }
                    }
                    for req in requests {
                        let reqKey = req.source.standardizedFileURL.path
                        if reqKey == key {
                            outcome.failed.append(RenameFailure(source: req.source, destination: req.destination,
                                                                problem: problem))
                        } else if let rollback = rollbackProblems[reqKey] {
                            outcome.failed.append(RenameFailure(source: req.source, destination: req.destination,
                                                                problem: rollback))
                        } else {
                            outcome.failed.append(RenameFailure(
                                source: req.source, destination: req.destination,
                                problem: Problem(reason: L10n.text("同组改名已回滚：%@", problem.reason))))
                        }
                    }
                    return outcome
                }
            }
        }

        // 第二阶段：按拓扑顺序落位。
        var committed: [(request: RenameRequest, target: URL, identity: FileIdentity)] = []
        var failure: (request: RenameRequest, problem: Problem)?
        for request in requests {
            let key = request.source.standardizedFileURL.path
            guard let identity = identities[key] else {
                failure = (request, Problem.gone)
                break
            }
            let current = staged[key] ?? request.source
            let target = request.destination
            do {
                guard FileIdentity.capture(current)?.sameFile(as: identity) == true else {
                    throw Problem(reason: L10n.text("「%@」在改名过程中被替换了", request.source.lastPathComponent), isGone: true)
                }
                if Item(target, followLinks: false) != .missing {
                    if let targetIdentity = FileIdentity.capture(target), targetIdentity.sameFile(as: identity) {
                        try renameSameFile(from: current, to: target)
                    } else {
                        throw Problem(reason: L10n.text("那里已经有同名的文件「%@」了，没有覆盖", target.lastPathComponent))
                    }
                } else {
                    try moveExclusive(from: current, to: target)
                }
                committed.append((request, target, identity))
            } catch {
                failure = (request, Problem(error))
                break
            }
        }

        guard let failure else {
            outcome.succeeded = committed.map {
                RenameSuccess(source: $0.request.source, destination: $0.target, identity: $0.identity)
            }
            return outcome
        }

        // 失败：只回滚当前分量，保证不留下隐藏临时名。
        var rollbackProblems: [String: Problem] = [:]
        if needsStaging {
            for item in committed.reversed() {
                let key = item.request.source.standardizedFileURL.path
                guard let temp = staged[key] else { continue }
                do {
                    try moveExclusive(from: item.target, to: temp)
                } catch {
                    rollbackProblems[key] = Problem(error)
                }
            }
            for request in requests {
                let key = request.source.standardizedFileURL.path
                guard let temp = staged[key], Item(temp, followLinks: false) != .missing else { continue }
                let restored = restoreOrRecover(from: temp, to: request.source)
                if let rollback = restored.problem { rollbackProblems[key] = rollback }
            }
        } else {
            for item in committed.reversed() {
                let key = item.request.source.standardizedFileURL.path
                let restored = restoreOrRecover(from: item.target, to: item.request.source)
                if let rollback = restored.problem { rollbackProblems[key] = rollback }
            }
        }

        for request in requests {
            let key = request.source.standardizedFileURL.path
            if key == failure.request.source.standardizedFileURL.path {
                var problem = failure.problem
                if let rollback = rollbackProblems[key] {
                    problem = Problem(reason: L10n.text("%@；回滚时：%@", problem.reason, rollback.reason),
                                      isPrivacyBlock: problem.isPrivacyBlock || rollback.isPrivacyBlock,
                                      isGone: problem.isGone)
                }
                outcome.failed.append(RenameFailure(source: request.source, destination: request.destination,
                                                    problem: problem))
            } else if let rollback = rollbackProblems[key] {
                outcome.failed.append(RenameFailure(source: request.source, destination: request.destination,
                                                    problem: rollback))
            } else {
                outcome.failed.append(RenameFailure(
                    source: request.source, destination: request.destination,
                    problem: Problem(reason: L10n.text("同组改名已回滚：%@", failure.problem.reason))))
            }
        }
        return outcome
    }

    private static func failedComponent(_ requests: [RenameRequest], failing: RenameRequest,
                                        problem: Problem) -> RenameComponentOutcome {
        var outcome = RenameComponentOutcome()
        for request in requests {
            if request.source.standardizedFileURL.path == failing.source.standardizedFileURL.path {
                outcome.failed.append(RenameFailure(source: request.source, destination: request.destination,
                                                    problem: problem))
            } else {
                outcome.failed.append(RenameFailure(
                    source: request.source, destination: request.destination,
                    problem: Problem(reason: L10n.text("同组改名未执行：%@", problem.reason))))
            }
        }
        return outcome
    }

    /// 回滚时把文件放回原名；原名被外部文件占用时退到同目录可见的编号名，绝不留在隐藏临时名。
    private static func restoreOrRecover(from current: URL, to desired: URL) -> (url: URL?, problem: Problem?) {
        guard Item(current, followLinks: false) != .missing else { return (nil, Problem.gone) }
        if Item(desired, followLinks: false) == .missing {
            do {
                try moveExclusive(from: current, to: desired)
                return (desired, nil)
            } catch {
                return (nil, Problem(error))
            }
        }
        if let currentIdentity = FileIdentity.capture(current),
           let desiredIdentity = FileIdentity.capture(desired),
           currentIdentity.sameFile(as: desiredIdentity) {
            do {
                try renameSameFile(from: current, to: desired)
                return (desired, nil)
            } catch {
                return (nil, Problem(error))
            }
        }
        let folder = desired.deletingLastPathComponent()
        let split = splitName(desired)
        do {
            let recovery = try firstFreeName(split.base, split.ext, in: folder) { target in
                try moveExclusive(from: current, to: target)
            }
            return (recovery, Problem(reason: L10n.text("原名「%@」被占用，已恢复到「%@」", desired.lastPathComponent, recovery.lastPathComponent)))
        } catch {
            return (nil, Problem(error))
        }
    }

    /// 在目标文件夹里准备一个隐藏的临时位置，用完（无论成败）清理干净
    static func staged<T>(in folder: URL, _ work: (URL) throws -> T) throws -> T {
        let temporary = folder.appendingPathComponent(".超右临时-\(UUID().uuidString)")
        defer { discard(temporary) }
        return try work(temporary)
    }

    private static func discard(_ url: URL) {
        guard Item(url, followLinks: false) != .missing else { return }
        if (try? FileManager.default.removeItem(at: url)) != nil { return }
        // 里面有只读文件夹时要先放开权限才删得掉
        _ = Shell.run("/bin/chmod", ["-R", "u+rwX", url.path])
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            AppLog.write(L10n.text("临时文件没能清理"), error: error)
        }
    }

    // MARK: - 认文件

    /// 按「哪个磁盘上的第几号」认文件，路径写法不同（/tmp 与 /private/tmp、大小写）也不会认错
    enum Item: Equatable {
        case missing
        /// 系统不让看：可能存在，交给后面的操作去判断
        case unknown
        case found(volume: dev_t, number: ino_t, isFolder: Bool)

        init(_ url: URL, followLinks: Bool = true) {
            var info = stat()
            let result = followLinks ? stat(url.path, &info) : lstat(url.path, &info)
            if result == 0 {
                self = .found(volume: info.st_dev, number: info.st_ino, isFolder: info.st_mode & S_IFMT == S_IFDIR)
            } else {
                self = errno == ENOENT || errno == ENOTDIR ? .missing : .unknown
            }
        }

        var volume: dev_t? {
            if case .found(let volume, _, _) = self { return volume }
            return nil
        }

        /// 不确定时为 nil
        var isFolder: Bool? {
            switch self {
            case .missing: return false
            case .unknown: return nil
            case .found(_, _, let isFolder): return isFolder
            }
        }

        func isSame(as other: Item) -> Bool {
            guard case .found = self else { return false }
            return self == other
        }
    }

    /// folder 就是 container，或者在 container 里面
    static func isInside(_ folder: URL, _ container: URL) -> Bool {
        let target = Item(container)
        var path = folder.resolvingSymlinksInPath().path
        while true {
            if Item(URL(fileURLWithPath: path)).isSame(as: target) { return true }
            let parent = (path as NSString).deletingLastPathComponent
            if parent == path || parent.isEmpty { return false }
            path = parent
        }
    }
}

/// 用于回收产物及跨卷移动。目录树按相对路径核对，符号链接只检查链接本身。
struct FileSnapshot {
    let identity: FileIdentity
    private let children: [String: FileIdentity]

    init(_ url: URL, expected: FileIdentity?) throws {
        guard let current = FileIdentity.capture(url) else { throw Problem.gone }
        if let expected, !current.unchangedContent(comparedTo: expected) {
            throw Problem(reason: L10n.text("「%@」已变化", url.lastPathComponent))
        }
        identity = current
        var entries: [String: FileIdentity] = [:]
        try Self.walk(url, root: current) { path, info in
            entries[path] = info
        }
        children = entries
    }

    private static func walk(_ url: URL, root current: FileIdentity,
                             visit: (String, FileIdentity) throws -> Void) throws {
        var pending = current.isDirectory ? [(url, "")] : []
        while let (folder, prefix) = pending.popLast() {
            for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) {
                let child = folder.appendingPathComponent(name, isDirectory: false)
                guard let info = FileIdentity.capture(child), info.volume == current.volume else {
                    throw Problem(reason: L10n.text("无法核实「%@」", name))
                }
                let relative = prefix + name
                try visit(relative, info)
                if info.isDirectory { pending.append((child, relative + "/")) }
            }
        }
    }

    /// 逐项比对，遇到差异立即停止，避免在撤销大目录时再创建一份完整快照。
    func validate(_ url: URL) throws {
        guard FileIdentity.capture(url)?.unchangedContent(comparedTo: identity) == true else {
            throw Problem(reason: L10n.text("「%@」已变化", url.lastPathComponent))
        }
        guard identity.isDirectory else { return }
        let changed = Problem(reason: L10n.text("「%@」内有文件被修改，已保留整个文件夹", url.lastPathComponent))
        var checked = 0
        try Self.walk(url, root: identity) { path, info in
            guard children[path] == info else { throw changed }
            checked += 1
        }
        guard checked == children.count else { throw changed }
    }
}
