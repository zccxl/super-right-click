import Darwin
import Foundation

/// 批量改名规则（可同时启用，按「替换文字 → 加前后缀 → 编号」顺序依次生效）
struct BatchRenameRules: Codable, Equatable {
    enum NumberPosition: String, Codable, CaseIterable {
        case suffix // 放在末尾：交付_IMG_4081_01.HEIC
        case prefix // 放在开头：01_交付_IMG_4081.HEIC
    }

    var replaceEnabled: Bool = false
    var findText: String = ""
    var replaceText: String = ""
    var caseSensitive: Bool = false

    var affixEnabled: Bool = true
    var prefix: String = ""
    var suffix: String = ""

    var numberEnabled: Bool = false
    var startNumber: Int = 1
    var digits: Int = 2
    var step: Int = 1
    var separator: String = "_"
    var numberPosition: NumberPosition = .suffix

    /// 默认保持扩展名不变（只改主文件名）
    var keepExtension: Bool = true

    /// 没有任何规则会产生变化
    var isEffectivelyEmpty: Bool {
        let hasReplace = replaceEnabled && !findText.isEmpty
        let hasAffix = affixEnabled && (!prefix.isEmpty || !suffix.isEmpty)
        let hasNumber = numberEnabled
        return !(hasReplace || hasAffix || hasNumber)
    }
}

enum BatchRenameConflict: Equatable {
    case invalidCharacters(String)
    case emptyName
    case overlappingSelection
    case duplicateTarget(String)
    case occupiedByUnselected(String)

    var message: String {
        switch self {
        case .invalidCharacters:
            return L10n.text("文件名不能包含 / 或 :")
        case .emptyName:
            return L10n.text("改完后文件名不能为空")
        case .overlappingSelection:
            return L10n.text("选区同时包含文件夹和其中的项目，请分开改名")
        case .duplicateTarget(let name):
            return L10n.text("与另一项的新名字「%@」重复，请调整规则或开启编号", name)
        case .occupiedByUnselected(let name):
            return L10n.text("文件夹里已有未选中的「%@」", name)
        }
    }
}

struct BatchRenameItem: Identifiable, Equatable {
    let id: URL
    let sourceURL: URL
    let isDirectory: Bool
    let originalBase: String
    let originalExt: String
    let newBase: String
    let newExt: String
    fileprivate(set) var conflict: BatchRenameConflict?

    var originalName: String {
        originalExt.isEmpty ? originalBase : "\(originalBase).\(originalExt)"
    }

    var newName: String {
        newExt.isEmpty ? newBase : "\(newBase).\(newExt)"
    }

    var destinationURL: URL {
        sourceURL.deletingLastPathComponent().appendingPathComponent(newName)
    }

    var changed: Bool {
        originalExt == newExt ? originalBase != newBase : originalName != newName
    }
}

/// 一对改名映射（源 → 目标），供拓扑规划与执行引擎共用
struct BatchRenamePair: Equatable {
    let source: URL
    let destination: URL
}

/// 一个可独立执行、独立回滚的改名连通分量。
/// - 链（`1 -> 2`、`2 -> 3`）按「目标先空出的项先改」排好序，`needsStaging == false`
/// - 环（`a <-> b`、`1 -> 2 -> 3 -> 1`）需要先把所有成员移到隐藏中间名，`needsStaging == true`
struct BatchRenameComponent: Equatable {
    let pairs: [BatchRenamePair]
    let needsStaging: Bool
}

/// 两阶段执行计划：先处理所有环的隐藏中间名，再按分量顺序落位。
struct BatchRenameExecutionPlan: Equatable {
    let components: [BatchRenameComponent]

    var stagedPairs: [BatchRenamePair] {
        components.filter(\.needsStaging).flatMap(\.pairs)
    }

    var orderedPairs: [BatchRenamePair] {
        components.flatMap(\.pairs)
    }

    var isEmpty: Bool { components.isEmpty }
}

/// 把任意改名映射拆成互不干扰的链/环分量，并给出不会自撞的执行顺序。
enum BatchRenameTopology {
    static func components(for pairs: [BatchRenamePair]) -> [BatchRenameComponent] {
        guard !pairs.isEmpty else { return [] }

        var byParent: [String: [Int]] = [:]
        for (index, pair) in pairs.enumerated() {
            let parent = pair.source.deletingLastPathComponent().path
            byParent[parent, default: []].append(index)
        }

        var result: [(firstIndex: Int, component: BatchRenameComponent)] = []

        for (parentPath, indices) in byParent {
            let parentURL = URL(fileURLWithPath: parentPath, isDirectory: true)
            let local = indices.filter {
                pairs[$0].destination.deletingLastPathComponent().path == parentPath
            }
            let foreign = indices.filter {
                pairs[$0].destination.deletingLastPathComponent().path != parentPath
            }
            for index in foreign {
                result.append((index, BatchRenameComponent(pairs: [pairs[index]], needsStaging: false)))
            }
            guard !local.isEmpty else { continue }

            let caseSensitive = BatchRenamePlan.isCaseSensitiveVolume(parentURL)
            var sourceKeyToLocal: [String: Int] = [:]
            for (localIndex, globalIndex) in local.enumerated() {
                let key = BatchRenamePlan.normalizedKey(
                    pairs[globalIndex].source.lastPathComponent, caseSensitive: caseSensitive)
                if sourceKeyToLocal[key] == nil { sourceKeyToLocal[key] = localIndex }
            }

            // dep[i] = 当前占用 i 目标名的另一个改名项；它必须先挪走，i 才能落位。
            var dep = [Int?](repeating: nil, count: local.count)
            for (localIndex, globalIndex) in local.enumerated() {
                let pair = pairs[globalIndex]
                let sourceKey = BatchRenamePlan.normalizedKey(
                    pair.source.lastPathComponent, caseSensitive: caseSensitive)
                let destinationKey = BatchRenamePlan.normalizedKey(
                    pair.destination.lastPathComponent, caseSensitive: caseSensitive)
                // 仅大小写或 Unicode 规范化不同的改名是同一个文件，不需要依赖自己。
                if destinationKey == sourceKey { continue }
                if let other = sourceKeyToLocal[destinationKey], other != localIndex {
                    dep[localIndex] = other
                }
            }

            var dependents = [[Int]](repeating: [], count: local.count)
            for (index, dependency) in dep.enumerated() {
                if let dependency { dependents[dependency].append(index) }
            }

            // 先找弱连通分量，再在分量内做 Kahn 拓扑排序；排不完的就是环。
            var seen = [Bool](repeating: false, count: local.count)
            for start in local.indices where !seen[start] {
                var stack = [start]
                var component: [Int] = []
                seen[start] = true
                while let node = stack.popLast() {
                    component.append(node)
                    if let dependency = dep[node], !seen[dependency] {
                        seen[dependency] = true
                        stack.append(dependency)
                    }
                    for child in dependents[node] where !seen[child] {
                        seen[child] = true
                        stack.append(child)
                    }
                }
                component.sort()

                var indegree: [Int: Int] = [:]
                for node in component {
                    indegree[node] = dep[node] == nil ? 0 : 1
                }
                var queue = component.filter { indegree[$0] == 0 }
                var order: [Int] = []
                var cursor = 0
                while cursor < queue.count {
                    let node = queue[cursor]
                    cursor += 1
                    order.append(node)
                    for child in dependents[node] where indegree[child] != nil {
                        indegree[child]! -= 1
                        if indegree[child] == 0 { queue.append(child) }
                    }
                }

                let hasCycle = order.count < component.count
                if hasCycle {
                    // 环内成员全部先移到隐藏中间名，落位顺序任意。
                    order = component
                }
                let componentPairs = order.map { pairs[local[$0]] }
                result.append((local[component[0]],
                               BatchRenameComponent(pairs: componentPairs, needsStaging: hasCycle)))
            }
        }

        return result.sorted { $0.firstIndex < $1.firstIndex }.map(\.component)
    }
}

/// 预览与执行共用的批量改名方案（大小写卷、Unicode 规范化与拓扑换序）
struct BatchRenamePlan: Equatable {
    let items: [BatchRenameItem]
    let changedCount: Int
    let conflicts: [BatchRenameConflict]

    init(items: [BatchRenameItem]) {
        self.items = items
        changedCount = items.reduce(into: 0) { count, item in
            if item.changed { count += 1 }
        }
        conflicts = items.compactMap(\.conflict)
    }

    var changedItems: [BatchRenameItem] { items.filter(\.changed) }
    var hasErrors: Bool { !conflicts.isEmpty }
    var firstErrorMessage: String? { conflicts.first?.message }
    var canExecute: Bool { changedCount > 0 && !hasErrors }

    /// 供执行引擎使用的拓扑/两阶段计划；有冲突的方案不产生可执行步骤。
    func executionPlan() -> BatchRenameExecutionPlan {
        guard canExecute else { return BatchRenameExecutionPlan(components: []) }
        let pairs = changedItems.map {
            BatchRenamePair(source: $0.sourceURL, destination: $0.destinationURL)
        }
        return BatchRenameExecutionPlan(components: BatchRenameTopology.components(for: pairs))
    }

    /// 按「文件夹没有扩展名、文件只拆最后一个扩展名」的口径拆分文件名（不误切 第1.2节 接口说明.md）
    static func splitFileName(for url: URL) -> (base: String, ext: String, isDirectory: Bool) {
        // 普通文件无需查询包类型。目录、链接及无法确认的项目仍由系统判断。
        var info = stat()
        let isFolder: Bool
        if url.isFileURL, lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG {
            isFolder = false
        } else {
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            isFolder = values?.isDirectory == true && values?.isPackage != true
        }
        let name = url.lastPathComponent
        let ext = isFolder ? "" : url.pathExtension
        if ext.isEmpty {
            return (name, "", isFolder)
        }
        return (String(name.dropLast(ext.count + 1)), ext, isFolder)
    }

    /// 同一选区反复编辑规则时，只复用源文件信息。目标是否被占用仍由每次预览重新读取。
    struct Sources {
        fileprivate struct Entry {
            let url: URL
            let parent: String
            let split: (base: String, ext: String, isDirectory: Bool)
        }

        fileprivate var entries: [Entry] = []
        fileprivate var volumes: [String: VolumeTraits] = [:]
        fileprivate var selectedNames: [String: Set<String>] = [:]
        fileprivate var hasOverlap = false

        init(urls: [URL]) {
            var seen = Set<String>()
            entries.reserveCapacity(urls.count)
            var cache = VolumeTraits.Cache()
            let batchSize = 4096
            for start in stride(from: 0, to: urls.count, by: batchSize) {
                let batch = OrderedParallel.map(min(batchSize, urls.count - start)) { offset in
                    let url = urls[start + offset]
                    let entry = Entry(url: url, parent: url.deletingLastPathComponent().path, split: splitFileName(for: url))
                    return (url.standardizedFileURL.path, entry)
                }
                for (path, entry) in batch where seen.insert(path).inserted {
                    let parent = entry.parent
                    let traits = volumes[parent] ?? cache.traits(of: parent)
                    volumes[parent] = traits
                    let key = normalizedKey(entry.url.lastPathComponent, caseSensitive: traits.caseSensitive)
                    selectedNames[parent, default: []].insert(key)
                    entries.append(entry)
                }
            }
            if selectedNames.count > 1 {
                hasOverlap = BatchRenamePlan.hasOverlappingSelection(urls)
            }
        }
    }

    /// 只沿各个父目录向上走一次。单目录大选区无需逐项解析符号链接。
    static func hasOverlappingSelection(_ urls: [URL]) -> Bool {
        guard urls.count > 1 else { return false }
        let parents = Set(urls.lazy.map { $0.deletingLastPathComponent().path })
        guard parents.count > 1 else { return false }
        var ancestors = Set<String>()
        for parent in parents {
            let folder = URL(fileURLWithPath: parent, isDirectory: true).standardizedFileURL
            for path in [folder.path, folder.resolvingSymlinksInPath().path] {
                var current = path
                while !current.isEmpty && ancestors.insert(current).inserted {
                    current = (current as NSString).deletingLastPathComponent
                }
            }
        }
        if urls.contains(where: { ancestors.contains($0.standardizedFileURL.path) }) { return true }
        // 对大小写不同或经由其他别名访问的父目录，只比较可能重叠的目录身份。
        let ancestorNames = Set(ancestors.map { ($0 as NSString).lastPathComponent.lowercased() })
        let candidates = urls.filter { ancestorNames.contains($0.lastPathComponent.lowercased()) }
        guard !candidates.isEmpty else { return false }
        var identities: [dev_t: Set<ino_t>] = [:]
        for path in ancestors {
            if let entry = FileIdentity.capture(URL(fileURLWithPath: path, isDirectory: true)) {
                identities[entry.volume, default: []].insert(entry.inode)
            }
        }
        return candidates.contains { url in
            guard let current = FileIdentity.capture(url) else { return false }
            return identities[current.volume]?.contains(current.inode) == true
        }
    }

    /// 执行时从当前文件系统重新构建完整方案。
    static func build(urls: [URL], rules: BatchRenameRules,
                      checkExistingOnDisk: Bool = true, originalIndices: [String: Int] = [:]) -> BatchRenamePlan {
        build(sources: Sources(urls: urls), rules: rules, checkExistingOnDisk: checkExistingOnDisk,
              originalIndices: originalIndices)
    }

    static func build(sources: Sources, rules: BatchRenameRules,
                      checkExistingOnDisk: Bool = true, originalIndices: [String: Int] = [:]) -> BatchRenamePlan {
        let invalidSet = CharacterSet(charactersIn: "/:\u{0}")
        let step = max(1, rules.step)
        let digits = min(max(1, rules.digits), 6)

        var items: [BatchRenameItem] = []
        items.reserveCapacity(sources.entries.count)
        var targets: [String: [String: Int]] = [:]
        for (idx, entry) in sources.entries.enumerated() {
            if Task.isCancelled { return BatchRenamePlan(items: []) }
            let split = entry.split
            let origFull = split.ext.isEmpty ? split.base : "\(split.base).\(split.ext)"

            var working = rules.keepExtension ? split.base : origFull

            if rules.replaceEnabled, !rules.findText.isEmpty {
                let opts: String.CompareOptions = rules.caseSensitive ? [] : [.caseInsensitive]
                working = working.replacingOccurrences(of: rules.findText, with: rules.replaceText, options: opts)
            }
            if rules.affixEnabled {
                working = rules.prefix + working + rules.suffix
            }
            if rules.numberEnabled {
                // 重试仅处理失败项，仍沿用首轮选区的零基序号。
                let index = originalIndices.isEmpty ? idx : originalIndices[entry.url.path] ?? idx
                let (offset, productOverflow) = index.multipliedReportingOverflow(by: step)
                let (value, sumOverflow) = rules.startNumber.addingReportingOverflow(offset)
                guard index >= 0, !productOverflow, !sumOverflow else { return BatchRenamePlan(items: []) }
                let magnitude = String(value.magnitude)
                let sign = value < 0 ? "-" : ""
                let padding = max(0, digits - sign.count - magnitude.count)
                let numStr = sign + String(repeating: "0", count: padding) + magnitude
                switch rules.numberPosition {
                case .suffix:
                    working = working.isEmpty ? numStr : working + rules.separator + numStr
                case .prefix:
                    working = working.isEmpty ? numStr : numStr + rules.separator + working
                }
            }

            let finalBase: String
            let finalExt: String
            if rules.keepExtension {
                finalBase = working
                finalExt = split.ext
            } else if split.isDirectory {
                finalBase = working
                finalExt = ""
            } else {
                let tmpURL = URL(fileURLWithPath: "/" + working, isDirectory: false)
                let parsedExt = tmpURL.pathExtension
                if parsedExt.isEmpty {
                    finalBase = working
                    finalExt = ""
                } else {
                    finalBase = String(working.dropLast(parsedExt.count + 1))
                    finalExt = parsedExt
                }
            }

            var item = BatchRenameItem(id: entry.url, sourceURL: entry.url, isDirectory: split.isDirectory,
                                       originalBase: split.base, originalExt: split.ext,
                                       newBase: finalBase, newExt: finalExt, conflict: nil)
            let fullNew = item.newName
            if sources.hasOverlap {
                item.conflict = .overlappingSelection
            } else if fullNew.rangeOfCharacter(from: invalidSet) != nil {
                item.conflict = .invalidCharacters(fullNew)
            } else if fullNew.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || fullNew == "." || fullNew == ".." {
                item.conflict = .emptyName
            } else {
                let sensitive = sources.volumes[entry.parent]?.caseSensitive ?? false
                let key = normalizedKey(fullNew, caseSensitive: sensitive)
                if let previous = targets[entry.parent]?[key] {
                    item.conflict = .duplicateTarget(fullNew)
                    if items[previous].conflict == nil {
                        items[previous].conflict = .duplicateTarget(fullNew)
                    }
                } else {
                    targets[entry.parent, default: [:]][key] = idx
                }
            }
            items.append(item)
        }

        if checkExistingOnDisk {
            // 用目标索引查冲突，避免把目录内所有无关文件名再复制到集合。
            for (parent, indices) in targets {
                if Task.isCancelled { return BatchRenamePlan(items: []) }
                let selected = sources.selectedNames[parent] ?? []
                guard let traits = sources.volumes[parent] else { continue }
                let outside = indices.compactMap { selected.contains($0.key) ? nil : $0.value }
                guard !outside.isEmpty else { continue }
                // 在本机大目录中只改少数文件时，逐个查空位。查询失败或遇到占用时核对完整目录。
                if traits.canProbeNames, allVacant(outside, items: items, parent: parent) {
                    continue
                }
                // 流式核对冲突，不把整份目录常驻在预览中。
                guard let directory = opendir(parent) else { continue }
                defer { closedir(directory) }
                // readdir 返回变长记录，只读这条记录中有效的名字字节。
                guard let offset = MemoryLayout<dirent>.offset(of: \.d_name) else { continue }
                while let entry = readdir(directory) {
                    if Task.isCancelled { return BatchRenamePlan(items: []) }
                    let start = UnsafeRawPointer(entry).advanced(by: offset)
                    let bytes = UnsafeRawBufferPointer(start: start, count: Int(entry.pointee.d_namlen))
                    let name = String(decoding: bytes, as: UTF8.self)
                    // 与 FileManager 的目录列表一致，忽略附属文件。
                    if name == "." || name == ".." || name.hasPrefix("._") { continue }
                    let key = normalizedKey(name, caseSensitive: traits.caseSensitive)
                    if let index = indices[key], !selected.contains(key) {
                        items[index].conflict = .occupiedByUnselected(items[index].newName)
                    }
                }
            }
        }

        return BatchRenamePlan(items: items)
    }

    private static func allVacant(_ indices: [Int], items: [BatchRenameItem], parent: String) -> Bool {
        var info = stat()
        // 目录大小仅用于估算列举与逐项查询的成本，不用于判定名字是否占用。
        guard lstat(parent, &info) == 0, indices.count <= 8 + info.st_size / 192 else { return false }
        let prefix = parent == "/" ? parent : parent + "/"
        for index in indices {
            let name = items[index].newName
            guard !Task.isCancelled, isSimpleName(name),
                  lstat(prefix + name, &info) != 0, errno == ENOENT else { return false }
        }
        return true
    }

    private static func isSimpleName(_ name: String) -> Bool {
        name.unicodeScalars.allSatisfy { $0.isASCII || (0x4E00...0x9FFF).contains($0.value) }
    }

    static func normalizedKey(_ name: String, in folder: URL) -> String {
        normalizedKey(name, caseSensitive: isCaseSensitiveVolume(folder))
    }

    static func normalizedKey(_ name: String, caseSensitive: Bool) -> String {
        if isSimpleName(name) { return caseSensitive ? name : name.lowercased() }
        let canon = name.precomposedStringWithCanonicalMapping
        return caseSensitive ? canon : canon.lowercased().precomposedStringWithCanonicalMapping
    }

    /// APFS 默认不区分大小写；取不到卷信息时按不区分处理，宁可多报冲突也不自撞。
    static func isCaseSensitiveVolume(_ folder: URL) -> Bool {
        (try? folder.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]))?
            .volumeSupportsCaseSensitiveNames ?? false
    }
}

/// 同一个卷只读一次属性，大量分散目录不重复查询。
fileprivate struct VolumeTraits {
    let caseSensitive: Bool
    /// 本机 APFS / HFS+ 上，普通名字查不到就一定没有等价的目录项
    let canProbeNames: Bool

    static func caseSensitivity(of folder: URL) -> Bool? {
        (try? folder.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]))?.volumeSupportsCaseSensitiveNames
    }

    struct Cache {
        private var known: [dev_t: VolumeTraits] = [:]

        mutating func traits(of path: String) -> VolumeTraits {
            var info = stat()
            let isDirectory = lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
            if isDirectory, let traits = known[info.st_dev] { return traits }
            let folder = URL(fileURLWithPath: path, isDirectory: true)
            guard isDirectory else {
                return VolumeTraits(caseSensitive: VolumeTraits.caseSensitivity(of: folder) ?? false, canProbeNames: false)
            }
            let sensitivity = VolumeTraits.caseSensitivity(of: folder)
            let traits = VolumeTraits(caseSensitive: sensitivity ?? false,
                                      canProbeNames: sensitivity != nil && Self.isLocalMacVolume(path))
            known[info.st_dev] = traits
            return traits
        }

        private static func isLocalMacVolume(_ path: String) -> Bool {
            var info = statfs()
            guard statfs(path, &info) == 0, info.f_flags & UInt32(MNT_LOCAL) != 0 else { return false }
            let type = withUnsafeBytes(of: info.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            return type == "apfs" || type == "hfs"
        }
    }
}

/// 只读核对分块并行，结果仍按原顺序返回，小选区直接顺序执行。
/// 先处理第一项，之后每个任务独占一个连续区间，全部完成后再读取结果。
enum OrderedParallel {
    static func map<T>(_ count: Int, _ transform: (Int) -> T) -> [T] {
        guard count >= 128 else { return (0..<count).map(transform) }
        let size = 64
        return [T](unsafeUninitializedCapacity: count) { buffer, initialized in
            guard let results = buffer.baseAddress else { return }
            results.initialize(to: transform(0))
            DispatchQueue.concurrentPerform(iterations: (count - 1 + size - 1) / size) { part in
                autoreleasepool {
                    let start = 1 + part * size
                    for index in start..<min(start + size, count) {
                        (results + index).initialize(to: transform(index))
                    }
                }
            }
            initialized = count
        }
    }
}
