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
    let conflict: BatchRenameConflict?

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
        originalName != newName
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
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        let isFolder = values?.isDirectory == true && values?.isPackage != true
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
        fileprivate var caseSensitivity: [String: Bool] = [:]
        fileprivate var selectedNames: [String: Set<String>] = [:]
        fileprivate var hasOverlap = false

        init(urls: [URL]) {
            var seen = Set<String>()
            entries.reserveCapacity(urls.count)
            for url in urls where seen.insert(url.standardizedFileURL.path).inserted {
                let folder = url.deletingLastPathComponent()
                let parent = folder.path
                let sensitive = caseSensitivity[parent] ?? isCaseSensitiveVolume(folder)
                caseSensitivity[parent] = sensitive
                let key = normalizedKey(url.lastPathComponent, caseSensitive: sensitive)
                selectedNames[parent, default: []].insert(key)
                entries.append(Entry(url: url, parent: parent, split: splitFileName(for: url)))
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

        struct Draft {
            let newBase: String
            let newExt: String
            var conflict: BatchRenameConflict?

            var name: String { newExt.isEmpty ? newBase : "\(newBase).\(newExt)" }
        }

        var drafts: [Draft] = []
        drafts.reserveCapacity(sources.entries.count)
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
                let index = originalIndices[entry.url.path] ?? idx
                let (offset, productOverflow) = index.multipliedReportingOverflow(by: step)
                let (value, sumOverflow) = rules.startNumber.addingReportingOverflow(offset)
                guard index >= 0, !productOverflow, !sumOverflow else { return BatchRenamePlan(items: []) }
                let numStr = String(format: "%0*lld", digits, Int64(value))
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

            var draft = Draft(newBase: finalBase, newExt: finalExt)
            let fullNew = draft.name
            if sources.hasOverlap {
                draft.conflict = .overlappingSelection
            } else if fullNew.rangeOfCharacter(from: invalidSet) != nil {
                draft.conflict = .invalidCharacters(fullNew)
            } else if fullNew.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || fullNew == "." || fullNew == ".." {
                draft.conflict = .emptyName
            } else {
                let sensitive = sources.caseSensitivity[entry.parent] ?? false
                let key = normalizedKey(fullNew, caseSensitive: sensitive)
                if let previous = targets[entry.parent]?[key] {
                    draft.conflict = .duplicateTarget(fullNew)
                    if drafts[previous].conflict == nil {
                        drafts[previous].conflict = .duplicateTarget(fullNew)
                    }
                } else {
                    targets[entry.parent, default: [:]][key] = idx
                }
            }
            drafts.append(draft)
        }

        if checkExistingOnDisk {
            // 用目标索引查冲突，避免把目录内所有无关文件名再复制到集合。
            for (parent, indices) in targets {
                if Task.isCancelled { return BatchRenamePlan(items: []) }
                let selected = sources.selectedNames[parent] ?? []
                guard indices.keys.contains(where: { !selected.contains($0) }) else { continue }
                let sensitive = sources.caseSensitivity[parent] ?? false
                let names = (try? FileManager.default.contentsOfDirectory(atPath: parent)) ?? []
                for name in names {
                    if Task.isCancelled { return BatchRenamePlan(items: []) }
                    let key = normalizedKey(name, caseSensitive: sensitive)
                    if let index = indices[key], !selected.contains(key) {
                        drafts[index].conflict = .occupiedByUnselected(drafts[index].name)
                    }
                }
            }
        }

        return BatchRenamePlan(items: zip(sources.entries, drafts).map { entry, draft in
            BatchRenameItem(id: entry.url, sourceURL: entry.url, isDirectory: entry.split.isDirectory,
                            originalBase: entry.split.base, originalExt: entry.split.ext,
                            newBase: draft.newBase, newExt: draft.newExt, conflict: draft.conflict)
        })
    }

    static func normalizedKey(_ name: String, in folder: URL) -> String {
        normalizedKey(name, caseSensitive: isCaseSensitiveVolume(folder))
    }

    static func normalizedKey(_ name: String, caseSensitive: Bool) -> String {
        let canon = name.precomposedStringWithCanonicalMapping
        return caseSensitive ? canon : canon.lowercased().precomposedStringWithCanonicalMapping
    }

    /// APFS 默认不区分大小写；取不到卷信息时按不区分处理，宁可多报冲突也不自撞。
    static func isCaseSensitiveVolume(_ folder: URL) -> Bool {
        (try? folder.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]))?
            .volumeSupportsCaseSensitiveNames ?? false
    }
}
