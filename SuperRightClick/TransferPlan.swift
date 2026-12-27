import Darwin
import Foundation

/// 后台只读预检。每行保留选取时的身份，执行时再核对源、目标目录和预留名称。
struct TransferPlan {
    struct Row {
        let file: FileSelection
        let destination: URL?
        let issue: Problem?
        let alreadyThere: Bool
        let crossVolume: Bool
        let renamed: Bool

        var canExecute: Bool { issue == nil && !alreadyThere && destination != nil }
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
                Row(file: $0, destination: nil, issue: issue, alreadyThere: false, crossVolume: false, renamed: false)
            }
            return TransferPlan(folder: folder, mode: mode, target: nil, rows: rows, needsPreview: !rows.isEmpty)
        }

        guard !BatchRenamePlan.hasOverlappingSelection(files.map(\.sourceURL)) else {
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

        let targetItem = FileOps.Item.found(volume: target.volume, number: target.inode, isFolder: true)
        var names = Names(folder: folder, caseSensitive: BatchRenamePlan.isCaseSensitiveVolume(folder))
        let rows = files.map { file -> Row in
            let source = file.sourceURL
            let crossVolume = file.identity.volume != target.volume
            do {
                let current = try FileIdentity.version(of: source, requireRemovable: mode == .move).identity
                guard current.unchangedContent(comparedTo: file.identity) else {
                    throw Problem(reason: L10n.text("「%@」已变化，请重新选择", source.lastPathComponent), isGone: true)
                }
                if current.isDirectory, FileOps.isInside(folder, source) {
                    throw Problem(reason: L10n.text("不能放进它自己里面"))
                }
                if mode == .move {
                    let parent = source.deletingLastPathComponent()
                    if FileOps.Item(parent).isSame(as: targetItem) {
                        return Row(file: file, destination: source, issue: nil,
                                   alreadyThere: true, crossVolume: false, renamed: false)
                    }
                    guard access(parent.path, W_OK | X_OK) == 0 else {
                        throw Problem(reason: L10n.text("「%@」里的文件不允许移走", parent.lastPathComponent),
                                      isWriteDenied: true)
                    }
                }
                // 同卷改名只需要父目录权限。复制链接本身时也不读取它指向的项目。
                if (mode == .copy || crossVolume), current.type != S_IFLNK {
                    let required = current.isDirectory ? R_OK | X_OK : R_OK
                    guard access(source.path, required) == 0 else {
                        let denied = errno == EPERM
                        throw Problem(reason: L10n.text("超右没有权限访问「%@」", source.lastPathComponent),
                                      isPrivacyBlock: denied)
                    }
                }
                let destination = try names.reserve(source, directory: current.isDirectory)
                return Row(file: file, destination: destination, issue: nil, alreadyThere: false,
                           crossVolume: crossVolume, renamed: destination.lastPathComponent != source.lastPathComponent)
            } catch {
                return Row(file: file, destination: nil, issue: problem(error, at: source),
                           alreadyThere: false, crossVolume: crossVolume, renamed: false)
            }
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

        /// 每组同名项从上次停下的编号继续，另用完整名称处理「a 2.txt」本身也在选区的情况。
        mutating func reserve(_ source: URL, directory: Bool) throws -> URL {
            let split = directory ? FileOps.splitName(source) : FileOps.splitFileName(source.lastPathComponent)
            let series = Series(base: key(split.base), ext: key(split.ext))
            var index = nextIndex[series] ?? 1
            while index <= FileOps.maximumNameIndex {
                let name = FileOps.numberedName(split.base, split.ext, index: index)
                index += 1
                let normalized = key(name)
                guard !reserved.contains(normalized) else { continue }
                let destination = folder.appendingPathComponent(name, isDirectory: directory)
                do {
                    guard try FileOps.nameIsAvailable(destination) else { continue }
                } catch {
                    nextIndex[series] = index - 1
                    throw TransferPlan.problem(error, at: folder, destination: true)
                }
                nextIndex[series] = index
                reserved.insert(normalized)
                return destination
            }
            nextIndex[series] = index
            throw Problem(reason: L10n.text("同名的文件太多了"))
        }
    }
}
