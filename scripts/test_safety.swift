import Foundation

extension TestCore {
    static func testFileSafetyFixes() throws {
        try testNonrecursiveDelete()
        try testVerifiedCopiesAndMoves()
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

        let folder = try makeDir("cross-volume")
        let nested = folder.appendingPathComponent("read-only", isDirectory: true)
        try fm.createDirectory(at: nested, withIntermediateDirectories: false)
        let child = nested.appendingPathComponent("nested.txt")
        try write(child, "keep")
        let placed = destination.appendingPathComponent("folder")
        func moveDirectory() throws {
            _ = try FileOps.moveAcrossVolumes(folder, original: FileIdentity.read(folder), into: destination) { temporary in
                try FileOps.moveExclusive(from: temporary, to: placed)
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
        try moveDirectory()
        try check(FileIdentity.capture(folder) == nil, "完整发布后清理原件")
        try checkEqual(try read(placed.appendingPathComponent("read-only/nested.txt")), "keep")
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
            _ = try undo.undo().get()
            try checkEqual(try read(original), "keep")
        }

        // 仅核验模拟的访达返回路径，绝不调用访达。
        let numbered = parent.appendingPathComponent("file 3.txt")
        let expected = try FileIdentity.read(original)
        try fm.moveItem(at: original, to: numbered)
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
