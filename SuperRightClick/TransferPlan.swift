import Darwin
import Foundation

/// 后台只读预检。每行保留选取时的身份，执行时再核对源、目标目录和预留名称。
struct TransferPlan {
    struct Row {
        /// 每行只保留一种结果。预览或执行用到目标时再组成完整 URL。
        fileprivate enum Placement {
            case ready(URL, name: String, renamed: Bool)
            case alreadyThere
            case blocked(Problem)
        }

        let file: FileSelection
        fileprivate let placement: Placement
        let crossVolume: Bool

        var destination: URL? {
            switch placement {
            case .ready(let folder, let name, _):
                return folder.appendingPathComponent(name, isDirectory: file.identity.isDirectory)
            case .alreadyThere: return file.sourceURL
            case .blocked: return nil
            }
        }

        var issue: Problem? {
            if case .blocked(let issue) = placement { return issue }
            return nil
        }

        var alreadyThere: Bool {
            if case .alreadyThere = placement { return true }
            return false
        }

        var renamed: Bool {
            if case .ready(_, _, let renamed) = placement { return renamed }
            return false
        }

        var canExecute: Bool {
            if case .ready = placement { return true }
            return false
        }
    }

    let folder: URL
    let mode: FileOps.Mode
    let target: FileIdentity?
    let rows: [Row]
    let needsPreview: Bool

    static func build(_ files: [FileSelection], to folder: URL, mode: FileOps.Mode,
                      expectedFolder: FileIdentity? = nil,
                      confirmedFolder: FolderProbe.Status.Identity? = nil) -> TransferPlan {
        func blocked(_ issue: Problem) -> TransferPlan {
            let rows = files.map {
                Row(file: $0, placement: .blocked(issue), crossVolume: false)
            }
            return TransferPlan(folder: folder, mode: mode, target: nil, rows: rows, needsPreview: !rows.isEmpty)
        }

        let common = commonParent(of: files)
        if common == nil, BatchRenamePlan.hasOverlappingSelection(files.map(\.sourceURL)) {
            return blocked(.overlappingFiles)
        }
        let changed = Problem(reason: L10n.text("目标文件夹已变化，请重新选择"))
        guard folder.isFileURL else { return blocked(changed) }
        let target: FileIdentity
        do {
            target = try FileIdentity.read(folder)
        } catch {
            return blocked(problem(error, at: folder, destination: true))
        }
        guard target.isDirectory, expectedFolder?.sameFile(as: target) != false,
              confirmedFolder?.matches(target) != false else { return blocked(changed) }
        // 落位会以只读方式打开目录描述符，且需要在目录内建临时项和改名。
        guard access(folder.path, R_OK | W_OK | X_OK) == 0 else { return blocked(.cannotWrite(folder)) }

        // 逐项核对互不影响，可以并行读取。名字仍按选取顺序依次预留。
        let targetItem = FileOps.Item.found(volume: target.volume, number: target.inode, isFolder: true)
        let ancestors = files.contains { $0.identity.isDirectory } ? ancestorItems(of: folder) : []
        let parent = mode == .move ? common.map { Parent($0, target: targetItem) } : nil
        var names = Names(folder: folder, caseSensitive: BatchRenamePlan.isCaseSensitiveVolume(folder))
        func row(_ file: FileSelection, _ check: Check) -> Row {
            let crossVolume = file.identity.volume != target.volume
            do {
                switch check {
                case .alreadyThere:
                    return Row(file: file, placement: .alreadyThere, crossVolume: false)
                case .ready(let base, let ext, let isVacant):
                    let (name, index) = try names.reserve(base, ext, isVacant: isVacant)
                    return Row(file: file, placement: .ready(folder, name: name, renamed: index > 1),
                               crossVolume: crossVolume)
                case .changed:
                    throw Problem(reason: L10n.text("「%@」已变化，请重新选择", file.sourceURL.lastPathComponent), isGone: true)
                case .containsTarget:
                    throw Problem(reason: L10n.text("不能放进它自己里面"))
                case .lockedParent(let name):
                    throw Problem(reason: L10n.text("「%@」里的文件不允许移走", name), isWriteDenied: true)
                case .unreadable(let isPrivacyBlock):
                    throw Problem(reason: L10n.text("超右没有权限访问「%@」", file.sourceURL.lastPathComponent),
                                  isPrivacyBlock: isPrivacyBlock)
                case .failed(let error):
                    throw error
                }
            } catch {
                return Row(file: file, placement: .blocked(problem(error, at: file.sourceURL)),
                           crossVolume: crossVolume)
            }
        }
        var rows: [Row] = []
        rows.reserveCapacity(files.count)
        let batchSize = 4_096
        for start in stride(from: 0, to: files.count, by: batchSize) {
            let checks = OrderedParallel.map(min(batchSize, files.count - start)) { offset in
                Check(files[start + offset], mode: mode, target: targetItem, folder: folder, ancestors: ancestors,
                      parent: parent)
            }
            for (offset, check) in checks.enumerated() { rows.append(row(files[start + offset], check)) }
        }
        guard FileIdentity.capture(folder)?.sameFile(as: target) == true else { return blocked(changed) }
        let needsPreview = rows.contains { $0.renamed || $0.crossVolume || $0.issue != nil }
        return TransferPlan(folder: folder, mode: mode, target: target, rows: rows, needsPreview: needsPreview)
    }

    // Problem(error) 会记录磁盘日志。预检只把失败原因带回这一行，目标失效不能丢弃剪切的源。
    private static func problem(_ error: Error, at url: URL, destination: Bool = false) -> Problem {
        if let issue = error as? Problem { return issue }
        switch Problem.code(of: error) {
        case ENOENT, ENOTDIR:
            return destination ? Problem(reason: L10n.text("找不到「%@」这个文件夹", url.lastPathComponent)) : .gone
        case EPERM:
            return Problem(reason: L10n.text("macOS 不让超右访问它"), isPrivacyBlock: true)
        case EACCES, EROFS: return destination ? .cannotWrite(url) : .noPermission
        case ENAMETOOLONG: return Problem(reason: L10n.text("文件名太长"))
        default: return Problem(reason: L10n.text("无法核实「%@」", url.lastPathComponent))
        }
    }

    /// 目标目录自身和各级上级，每次预检只读一遍。
    private static func ancestorItems(of folder: URL) -> [FileOps.Item] {
        var items: [FileOps.Item] = []
        var path = folder.resolvingSymlinksInPath().path
        while true {
            items.append(FileOps.Item(URL(fileURLWithPath: path)))
            let parent = (path as NSString).deletingLastPathComponent
            if parent == path || parent.isEmpty { return items }
            path = parent
        }
    }

    /// 同一目录的选区不会有父子重叠，移动时也只需核对一次来源目录。
    private static func commonParent(of files: [FileSelection]) -> URL? {
        guard let first = files.first else { return nil }
        let parent = first.sourceURL.deletingLastPathComponent()
        let path = parent.path
        let prefix = (path == "/" ? path : path + "/").utf8
        for file in files {
            let bytes = file.path.utf8
            let name = bytes.dropFirst(prefix.count)
            guard bytes.starts(with: prefix), !name.isEmpty, !name.contains(0x2F),
                  !name.elementsEqual(".".utf8), !name.elementsEqual("..".utf8) else { return nil }
        }
        return parent
    }

    private struct Parent {
        let isTarget: Bool
        let isWritable: Bool
        let name: String

        init(_ url: URL, target: FileOps.Item) {
            isTarget = FileOps.Item(url).isSame(as: target)
            isWritable = access(url.path, W_OK | X_OK) == 0
            name = url.lastPathComponent
        }
    }

    /// 单个来源的只读核对结果。文案和名字留给顺序阶段处理。
    private enum Check {
        /// isVacant 表示原名在目标里确实空着，其余情况由顺序阶段再查
        case ready(base: String, ext: String, isVacant: Bool)
        case alreadyThere
        case changed
        case containsTarget
        case lockedParent(String)
        case unreadable(isPrivacyBlock: Bool)
        case failed(Error)

        init(_ file: FileSelection, mode: FileOps.Mode, target: FileOps.Item, folder: URL,
             ancestors: [FileOps.Item], parent: Parent?) {
            let source = file.sourceURL
            let current: FileIdentity
            do {
                current = try FileIdentity.version(of: source, requireRemovable: mode == .move).identity
            } catch {
                self = .failed(error)
                return
            }
            guard current.unchangedContent(comparedTo: file.identity) else { self = .changed; return }
            if current.isDirectory {
                let item = FileOps.Item.found(volume: current.volume, number: current.inode, isFolder: true)
                if ancestors.contains(where: { $0.isSame(as: item) }) { self = .containsTarget; return }
            }
            if mode == .move {
                let parent = parent ?? Parent(source.deletingLastPathComponent(), target: target)
                if parent.isTarget { self = .alreadyThere; return }
                guard parent.isWritable else { self = .lockedParent(parent.name); return }
            }
            // 同卷改名只需要父目录权限。复制链接本身时也不读取它指向的项目。
            if mode == .copy || current.volume != target.volume, current.type != S_IFLNK {
                guard access(source.path, current.isDirectory ? R_OK | X_OK : R_OK) == 0 else {
                    self = .unreadable(isPrivacyBlock: errno == EPERM)
                    return
                }
            }
            let split = current.isDirectory ? FileOps.splitName(source) : FileOps.splitFileName(source.lastPathComponent)
            let name = FileOps.numberedName(split.base, split.ext, index: 1)
            let targetURL = folder.appendingPathComponent(name, isDirectory: current.isDirectory)
            let isVacant = (try? FileOps.nameIsAvailable(targetURL)) == true
            self = .ready(base: split.base, ext: split.ext, isVacant: isVacant)
        }
    }

    private struct Names {
        struct Series: Hashable {
            let base: String
            let ext: String
        }

        let folder: URL
        let caseSensitive: Bool
        var reserved = Set<String>()
        var nextIndex: [Series: Int] = [:]

        func key(_ name: String) -> String {
            BatchRenamePlan.normalizedKey(name, caseSensitive: caseSensitive)
        }

        /// 原名已在批量预检中查过；撞名时按选区顺序预留后续编号。
        mutating func reserve(_ base: String, _ ext: String, isVacant: Bool) throws -> (name: String, index: Int) {
            let original = FileOps.numberedName(base, ext, index: 1)
            if isVacant, reserved.insert(key(original)).inserted { return (original, 1) }
            let series = Series(base: key(base), ext: key(ext))
            var index = nextIndex[series] ?? 1
            while index <= FileOps.maximumNameIndex {
                let name = FileOps.numberedName(base, ext, index: index)
                let normalized = key(name)
                defer { index += 1 }
                guard !reserved.contains(normalized) else { continue }
                do {
                    guard try FileOps.nameIsAvailable(folder.appendingPathComponent(name, isDirectory: false)) else { continue }
                } catch {
                    nextIndex[series] = index
                    throw TransferPlan.problem(error, at: folder, destination: true)
                }
                nextIndex[series] = index + 1
                reserved.insert(normalized)
                return (name, index)
            }
            nextIndex[series] = index
            throw Problem(reason: L10n.text("同名的文件太多了"))
        }
    }
}
