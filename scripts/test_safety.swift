import Foundation

extension TestCore {
    static func testFileSafetyFixes() throws {
        try testNonrecursiveDelete()
        try testVerifiedCopiesAndMoves()
        try testCrossVolumeDirectory()
        try testDirectoryCopyChanges()
        try testCrossVolumeWrites()
        try testCrossVolumeRecovery()
        try testHardLinkRename()
        try testRestoreParentIdentity()
        try testUnavailableUndo()
        try testChangedProductsAndRecovery()
        try testOverlappingRenameAndNumbering()
    }

    private static func testNonrecursiveDelete() throws {
        let fm = FileManager.default
        let root = try makeDir("safe-delete")
        for name in ["folder", "Example.app"] {
            let folder = root.appendingPathComponent(name, isDirectory: true)
            let deep = folder.appendingPathComponent("deep", isDirectory: true)
            try fm.createDirectory(at: deep, withIntermediateDirectories: true)
            let original = try FileIdentity.read(folder)
            let late = deep.appendingPathComponent("late.txt")
            try write(late, "keep")
            do {
                try FileOps.removeForever(folder, expected: original)
                throw TestError(message: "不能彻底删除目录或包")
            } catch let problem as Problem {
                try checkEqual(problem, .cannotDeleteForever)
            }
            try checkEqual(try read(late), "keep")
            let link = root.appendingPathComponent(name + "-link")
            try fm.createSymbolicLink(at: link, withDestinationURL: folder)
            try FileOps.removeForever(link, expected: FileIdentity.read(link))
            try check(FileIdentity.capture(link) == nil, "只移除目录链接本身")
            try checkEqual(try read(late), "keep")
        }
    }

    private static func testVerifiedCopiesAndMoves() throws {
        let fm = FileManager.default
        let source = try makeDir("checked-source").appendingPathComponent("a.txt")
        let destination = try makeDir("checked-destination")
        try write(source, "chosen")
        let selected = try FileIdentity.read(source)
        guard case .done(let copy) = FileOps.transfer(source, into: destination, mode: .copy, expected: selected) else {
            throw TestError(message: "带选区身份的复制应成功")
        }
        try checkEqual(try read(copy), "chosen")
        try fm.moveItem(at: source, to: source.appendingPathExtension("old"))
        try write(source, "replacement")
        for mode in [FileOps.Mode.move, .copy] {
            guard case .failed(let problem) = FileOps.transfer(source, into: destination, mode: mode, expected: selected) else {
                throw TestError(message: "转移了同名替换件")
            }
            try check(!problem.canRetryTransfer, "替换件不能重新提交")
        }
        try checkEqual(try read(source), "replacement")
        try checkEqual(try fm.contentsOfDirectory(atPath: destination.path), ["a.txt"])

        // 使用同一临时卷，直接调用跨卷分支，在发布前后注入可重复的失败。
        let final = destination.appendingPathComponent("placed.txt")
        do {
            _ = try FileOps.moveAcrossVolumes(source, original: FileIdentity.read(source), into: destination) { _ in
                throw Problem.noPermission
            }
            throw TestError(message: "发布失败没有抛错")
        } catch let problem as Problem {
            try check(problem.canRetryTransfer, "发布前失败应能重试")
        }
        try checkEqual(try read(source), "replacement")
        try check(hiddenRenameTemps(in: destination).isEmpty, "发布前失败不留半截临时文件")
        do {
            _ = try FileOps.moveAcrossVolumes(source, original: FileIdentity.read(source), into: destination) { temporary in
                try FileOps.moveExclusive(from: temporary, to: final)
                try fm.moveItem(at: final, to: final.appendingPathExtension("saved"))
                try write(final, "occupied")
                return final
            }
            throw TestError(message: "目标换入后不应删除原件")
        } catch let problem as Problem {
            try check(problem.isPartialMove && !problem.canRetryTransfer, "已发布副本不能重复粘贴")
        }
        try checkEqual(try read(source), "replacement")
        try checkEqual(try read(final), "occupied")
        try checkEqual(try read(final.appendingPathExtension("saved")), "replacement")

        let savedAs = destination.appendingPathComponent("published.txt")
        do {
            _ = try FileOps.moveAcrossVolumes(source, original: FileIdentity.read(source), into: destination) { temporary in
                try FileOps.moveExclusive(from: temporary, to: savedAs)
                try write(source, "new save")
                return savedAs
            }
            throw TestError(message: "发布时重新保存到原路径应提示部分移动")
        } catch let problem as Problem {
            try check(problem.isPartialMove && !problem.canRetryTransfer, "保留新保存的文件，避免再次提交")
            let kept = try unwrap(problem.recoveryURL, "原名被占用应恢复到可见编号名")
            try checkEqual(kept.lastPathComponent, "a 2.txt")
            try checkEqual(try read(kept), "replacement")
        }
        try checkEqual(try read(source), "new save")
        try checkEqual(try read(savedAs), "replacement")
    }

    private static func testCrossVolumeDirectory() throws {
        let fm = FileManager.default
        let destination = try makeDir("cross-volume-destination")
        let folder = try makeDir("cross-volume")
        let nested = folder.appendingPathComponent("read-only", isDirectory: true)
        try fm.createDirectory(at: nested, withIntermediateDirectories: false)
        let child = nested.appendingPathComponent("nested.txt")
        try write(child, "keep")
        let placed = destination.appendingPathComponent("folder")
        let savedFolder = try makeDir("fake-recycle").appendingPathComponent("folder")
        func recycle(_ item: URL) throws -> URL? {
            try fm.moveItem(at: item, to: savedFolder)
            return savedFolder
        }
        func moveDirectory(editCopy: Bool = false) throws {
            _ = try FileOps.moveAcrossVolumes(folder, original: FileIdentity.read(folder), into: destination,
                                              recycle: recycle) { temporary in
                try FileOps.moveExclusive(from: temporary, to: placed)
                if editCopy { try write(placed.appendingPathComponent("read-only/nested.txt"), "edited") }
                return placed
            }
        }
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: nested.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: nested.path) }
        if FileOps.isReadOnly(nested) {
            try check((try? moveDirectory()) == nil, "只读子目录应在发布前终止")
            try check(FileIdentity.capture(placed) == nil, "源无法清理时尚未落盘")
            try checkEqual(try read(child), "keep")
        }
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: nested.path)
        do {
            try moveDirectory(editCopy: true)
            throw TestError(message: "目标子文件发布后有变化时应保留原目录")
        } catch let problem as Problem {
            try check(problem.isPartialMove && !problem.canRetryTransfer, "已发布目录不能重投")
            try checkEqual(problem.recoveryURL?.path, folder.path)
        }
        try checkEqual(try read(child), "keep")
        try checkEqual(try read(placed.appendingPathComponent("read-only/nested.txt")), "edited")
        try fm.moveItem(at: placed, to: placed.appendingPathExtension("edited"))
        let handle = try FileHandle(forWritingTo: child)
        defer { try? handle.close() }
        try moveDirectory()
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("+late".utf8))
        try handle.synchronize()
        try check(FileIdentity.capture(folder) == nil, "完整发布后移走原目录")
        try checkEqual(try read(savedFolder.appendingPathComponent("read-only/nested.txt")), "keep+late")
        try checkEqual(try read(placed.appendingPathComponent("read-only/nested.txt")), "keep")
    }

    private static func testDirectoryCopyChanges() throws {
        let fm = FileManager.default
        let tree = try makeDir("copy-tree")
        let target = try makeDir("copy-target")
        let first = tree.appendingPathComponent("a")
        let last = tree.appendingPathComponent("b")
        try write(first, "0")
        try write(last, "0")
        let original = try FileIdentity.version(of: tree)
        do {
            try FileOps.staged(in: target) { temporary in
                try FileOps.copyVerified(from: tree, to: temporary, original: original) { _, output in
                    // 源依次为 00、10、11。按复制顺序在两项之间写入，稳定复现混版 01。
                    try fm.createDirectory(at: output, withIntermediateDirectories: false)
                    try fm.copyItem(at: first, to: output.appendingPathComponent("a"))
                    try write(first, "1")
                    try write(last, "1")
                    try fm.copyItem(at: last, to: output.appendingPathComponent("b"))
                    try checkEqual(try read(output.appendingPathComponent("a")), "0")
                    try checkEqual(try read(output.appendingPathComponent("b")), "1")
                }
            }
            throw TestError(message: "混版目录通过了发布前检查")
        } catch is Problem {}
        try checkEqual(try FileIdentity.read(tree), original.identity, "原地写入子项未改变目录身份和修改时间")
        try checkEqual(try fm.contentsOfDirectory(atPath: target.path), [], "混版临时副本已清理")
        guard case .done(let copy) = FileOps.transfer(tree, into: target, mode: .copy) else {
            throw TestError(message: "稳定目录应能复制")
        }
        try checkEqual(try read(copy.appendingPathComponent("a")), "1")
        try checkEqual(try read(copy.appendingPathComponent("b")), "1")
    }

    private static func testCrossVolumeWrites() throws {
        let fm = FileManager.default
        for directory in [false, true] {
            let parent = try makeDir("open-source")
            let target = try makeDir("open-target")
            let source = parent.appendingPathComponent("draft", isDirectory: directory)
            if directory { try fm.createDirectory(at: source, withIntermediateDirectories: false) }
            let document = directory ? source.appendingPathComponent("child") : source
            let final = target.appendingPathComponent("draft")
            try write(document, "V1")
            let original = try FileIdentity.read(source)
            let handle = try FileHandle(forWritingTo: document)
            defer { try? handle.close() }
            do {
                _ = try FileOps.moveAcrossVolumes(source, original: original, into: target) { temporary in
                    try FileOps.moveExclusive(from: temporary, to: final)
                    try handle.seekToEnd()
                    try handle.write(contentsOf: Data("+saved".utf8))
                    try handle.synchronize()
                    return final
                }
                throw TestError(message: "移动漏检发布时通过旧句柄写入的内容")
            } catch let error as Problem {
                try check(error.isPartialMove && !error.canRetryTransfer, "已发布的移动不能重投")
                let kept = try unwrap(error.recoveryURL, "找回仍在写入的原件")
                try checkEqual(kept.path, source.path)
                try check(try FileIdentity.read(kept).sameFile(as: original), "恢复原件身份")
                try checkEqual(try read(directory ? kept.appendingPathComponent("child") : kept), "V1+saved")
                try checkEqual(try read(directory ? final.appendingPathComponent("child") : final), "V1")
            }
        }
    }

    private static func testCrossVolumeRecovery() throws {
        let fm = FileManager.default
        let parent = try makeDir("recover-source")
        let target = try makeDir("recover-target")
        let source = parent.appendingPathComponent("draft")
        let saved = try makeDir("recover-bin").appendingPathComponent("draft")
        try write(source, "V1")
        let original = try FileIdentity.read(source)
        func move(_ name: String, recycle: (URL) throws -> URL?) throws -> URL {
            let current = try FileIdentity.read(source)
            return try FileOps.moveAcrossVolumes(source, original: current, into: target, recycle: recycle) { temporary in
                let final = target.appendingPathComponent(name)
                try FileOps.moveExclusive(from: temporary, to: final)
                return final
            }.url
        }
        func expectPartial(_ name: String, recycle: (URL) throws -> URL?) throws {
            do {
                _ = try move(name, recycle: recycle)
                throw TestError(message: "无法安全回收原件时误报移动成功")
            } catch let error as Problem {
                try check(error.isPartialMove && !error.canRetryTransfer, "回收失败禁止重复粘贴")
                try checkEqual(error.recoveryURL?.path, source.path)
            }
            try checkEqual(try read(target.appendingPathComponent(name)), "V1")
        }
        try expectPartial("denied") { _ in throw Problem.noPermission }
        try expectPartial("missing") { _ in nil }
        try expectPartial("no-op") { isolated in isolated }
        try checkEqual(try read(source), "V1")

        // 回收时写入应从回收位置恢复。完成后继续写入也应能通过原 inode 找回。
        let handle = try FileHandle(forWritingTo: source)
        defer { try? handle.close() }
        try expectPartial("saving") { isolated in
            try fm.moveItem(at: isolated, to: saved)
            try handle.write(contentsOf: Data("V2-during".utf8))
            try handle.synchronize()
            return saved
        }
        try checkEqual(try read(source), "V2-during")
        try check(FileIdentity.capture(saved) == nil, "已恢复编辑中的原件")
        let result = try move("stable") { isolated in
            try fm.moveItem(at: isolated, to: saved)
            return saved
        }
        try handle.write(contentsOf: Data("+late".utf8))
        try handle.synchronize()
        try check(try FileIdentity.read(saved).sameFile(as: original), "保留可恢复的原 inode")
        try checkEqual(try read(saved), "V2-during+late", "复验后继续写入的内容仍可找回")
        try checkEqual(try read(result), "V2-during")
        try checkEqual(try fm.contentsOfDirectory(atPath: parent.path), [])
    }

    private static func testHardLinkRename() throws {
        let fm = FileManager.default
        let folder = try makeDir("rename-hard-link")
        let source = folder.appendingPathComponent("a.txt")
        let target = folder.appendingPathComponent("done-a.txt")
        try write(source, "original")
        let initial = try unwrap(FileSelection(source), "改名原件")
        let rules = BatchRenameRules(prefix: "done-")
        try fm.linkItem(at: source, to: target)
        let retry = BatchRenameExecuteRequest(requestID: "hardlink", files: [initial], rules: rules,
                                               retryTargets: [source.path: .init(index: 0, name: target.lastPathComponent)])
        let result = FileOps.executeBatchRename(retry.makePlan(), selection: retry.files)
        try check(result.succeeded.isEmpty && result.failed.count == 1, "重试不能把另一条硬链接当成原目录项")
        try checkEqual(try fm.contentsOfDirectory(atPath: folder.path).sorted(), ["a.txt", "done-a.txt"])
        let upper = folder.appendingPathComponent("A.txt")
        let changeCase = FileOps.executeRenamePairs([.init(source: source, destination: upper)])
        try checkEqual(changeCase.succeeded.count, 1, "存在其他硬链接时，原目录项仍可单独改大小写")
        try checkEqual(try fm.contentsOfDirectory(atPath: folder.path).sorted(), ["A.txt", "done-a.txt"])
        try check(try FileIdentity.read(target).sameFile(as: initial.identity), "另一条硬链接仍指向原件")

        do {
            try FileOps.withVerifiedItem(upper, expected: initial.identity) { _ in
                try fm.linkItem(at: target, to: upper)
                throw Problem.noPermission
            }
        } catch let error as Problem {
            try checkEqual(error.recoveryURL?.lastPathComponent, "A 2.txt", "回滚时同 inode 的占位项也不能覆盖")
        }
        try checkEqual(try fm.contentsOfDirectory(atPath: folder.path).sorted(), ["A 2.txt", "A.txt", "done-a.txt"])
    }

    private static func testRestoreParentIdentity() throws {
        let fm = FileManager.default
        let undo = UndoCenter()
        let parent = try makeDir("restore-parent")
        let stored = try makeDir("fake-recycle")
        let unrelated = try makeDir("unrelated")
        let original = parent.appendingPathComponent("file.txt")
        let moved = stored.appendingPathComponent("file 2.txt")
        let before = try FileIdentity.read(parent)
        let former = parent.appendingPathExtension("old")
        for trash in [false, true] {
            try write(original, "keep")
            let identity = try FileIdentity.read(original)
            try fm.moveItem(at: original, to: moved)
            try fm.moveItem(at: parent, to: former)
            try fm.createSymbolicLink(at: parent, withDestinationURL: unrelated)
            if trash {
                undo.record(.trash(items: [.init(source: original, trashedURL: moved, identity: identity,
                                                 parentIdentity: before)]))
            } else {
                undo.record(.transfer(verb: "移动", folder: stored, items: [
                    .init(source: original, destination: moved, identity: identity, parentIdentity: before)
                ]))
            }
            guard case .failure = undo.undo() else { throw TestError(message: "未拒绝链接改指") }
            try check(undo.hasUndo && FileIdentity.capture(original) == nil, "保留重试，禁止写入链接目标")
            try fm.removeItem(at: parent)
            try fm.createDirectory(at: parent, withIntermediateDirectories: false)
            guard case .failure = undo.undo() else { throw TestError(message: "误认同名新目录") }
            try check(undo.hasUndo && FileIdentity.capture(original) == nil, "保留重试，禁止写入新目录")
            try fm.removeItem(at: parent)
            try fm.moveItem(at: former, to: parent)
            try fm.linkItem(at: moved, to: original)
            guard case .failure = undo.undo() else { throw TestError(message: "误判另一条硬链接为已恢复") }
            try check(undo.hasUndo && FileIdentity.capture(moved) != nil, "硬链接冲突时保留原件和重试机会")
            try fm.removeItem(at: original)
            _ = try undo.undo().get()
            try checkEqual(try read(original), "keep")
            try check(FileIdentity.capture(moved) == nil, "重试后只留下恢复的目录项")
        }

        // 仅核验模拟的访达返回路径，绝不调用访达。
        let numbered = parent.appendingPathComponent("file 3.txt")
        let expected = try FileIdentity.read(original)
        try fm.moveItem(at: original, to: numbered)
        try fm.linkItem(at: numbered, to: original)
        let conflict = FinderBridge.finishRestore(numbered.path, to: original, expected: expected,
                                                  parentIdentity: before)
        try check(conflict?.recoveryURL?.path == numbered.path, "按访达实际落点识别硬链接冲突")
        try fm.removeItem(at: original)
        try check(FinderBridge.finishRestore(numbered.path, to: original, expected: expected,
                                             parentIdentity: before) == nil, "编号落点恢复原名")
        try checkEqual(try read(original), "keep")
    }

    private static func testUnavailableUndo() throws {
        let fm = FileManager.default
        let undo = UndoCenter()
        let source = try makeDir("unavailable-source").appendingPathComponent("a")
        let parent = try makeDir("unavailable")
        let item = parent.appendingPathComponent("b")
        try write(item, "safe")
        let snapshot = try FileSnapshot(item, expected: nil)
        let identity = snapshot.identity
        let transactions: [UndoCenter.Transaction] = [
            .products(kind: .copy, title: "复制", items: [.init(url: item, snapshot: snapshot)]),
            .batchRename(items: [.init(oldURL: source, newURL: item, identity: identity)]),
            .transfer(verb: "移动", folder: parent, items: [.init(source: source, destination: item, identity: identity)]),
            .trash(items: [.init(source: source, trashedURL: item, identity: identity)])
        ]
        undo.trashHandler = { _ in throw TestError(message: "无权访问时不应回收") }
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: parent.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: parent.path) }
        if FileIdentity.capture(item) == nil {
            for transaction in transactions {
                undo.record(transaction)
                guard case .failure = undo.undo() else { throw TestError(message: "权限失败误报成功") }
                try check(undo.hasUndo, "权限失败应保留撤销记录")
            }
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: parent.path)
            _ = try undo.undo().get()
            try checkEqual(try read(source), "safe")
            try fm.moveItem(at: source, to: item)
        }
        let offline = parent.appendingPathExtension("offline")
        undo.record(.transfer(verb: "移动", folder: parent, items: [
            .init(source: source, destination: item, identity: identity)
        ]))
        try fm.moveItem(at: parent, to: offline)
        guard case .failure = undo.undo() else { throw TestError(message: "父目录离线误报成功") }
        try check(undo.hasUndo, "父目录暂时离线可重试")
        try fm.moveItem(at: offline, to: parent)
        _ = try undo.undo().get()
        try checkEqual(try read(source), "safe")
    }

    private static func testChangedProductsAndRecovery() throws {
        let fm = FileManager.default
        let undo = UndoCenter()
        let root = try makeDir("product-retry")
        let stored = try makeDir("fake-recycle").appendingPathComponent("saved")
        let file = root.appendingPathComponent("edited")
        let date = Date(timeIntervalSince1970: 1_760_000_000)
        try write(file, "A1")
        try fm.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        let item = try FileSnapshot(file, expected: nil)
        let folder = try FileSnapshot(root, expected: nil)
        try write(file, "B2")
        try fm.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        let edited = try FileIdentity.read(file)
        try check(edited.sameFile(as: item.identity) && edited.mtimeSec == item.identity.mtimeSec
                  && edited.mtimeNsec == item.identity.mtimeNsec, "复现等长同时间改写")
        undo.trashHandler = { url in
            try fm.moveItem(at: url, to: stored)
            return stored
        }
        for product in [UndoCenter.ProductItem(url: file, snapshot: item), .init(url: root, snapshot: folder)] {
            undo.record(.products(kind: .copy, title: "复制", items: [product]))
            guard case .failure = undo.undo() else { throw TestError(message: "等长同时间改写仍被回收") }
            try checkEqual(try read(file), "B2")
        }

        let output = try FileOps.createFileNamed("new.txt", contents: Data("ours".utf8), in: root)
        let generated = try unwrap(output.undoItem, "新建快照")
        undo.record(.products(kind: .newFile, title: "新建", items: [generated]))
        let recycle = undo.trashHandler
        undo.trashHandler = { _ in
            try write(output.url, "occupant")
            throw Problem.noPermission
        }
        guard case .failure = undo.undo() else { throw TestError(message: "应触发回滚") }
        let recovered = root.appendingPathComponent("new 2.txt")
        try checkEqual(try read(recovered), "ours")
        undo.trashHandler = recycle
        _ = try undo.undo().get()
        try checkEqual(try read(output.url), "occupant")
        try checkEqual(try read(stored), "ours")
    }

    private static func testOverlappingRenameAndNumbering() throws {
        let root = try makeDir("overlap")
        let folder = root.appendingPathComponent("D")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let child = folder.appendingPathComponent("a.txt")
        try write(child, "unchanged")
        for urls in [[folder, child], [child, folder]] {
            let plan = BatchRenamePlan.build(urls: urls, rules: BatchRenameRules(prefix: "X-"))
            try check(!plan.canExecute && plan.conflicts.contains(.overlappingSelection), "预览拦截父子选区")
            let result = FileOps.executeBatchRename(plan, selection: urls.compactMap(FileSelection.init))
            try check(result.succeeded.isEmpty && result.failed.count == 2, "执行拦截父子选区")
            let direct = FileOps.executeRenamePairs(plan.items.map {
                .init(source: $0.sourceURL, destination: $0.destinationURL)
            })
            try check(direct.succeeded.isEmpty && direct.failed.count == 2, "映射执行也要拦截重叠")
            try checkEqual(try read(child), "unchanged")
        }
        var rules = BatchRenameRules(numberEnabled: true, startNumber: 5, step: 2)
        let retry = BatchRenamePlan.build(urls: [child], rules: rules, originalIndices: [child.path: 3])
        try checkEqual(retry.items.first?.newName, "a_11.txt", "失败项保留原始序号")
        rules.step = Int.max
        let overflow = BatchRenamePlan.build(urls: [child], rules: rules, originalIndices: [child.path: 2])
        try check(!overflow.canExecute, "编号溢出必须拒绝执行")
        let sumOverflow = BatchRenamePlan.build(urls: [child], rules: rules, originalIndices: [child.path: 1])
        try check(!sumOverflow.canExecute, "起始序号相加溢出必须拒绝执行")
    }
}
