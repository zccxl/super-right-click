import Foundation

extension FolderProbe.Status.Identity {
    func matches(_ identity: FileIdentity) -> Bool {
        identity.isDirectory && volume == identity.volume && inode == identity.inode
            && birthSec == identity.birthSec && birthNsec == identity.birthNsec
    }
}

/// 常用询问只需要判断目标本身、祖先和同一父目录的文件，不传回整张剪切板。
struct CutIndex {
    let id: String
    let paths: [String]
    private let sources: Set<String>
    private let siblings: [String: Int]
    let legacy: Bool

    init(id: String, paths: [String], legacy: Bool = false) {
        self.id = id
        self.paths = paths
        self.legacy = legacy
        sources = Set(paths)
        var counts: [String: Int] = [:]
        for path in paths {
            counts[(path as NSString).deletingLastPathComponent, default: 0] += 1
        }
        siblings = counts
    }

    init(_ board: ConfigStore.CutBoard) {
        self.init(id: board.id.uuidString, paths: board.files.map(\.path))
    }

    func summary(for target: String?) -> CutSummary {
        var movable = 0
        if !legacy, let target, target.hasPrefix("/") {
            movable = paths.count - (siblings[target] ?? 0)
            var path = target
            while path != "/" && !path.isEmpty {
                if sources.contains(path) { movable -= 1 }
                path = (path as NSString).deletingLastPathComponent
            }
        }
        return CutSummary(id: id, count: paths.count, movable: max(0, movable))
    }
}

/// 串行处理剪切、领取、取消和部分失败的写回。菜单只读轻量快照，磁盘工作在队列上。
final class CutState {
    private let queue = DispatchQueue(label: "com.zxl.superrightclick.cut", qos: .userInitiated)
    private let lock = NSLock()
    private var index: CutIndex?
    private var active = Set<String>()
    private let read: () -> ConfigStore.CutBoard?
    private let paths: () -> [String]
    private let write: ([FileSelection]) throws -> ConfigStore.CutBoard?

    init(read: @escaping () -> ConfigStore.CutBoard? = ConfigStore.readCutBoard,
         paths: @escaping () -> [String] = ConfigStore.readCutPaths,
         write: @escaping ([FileSelection]) throws -> ConfigStore.CutBoard? = ConfigStore.writeCutBoard) {
        self.read = read
        self.paths = paths
        self.write = write
        queue.async { self.refresh() }
    }

    var snapshot: CutIndex? {
        lock.lock()
        defer { lock.unlock() }
        return index
    }

    private func set(_ value: CutIndex?) {
        lock.lock()
        index = value
        lock.unlock()
    }

    private func refresh() {
        if let board = read() {
            set(CutIndex(board))
        } else {
            let old = paths()
            set(old.isEmpty ? nil : CutIndex(id: UUID().uuidString, paths: old, legacy: true))
        }
    }

    private static var stale: Problem {
        Problem(reason: L10n.text("剪切内容已变化，请重新打开菜单或快捷面板"))
    }

    func save(_ files: [FileSelection], replacing expectedID: String? = nil,
              completion: @escaping (Result<Void, Error>) -> Void) {
        queue.async {
            let result = Result {
                if !files.isEmpty, BatchRenamePlan.hasOverlappingSelection(files.map(\.sourceURL)) {
                    throw Problem.overlappingFiles
                }
                if let expectedID {
                    guard let current = self.snapshot, current.id == expectedID,
                          !self.active.contains(expectedID) else { throw Self.stale }
                    let board = self.read()
                    guard board?.id.uuidString == expectedID ||
                            (current.legacy && board == nil && self.paths() == current.paths) else {
                        self.refresh()
                        throw Self.stale
                    }
                }
                self.set(try self.write(files).map(CutIndex.init))
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    func claim(_ id: String, completion: @escaping (Result<ConfigStore.CutBoard, Problem>) -> Void) {
        queue.async {
            guard self.snapshot?.id == id, !self.active.contains(id),
                  let board = self.read(), board.id.uuidString == id, !board.files.isEmpty else {
                DispatchQueue.main.async { completion(.failure(Self.stale)) }
                return
            }
            self.active.insert(id)
            DispatchQueue.main.async { completion(.success(board)) }
        }
    }

    func isCurrentClaim(_ id: String) -> Bool {
        queue.sync { active.contains(id) && snapshot?.id == id && read()?.id.uuidString == id }
    }

    func release(_ id: String) {
        queue.async { self.active.remove(id) }
    }

    func finish(_ board: ConfigStore.CutBoard, retry: Set<String>,
                completion: @escaping (Result<Void, Error>) -> Void) {
        queue.async {
            let id = board.id.uuidString
            let result = Result { () throws -> Void in
                guard self.active.remove(id) != nil, self.snapshot?.id == id else { return }
                guard self.read()?.id == board.id else {
                    self.refresh()
                    return
                }
                let remaining = board.files.filter { retry.contains($0.path) }
                do {
                    self.set(try self.write(remaining).map(CutIndex.init))
                } catch {
                    // 已经完成的项目不能在保存失败后被同一张旧菜单再次提交。
                    self.set(nil)
                    throw error
                }
            }
            DispatchQueue.main.async { completion(result) }
        }
    }
}

/// 路径由界面传回，身份只保存在主程序中。过期或来自上一次启动的菜单须重新打开。
struct ActionSelection {
    let files: [FileSelection]
    let folder: FileSelection?
    let failure: (url: URL, problem: Problem)?
    var canDeleteForever: Bool {
        !files.isEmpty && files.allSatisfy { $0.identity.canDeleteForever }
    }

    init(urls: [URL], folder: URL?) {
        self.folder = folder.flatMap(FileSelection.init)
        var captured: [FileSelection] = []
        captured.reserveCapacity(urls.count)
        for url in urls {
            do {
                captured.append(FileSelection(url, identity: try FileIdentity.read(url)))
            } catch {
                files = []
                failure = (url, Problem(error))
                return
            }
        }
        files = captured
        failure = nil
    }

    func matches(_ urls: [URL]) -> Bool {
        failure == nil && files.count == urls.count
            && zip(files, urls).allSatisfy { $0.path.utf8.elementsEqual($1.path.utf8) }
    }
}

extension FileSelection {
    var sourceURL: URL { URL(fileURLWithPath: path, isDirectory: identity.isDirectory) }
}

extension Problem {
    static var overlappingFiles: Problem {
        Problem(reason: L10n.text("同时选中了文件夹和里面的项目。请只选择最外层的文件夹。"))
    }
}

final class ActionSelections {
    private let lock = NSLock()
    private var entries: [(id: String, value: ActionSelection)] = []

    @discardableResult
    func capture(id: String, urls: [URL], folder: URL?) -> ActionSelection {
        let value = ActionSelection(urls: urls, folder: folder)
        lock.lock()
        defer { lock.unlock() }
        if let existing = entries.first(where: { $0.id == id }) { return existing.value }
        entries.append((id, value))
        while entries.count > 10 || (entries.count > 1 && entries.reduce(0, { $0 + $1.value.files.count }) > 60_000) {
            entries.removeFirst()
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 300) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            self.entries.removeAll { $0.id == id }
            self.lock.unlock()
        }
        return value
    }

    func lookup(_ id: String?) -> ActionSelection? {
        guard let id else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return entries.first { $0.id == id }?.value
    }
}
