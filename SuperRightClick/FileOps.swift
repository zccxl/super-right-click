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
                         expectedFolder: FileIdentity? = nil,
                         plannedDestination: URL? = nil,
                         onCommit: ((URL, FileIdentity, FileSnapshot?) -> Void)? = nil) -> Outcome {
        do {
            let version = try FileIdentity.version(of: source)
            let original = version.identity
            if let expected, !original.sameFile(as: expected) {
                throw Problem(reason: L10n.text("「%@」已被替换，请重新选择", source.lastPathComponent), isGone: true)
            }
            if plannedDestination != nil, let expected, !original.unchangedContent(comparedTo: expected) {
                throw Problem(reason: L10n.text("「%@」已变化，请重新选择", source.lastPathComponent), isGone: true)
            }
            let target = Item(folder)
            guard target.isFolder != false else {
                throw Problem(reason: L10n.text("找不到「%@」这个文件夹", folder.lastPathComponent))
            }
            let targetIdentity = try FileIdentity.read(folder)
            guard targetIdentity.isDirectory, expectedFolder.map({ targetIdentity.sameFile(as: $0) }) ?? true else {
                throw Problem(reason: L10n.text("目标文件夹已变化，请重新选择"))
            }
            if original.isDirectory, isInside(folder, source) {
                throw Problem(reason: L10n.text("不能放进它自己里面"))
            }
            let planned = try plannedDestination.map { plannedDestination in
                // 从已核验目录和单个文件名重建落点，拒绝子路径、跳转或其他目录。
                let name = plannedDestination.lastPathComponent
                let destination = folder.appendingPathComponent(name, isDirectory: original.isDirectory)
                guard folder.isFileURL, plannedDestination.isFileURL, !name.isEmpty, name != ".", name != "..",
                      !name.contains("/"), !name.contains("\u{0}"),
                      destination.path.utf8.elementsEqual(plannedDestination.path.utf8) else {
                    throw Problem(reason: L10n.text("目标文件夹已变化，请重新选择"))
                }
                return destination
            }
            if mode == .move, Item(source.deletingLastPathComponent()).isSame(as: target) {
                return .alreadyThere
            }
            let place: (URL) throws -> URL
            if let destination = planned {
                let occupied = Problem(reason: L10n.text("那里已经有同名的文件「%@」了，没有覆盖", destination.lastPathComponent))
                guard try nameIsAvailable(destination) else { throw occupied }
                place = { current in
                    do {
                        try moveExclusive(from: current, to: destination, parentIdentity: targetIdentity)
                    } catch where Problem.isNameTaken(error) {
                        throw occupied
                    }
                    return destination
                }
            } else {
                let name = splitName(source)
                place = { current in
                    try firstFreeName(name.base, name.ext, in: folder) {
                        try moveExclusive(from: current, to: $0, parentIdentity: targetIdentity)
                    }
                }
            }
            if mode == .move {
                let moved: (url: URL, identity: FileIdentity)
                if original.volume == targetIdentity.volume {
                    let destination = try withVerifiedItem(source, expected: original) { isolated in
                        if plannedDestination != nil, try !FileIdentity.read(isolated).unchangedContent(comparedTo: original) {
                            throw Problem(reason: L10n.text("「%@」已变化，请重新选择", source.lastPathComponent), isGone: true)
                        }
                        return try place(isolated)
                    }
                    moved = (destination, original)
                } else {
                    moved = try moveAcrossVolumes(source, original: original, into: folder, publish: place)
                }
                onCommit?(moved.url, moved.identity, nil)
                return .done(moved.url)
            }

            let result = try staged(in: folder) { temporary in
                try copyVerified(from: source, to: temporary, original: version)
                let identity = try FileIdentity.read(temporary)
                let snapshot = try? FileSnapshot(temporary, expected: identity)
                let destination = try place(temporary)
                onCommit?(destination, identity, snapshot?.relocated(to: destination))
                return destination
            }
            return .done(result)
        } catch {
            return .failed(explain(Problem(error), source: source, folder: folder, mode: mode))
        }
    }

    /// 文件夹内原地改写文件不会刷新目录时间。复制前记录源树，复制完再核对每个子项。
    static func copyVerified(from source: URL, to temporary: URL, original: FileIdentity.Version,
                             copy: (URL, URL) throws -> Void = FileManager.default.copyItem(at:to:)) throws {
        let tree = original.identity.isDirectory ? try FileSnapshot(source, expected: original.identity) : nil
        try copy(source, temporary)
        try verifyCopySource(source, original: original)
        try tree?.validate(source)
    }

    private static func verifyCopySource(_ source: URL, original: FileIdentity.Version) throws {
        let current = try FileIdentity.version(of: source)
        guard current.unchangedContent(comparedTo: original) else {
            throw Problem(reason: L10n.text("「%@」在复制过程中已变化，请重新选择", source.lastPathComponent),
                          isGone: !current.identity.sameFile(as: original.identity))
        }
    }

    /// 正向移动和精确移回共用。发布前失败可重试，发布后失败保留两份并报告实际位置。
    static func moveAcrossVolumes(_ source: URL, original: FileIdentity, into folder: URL,
                                  recycle: (URL) throws -> URL? = UndoCenter.shared.trashHandler,
                                  publish: (URL) throws -> URL) throws -> (url: URL, identity: FileIdentity) {
        let before = try FileSnapshot(source, expected: original, requireRemovable: true)
        func partialMove(_ destination: URL, _ error: Error) -> Problem {
            Problem(reason: L10n.text("已复制到「%@」，原件未能完整移除，请核对两处文件（%@）",
                                      destination.path, Problem(error).reason), isPartialMove: true)
        }
        func unverifiedRecovery() -> Problem {
            Problem(reason: L10n.text("无法核实「%@」的回收位置，请检查废纸篓", source.lastPathComponent))
        }
        return try staged(in: folder) { temporary in
            try FileManager.default.copyItem(at: source, to: temporary)
            let copy = try FileSnapshot(temporary, expected: nil)
            try verifyCopySource(source, original: before.root)
            let (destination, saved) = try withVerifiedItem(source, expected: original) { isolated in
                // 隔离改名会改变 ctime。从这里起，同大小、同 mtime 的再次写入也要拦下。
                guard let isolatedSource = before.relocated(to: isolated) else {
                    throw Problem(reason: L10n.text("「%@」在复制过程中已变化，请重新选择", source.lastPathComponent))
                }
                try isolatedSource.validate(isolated)
                let destination = try publish(temporary)
                do {
                    try copy.validate(destination, afterRename: true)
                    try isolatedSource.validate(isolated)
                    // 有些编辑器用新文件替换原路径保存。保留这份新文件和被隔离的原件。
                    guard Item(source, followLinks: false) == .missing else {
                        throw Problem(reason: L10n.text("「%@」已变化", source.lastPathComponent))
                    }
                    // 已打开的句柄在复验后仍可继续写。整件回收保留原 inode，失败则恢复可见原件。
                    let saved = try recycle(isolated)
                    guard Item(isolated, followLinks: false) == .missing else { throw unverifiedRecovery() }
                    return (destination, saved)
                } catch {
                    throw partialMove(destination, error)
                }
            }
            // 回收本身也有耗时。发现这期间的保存就从实际回收位置恢复，绝不取回同名替换件。
            guard let saved else { throw partialMove(destination, unverifiedRecovery()) }
            do {
                try before.validate(saved, afterRename: true)
            } catch {
                guard FileIdentity.capture(saved)?.sameFile(as: original) == true else {
                    throw partialMove(destination, unverifiedRecovery())
                }
                throw recover(partialMove(destination, error), from: saved, to: source, expected: original)
            }
            return (destination, copy.identity)
        }
    }

    /// 权限问题要说清楚是哪一头不让动
    private static func explain(_ problem: Problem, source: URL, folder: URL, mode: Mode) -> Problem {
        if problem.isWriteDenied {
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
    static func trash(_ url: URL, expected: FileIdentity? = nil) throws -> (trashed: URL?, identity: FileIdentity) {
        if let locked = locked(url) { throw locked }
        let identity = try FileIdentity.read(url)
        if let expected, !identity.sameFile(as: expected) {
            throw Problem(reason: L10n.text("「%@」已被替换，请重新选择", url.lastPathComponent), isGone: true)
        }
        // 直接从原路径移到系统废纸篓，保留系统“放回原处”所需的位置。
        var resulting: NSURL?
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: &resulting)
        } catch {
            throw Problem(error)
        }
        return (resulting as URL?, identity)
    }

    /// 只有同卷父目录仍在且能确定叶节点缺失，才可以放弃该项的撤销记录。
    static func versionForUndo(_ url: URL, expected: FileIdentity) throws -> FileIdentity.Version? {
        do {
            return try FileIdentity.version(of: url)
        } catch let error as POSIXError where error.code == .ENOENT {
            let folder = url.deletingLastPathComponent()
            guard let parent = FileIdentity.capture(folder), parent.isDirectory, parent.volume == expected.volume else {
                throw Problem.parentChanged
            }
            return nil
        }
    }

    static func verifyParent(of url: URL, expected: FileIdentity?) throws {
        guard let expected, expected.isDirectory,
              FileIdentity.capture(url.deletingLastPathComponent())?.sameFile(as: expected) == true else {
            throw Problem.parentChanged
        }
    }

    static func restoreFromTrash(trashedURL: URL, to source: URL,
                                 expected: FileIdentity? = nil, parentIdentity: FileIdentity? = nil) throws {
        let identity = try expected ?? FileIdentity.read(trashedURL)
        let parent = parentIdentity ?? FileIdentity.capture(source.deletingLastPathComponent())
        try verifyParent(of: source, expected: parent)
        do {
            try moveExact(from: trashedURL, to: source, expected: identity, parentIdentity: parent)
        } catch {
            let problem = Problem(error)
            guard problem.isPrivacyBlock || problem.isWriteDenied || Problem.code(of: error) == EXDEV,
                  problem.recoveryURL == nil || problem.recoveryURL == trashedURL else { throw problem }
            try verifyParent(of: source, expected: parent)
            guard FileIdentity.capture(trashedURL)?.sameFile(as: identity) == true else { throw problem }
            if let fallback = FinderBridge.restoreFromTrash(trashedURL, to: source, expected: identity,
                                                            parentIdentity: parent) {
                throw fallback
            }
        }
    }

    /// 先独占移入同卷私有目录，再核验实际移入的对象。恢复失败时保留现场。
    static func withVerifiedItem<T>(_ url: URL, expected: FileIdentity,
                                    operation: (URL) throws -> T) throws -> T {
        guard try FileIdentity.read(url).sameFile(as: expected) else {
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
            guard try FileIdentity.read(isolated).sameFile(as: expected) else {
                throw Problem(reason: L10n.text("「%@」已被替换，请重新选择", url.lastPathComponent), isGone: true)
            }
            return try operation(isolated)
        } catch {
            throw recover(Problem(error), from: isolated, to: url, expected: expected)
        }
    }

    private static func recover(_ failure: Problem, from current: URL, to source: URL, expected: FileIdentity) -> Problem {
        let recovery = restoreOrRecover(from: current, to: source)
        var problem = failure
        problem.recoveryURL = recovery.url
        if let error = recovery.problem {
            problem.reason = L10n.text("%@，请检查「%@」%@", problem.reason, (recovery.url ?? current).path, error.reason)
            if recovery.url == nil, FileIdentity.capture(current)?.sameFile(as: expected) == true {
                problem.recoveryURL = current
            }
        }
        return problem
    }

    static func removeForever(_ url: URL, expected: FileIdentity) throws {
        guard expected.canDeleteForever else { throw Problem.cannotDeleteForever }
        try withVerifiedItem(url, expected: expected) { isolated in
            try unlinkFile(isolated)
        }
    }

    /// unlink 只移除最后一个目录项。即使发生并发替换，也不会递归清空目录或跟随链接。
    private static func unlinkFile(_ url: URL) throws {
        guard unlink(url.path) == 0 else {
            let error = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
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
        let ext = URL(fileURLWithPath: "/" + name, isDirectory: false).pathExtension
        if ext.isEmpty { return (name, "") }
        return (String(name.dropLast(ext.count + 1)), ext)
    }

    static let maximumNameIndex = 9999

    static func numberedName(_ base: String, _ ext: String, index: Int) -> String {
        (index == 1 ? base : "\(base) \(index)") + (ext.isEmpty ? "" : ".\(ext)")
    }

    /// 断开的符号链接也占用名字。无权核实时不能把它当成空位。
    static func nameIsAvailable(_ target: URL) throws -> Bool {
        var info = stat()
        if lstat(target.path, &info) == 0 { return false }
        guard errno == ENOENT else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return true
    }

    /// 只预览下一个可用名字，不真正写入（供图片体积估算使用）
    static func nextFreeName(_ base: String, _ ext: String, in folder: URL,
                             caseSensitive: Bool? = nil, reserved: Set<String> = []) -> String {
        let sensitive = caseSensitive ?? BatchRenamePlan.isCaseSensitiveVolume(folder)
        for index in 1...maximumNameIndex {
            let name = numberedName(base, ext, index: index)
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
        for index in 1...maximumNameIndex {
            let name = numberedName(base, ext, index: index)
            let target = folder.appendingPathComponent(name)
            guard try nameIsAvailable(target) else { continue }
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
        return Output(url: url, snapshot: snapshot?.relocated(to: url))
    }

    /// 原子改名且绝不覆盖目标：目标已存在时返回 EEXIST。
    static func moveExclusive(from source: URL, to destination: URL, parentIdentity: FileIdentity? = nil) throws {
        if let parentIdentity {
            // 用已验证的目录描述符落位，避免核验后同名目录被替换或改指。
            let folder = destination.deletingLastPathComponent()
            let fd = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            defer { close(fd) }
            guard try FileIdentity.read(descriptor: fd).sameFile(as: parentIdentity) else {
                throw Problem.parentChanged
            }
            guard renameatx_np(AT_FDCWD, source.path, fd, destination.lastPathComponent, UInt32(RENAME_EXCL)) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } else if renamex_np(source.path, destination.path, UInt32(RENAME_EXCL)) != 0 {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    /// 精确移动到指定名字（不自动编号）。同卷原子 rename；跨卷先复制到隐藏临时名再落位。
    static func moveExact(from source: URL, to destination: URL, expected: FileIdentity,
                          parentIdentity: FileIdentity? = nil) throws {
        let destinationFolder = destination.deletingLastPathComponent()
        let parent = try parentIdentity ?? FileIdentity.read(destinationFolder)
        try verifyParent(of: destination, expected: parent)
        guard Item(destination, followLinks: false) == .missing else {
            throw Problem(reason: L10n.text("那里已经有同名的文件「%@」了，没有覆盖", destination.lastPathComponent))
        }
        if expected.volume == parent.volume {
            try withVerifiedItem(source, expected: expected) { isolated in
                try moveExclusive(from: isolated, to: destination, parentIdentity: parent)
            }
            return
        }
        let original = try FileIdentity.read(source)
        guard original.sameFile(as: expected) else { throw Problem.gone }
        _ = try moveAcrossVolumes(source, original: original, into: destinationFolder) { temporary in
            try moveExclusive(from: temporary, to: destination, parentIdentity: parent)
            return destination
        }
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
        if BatchRenamePlan.hasOverlappingSelection(requests.map(\.source)) {
            let problem = Problem(reason: BatchRenameConflict.overlappingSelection.message)
            result.failed = requests.map { RenameFailure(source: $0.source, destination: $0.destination, problem: problem) }
            result.completed = result.total
            progress?(result.completed, result.total)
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
            let current: FileIdentity
            do {
                current = try FileIdentity.read(request.source)
            } catch {
                return failedComponent(requests, failing: request, problem: Problem(error))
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
                guard try FileIdentity.read(current).sameFile(as: identity) else {
                    throw Problem(reason: L10n.text("「%@」在改名过程中被替换了", request.source.lastPathComponent), isGone: true)
                }
                // 交给文件系统区分同一目录项的大小写变化与另一条硬链接。普通 rename 对后者会空操作并报成功。
                do {
                    try moveExclusive(from: current, to: target)
                } catch where Problem.isNameTaken(error) {
                    throw Problem(reason: L10n.text("那里已经有同名的文件「%@」了，没有覆盖", target.lastPathComponent))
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
                                      isGone: problem.isGone, recoveryURL: rollback.recoveryURL)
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
        do {
            try moveExclusive(from: current, to: desired)
            return (desired, nil)
        } catch where Problem.isNameTaken(error) {
            // 原名被占用（包括指向同一 inode 的硬链接），继续尝试同目录的可见编号名。
        } catch {
            return (nil, Problem(error))
        }
        let folder = desired.deletingLastPathComponent()
        let split = splitName(desired)
        do {
            let recovery = try firstFreeName(split.base, split.ext, in: folder) { target in
                try moveExclusive(from: current, to: target)
            }
            return (recovery, Problem(reason: L10n.text("原名「%@」被占用，已恢复到「%@」", desired.lastPathComponent, recovery.lastPathComponent),
                                      recoveryURL: recovery))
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
    let root: FileIdentity.Version
    var identity: FileIdentity { root.identity }
    private let children: [String: FileIdentity.Version]

    init(_ url: URL, expected: FileIdentity?, requireRemovable: Bool = false) throws {
        let current = try FileIdentity.version(of: url, requireRemovable: requireRemovable)
        if let expected, !current.identity.unchangedContent(comparedTo: expected) {
            throw Problem(reason: L10n.text("「%@」已变化", url.lastPathComponent))
        }
        root = current
        var entries: [String: FileIdentity.Version] = [:]
        try Self.walk(url, root: current.identity, requireRemovable: requireRemovable) { path, info in
            entries[path] = info
        }
        children = entries
    }

    private init(root: FileIdentity.Version, children: [String: FileIdentity.Version]) {
        self.root = root
        self.children = children
    }

    /// 我们的改名会刷新根项状态时间。保留发布前的树清单，绝不接管同名替换件。
    func relocated(to url: URL) -> FileSnapshot? {
        guard let current = try? FileIdentity.version(of: url),
              current.unchangedContent(comparedTo: root, afterRename: true) else { return nil }
        return FileSnapshot(root: current, children: children)
    }

    private static func walk(_ url: URL, root current: FileIdentity, requireRemovable: Bool = false,
                             visit: (String, FileIdentity.Version) throws -> Void) throws {
        var pending = current.isDirectory ? [(url, "")] : []
        while let (folder, prefix) = pending.popLast() {
            if requireRemovable, access(folder.path, W_OK | X_OK) != 0 {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) {
                let child = folder.appendingPathComponent(name, isDirectory: false)
                let info = try FileIdentity.version(of: child, requireRemovable: requireRemovable)
                guard info.identity.volume == current.volume else {
                    throw Problem(reason: L10n.text("无法核实「%@」", name))
                }
                let relative = prefix + name
                try visit(relative, info)
                if info.identity.isDirectory { pending.append((child, relative + "/")) }
            }
        }
    }

    /// 逐项比对，遇到差异立即停止，避免在撤销大目录时再创建一份完整快照。
    func validate(_ url: URL, afterRename: Bool = false) throws {
        guard try FileIdentity.version(of: url).unchangedContent(comparedTo: root, afterRename: afterRename) else {
            throw Problem(reason: L10n.text("「%@」已变化", url.lastPathComponent))
        }
        guard identity.isDirectory else { return }
        let changed = Problem(reason: L10n.text("「%@」内有文件被修改，已保留整个文件夹", url.lastPathComponent))
        var checked = 0
        try Self.walk(url, root: identity) { path, info in
            guard let previous = children[path], info.unchangedContent(comparedTo: previous) else { throw changed }
            checked += 1
        }
        guard checked == children.count else { throw changed }
    }
}
