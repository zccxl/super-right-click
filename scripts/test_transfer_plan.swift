import Foundation

extension TestCore {
    static func testTransferPlan() throws {
        try testPlannedNames()
        try testTransferChanges()
        try testTransferFolders()
        try testTransferNameKeys()
        try testLargeRename()
        try testLargeTransfer()
    }

    private static func testPlannedNames() throws {
        let fm = FileManager.default
        let from = try makeDir("plan-source")
        let other = try makeDir("plan-other")
        let folder = try makeDir("plan-target")
        let a = from.appendingPathComponent("report.txt")
        let b = other.appendingPathComponent("report.txt")
        let numbered = from.appendingPathComponent("report 3.txt")
        try write(a, "A")
        try write(b, "B")
        try write(numbered, "numbered")
        let file = try unwrap(FileSelection(a), "原件")
        let direct = TransferPlan.build([file], to: folder, mode: .move)
        try check(!direct.needsPreview && direct.rows[0].canExecute, "同卷无冲突直接执行")
        try checkEqual(direct.rows[0].destination?.lastPathComponent, "report.txt")
        let same = TransferPlan.build([file], to: from, mode: .move)
        try check(same.rows[0].alreadyThere && !same.rows[0].canExecute && same.rows[0].issue == nil, "原处移动")
        let duplicate = TransferPlan.build([file], to: from, mode: .copy)
        try check(duplicate.needsPreview && duplicate.rows[0].renamed, "原处复制要编号")
        try checkEqual(duplicate.rows[0].destination?.lastPathComponent, "report 2.txt")

        let occupied = folder.appendingPathComponent("report.txt")
        try write(occupied, "existing")
        try fm.createSymbolicLink(at: folder.appendingPathComponent("report 2.txt"),
                                  withDestinationURL: from.appendingPathComponent("missing"))
        let before = try FileIdentity.version(of: folder)
        let files = [numbered, a, b].compactMap(FileSelection.init)
        let plan = TransferPlan.build(files, to: folder, mode: .copy, expectedFolder: before.identity)
        try check(plan.needsPreview && plan.rows.allSatisfy(\.canExecute), "磁盘和本批次重名都可以保留两份")
        try checkEqual(plan.rows.map(\.file), files)
        try checkEqual(plan.rows.compactMap { $0.destination?.lastPathComponent },
                       ["report 3.txt", "report 4.txt", "report 5.txt"])
        try checkEqual(plan.rows.map(\.renamed), [false, true, true])
        try check(try FileIdentity.version(of: folder).unchangedContent(comparedTo: before), "预检不能修改目标")
        try checkEqual(try fm.contentsOfDirectory(atPath: folder.path).sorted(), ["report 2.txt", "report.txt"])

        // 即使原名重新空出，执行也只使用用户看到的编号。
        try fm.removeItem(at: occupied)
        let reserved = try unwrap(plan.rows[2].destination, "已确认的名字")
        var committed: [URL] = []
        guard case .done(let placed) = FileOps.transfer(b, into: folder, mode: .copy,
                                                         expected: files[2].identity, expectedFolder: plan.target,
                                                         plannedDestination: reserved, onCommit: { url, _, _ in
            committed.append(url)
        }) else { throw TestError(message: "按计划复制失败") }
        try checkEqual(placed.path, reserved.path)
        try checkEqual(try read(placed), "B")
        let conflict = try unwrap(plan.rows[1].destination, "将被占用的名字")
        try write(conflict, "external")
        let nested = folder.appendingPathComponent("nested", isDirectory: true)
        try fm.createDirectory(at: nested, withIntermediateDirectories: false)
        for invalid in [conflict, other.appendingPathComponent("outside"), nested.appendingPathComponent("inside")] {
            for mode in [FileOps.Mode.move, .copy] {
                let result = FileOps.transfer(a, into: folder, mode: mode, expected: file.identity,
                                              expectedFolder: plan.target, plannedDestination: invalid) { url, _, _ in
                    committed.append(url)
                }
                guard case .failed = result else { throw TestError(message: "改用了其他名字或目录") }
            }
        }
        try checkEqual(committed, [placed], "仅登记真正提交的落点")
        try checkEqual(try read(a), "A")
        try checkEqual(try read(conflict), "external")
        try checkEqual(try fm.contentsOfDirectory(atPath: folder.path).sorted(),
                       ["nested", "report 2.txt", "report 4.txt", "report 5.txt"])
        guard case .done(let moved) = FileOps.transfer(numbered, into: folder, mode: .move,
                                                       expected: files[0].identity, expectedFolder: plan.target,
                                                       plannedDestination: plan.rows[0].destination) else {
            throw TestError(message: "其他项落位后目标目录仍有效")
        }
        try checkEqual(try read(moved), "numbered")
        try check(FileIdentity.capture(numbered) == nil, "按计划移动")
    }

    private static func testTransferChanges() throws {
        let fm = FileManager.default
        let from = try makeDir("change-source")
        let folder = try makeDir("change-destination")
        let source = from.appendingPathComponent("draft")
        try write(source, "first")
        let file = try unwrap(FileSelection(source), "选取原件")
        let target = try FileIdentity.read(folder)
        let confirmed = FolderProbe.Status.Identity(volume: target.volume, inode: target.inode,
                                                    birthSec: Int(target.birthSec), birthNsec: Int(target.birthNsec))
        let plan = TransferPlan.build([file], to: folder, mode: .copy, confirmedFolder: confirmed)
        let destination = try unwrap(plan.rows[0].destination, "菜单确认的目标")
        try write(source, "edited in place")
        try check(try FileIdentity.read(source).sameFile(as: file.identity), "原地改写")
        let changed = TransferPlan.build([file], to: folder, mode: .copy)
        try check(changed.needsPreview && !changed.rows[0].canExecute, "选取后修改须重新确认")
        for mode in [FileOps.Mode.copy, .move] {
            guard case .failed = FileOps.transfer(source, into: folder, mode: mode, expected: file.identity,
                                                  expectedFolder: target, plannedDestination: destination) else {
                throw TestError(message: "预览后原地改写仍被执行")
            }
        }
        try fm.moveItem(at: source, to: from.appendingPathComponent("old"))
        let missing = TransferPlan.build([file], to: folder, mode: .move)
        try check(missing.needsPreview && missing.rows[0].issue?.isGone == true, "缺失源")
        try write(source, "replacement")
        let current = try unwrap(FileSelection(source), "替换件")
        let mixed = TransferPlan.build([file, current], to: folder, mode: .copy)
        try check(mixed.needsPreview && !mixed.rows[0].canExecute && mixed.rows[1].canExecute, "逐项核实身份")
        try check(!mixed.rows[1].renamed, "失效项不占名字")

        try fm.moveItem(at: folder, to: folder.appendingPathExtension("old"))
        let offline = TransferPlan.build([current], to: folder, mode: .move, expectedFolder: target)
        try check(offline.needsPreview && offline.rows[0].issue?.canRetryTransfer == true, "目标离线时可重试原件")
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        for stale in [TransferPlan.build([current], to: folder, mode: .move, expectedFolder: target),
                      TransferPlan.build([current], to: folder, mode: .copy, confirmedFolder: confirmed)] {
            try check(stale.needsPreview && stale.target == nil && !stale.rows[0].canExecute, "拒绝同名新目录")
        }
        guard case .failed = FileOps.transfer(source, into: folder, mode: .move, expected: current.identity,
                                              expectedFolder: target, plannedDestination: destination) else {
            throw TestError(message: "预览后目录被替换仍落位")
        }
        try checkEqual(try read(source), "replacement")
        try checkEqual(try fm.contentsOfDirectory(atPath: folder.path), [])
    }

    private static func testTransferFolders() throws {
        let fm = FileManager.default
        let parent = try makeDir("plan-parent")
        let folder = try makeDir("plan-folder")
        let tree = parent.appendingPathComponent("release.1", isDirectory: true)
        let inside = tree.appendingPathComponent("nested", isDirectory: true)
        try fm.createDirectory(at: inside, withIntermediateDirectories: true)
        let leaf = inside.appendingPathComponent("file")
        try write(leaf, "keep")
        let directory = try unwrap(FileSelection(tree), "目录")
        let item = try unwrap(FileSelection(leaf), "子文件")
        for mode in [FileOps.Mode.move, .copy] {
            for selection in [[directory, item], [item, directory]] {
                let overlap = TransferPlan.build(selection, to: folder, mode: mode)
                try check(overlap.needsPreview && overlap.rows.allSatisfy {
                    !$0.canExecute && $0.issue == .overlappingFiles
                }, "整批拦截重叠选区")
            }
            for target in [tree, inside] {
                let invalid = TransferPlan.build([directory], to: target, mode: mode)
                try check(invalid.needsPreview && !invalid.rows[0].canExecute, "目录不能包含自身")
            }
        }
        let copy = TransferPlan.build([directory], to: parent, mode: .copy)
        try checkEqual(copy.rows[0].destination?.lastPathComponent, "release.1 2")
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
        if FileOps.isReadOnly(folder) {
            let denied = TransferPlan.build([item], to: folder, mode: .copy)
            try check(denied.needsPreview && denied.rows[0].issue?.isWriteDenied == true, "目标只读")
        }
    }

    private static func testTransferNameKeys() throws {
        let target = try makeDir("name-keys")
        let files = try ["café.txt", "cafe\u{301}.txt", "CAFÉ.txt"].map { name -> FileSelection in
            let source = try makeDir("different-source").appendingPathComponent(name)
            try write(source, name)
            return try unwrap(FileSelection(source), "Unicode 原件")
        }
        let plan = TransferPlan.build(files, to: target, mode: .copy)
        let sensitive = BatchRenamePlan.isCaseSensitiveVolume(target)
        try checkEqual(plan.rows.compactMap { $0.destination?.lastPathComponent },
                       ["café.txt", "café 2.txt", sensitive ? "CAFÉ.txt" : "CAFÉ 3.txt"])
        let many = TransferPlan.build(Array(repeating: files[0], count: 512), to: target, mode: .copy)
        try checkEqual(many.rows.last?.destination?.lastPathComponent, "café 512.txt")
        try checkEqual(Set(many.rows.compactMap { $0.destination?.path }).count, 512)
    }

    /// 大选区会改为列目录、直接查名字和并行核对，结果须与逐项处理相同。
    private static func testLargeRename() throws {
        let source = try makeDir("large-rename")
        let urls = try (0..<600).map { index -> URL in
            let url = source.appendingPathComponent(index % 3 == 0 ? "图片 \(index).jpg" : "IMG_\(index).HEIC")
            try write(url, "\(index)")
            return url
        }
        let folder = source.appendingPathComponent("release.1", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        var rules = BatchRenameRules()
        rules.prefix = "交付_"
        rules.numberEnabled = true
        rules.digits = 4
        let plan = BatchRenamePlan.build(urls: urls + [folder, urls[0]], rules: rules)
        try checkEqual(plan.items.map(\.sourceURL), urls + [folder], "保持顺序并去掉重复选取")
        try check(plan.canExecute && plan.changedCount == 601, "大选区可以执行")
        try checkEqual(plan.items[3].newName, "交付_图片 3_0004.jpg")
        try checkEqual(plan.items[600].newName, "交付_release.1_0601", "文件夹没有扩展名")

        // 少量改名只查目标名，查到占用后仍按完整目录核对。
        var replace = BatchRenameRules()
        replace.affixEnabled = false
        replace.replaceEnabled = true
        replace.findText = "IMG_1"
        for (text, isOccupied) in [("IMG_2", true), ("新图", false), ("._IMG_1", false),
                                   ("img_2", !BatchRenamePlan.isCaseSensitiveVolume(source))] {
            replace.replaceText = text
            let item = try unwrap(BatchRenamePlan.build(urls: [urls[1]], rules: replace).items.first, "单项预览")
            try checkEqual(item.newName, text + ".HEIC")
            try checkEqual(item.conflict, isOccupied ? .occupiedByUnselected(item.newName) : nil, text)
        }
        replace.findText = "图片"
        replace.replaceText = "é/"
        try checkEqual(BatchRenamePlan.build(urls: urls, rules: replace).conflicts.count, 200, "逐项拦截无效名字")
        try check(!BatchRenamePlan.hasOverlappingSelection(urls + [folder]), "同一目录")
        try check(BatchRenamePlan.hasOverlappingSelection(urls + [folder, folder.appendingPathComponent("a")]), "大选区重叠")
    }

    private static func testLargeTransfer() throws {
        let fm = FileManager.default
        let source = try makeDir("large-transfer")
        let target = try makeDir("large-target")
        for index in 1...80 {
            try write(target.appendingPathComponent(FileOps.numberedName("report", "txt", index: index)), "existing")
        }
        var files = try (0..<300).map { index -> FileSelection in
            let folder = source.appendingPathComponent("\(index)", isDirectory: true)
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
            let url = folder.appendingPathComponent("report.txt")
            try write(url, "\(index)")
            return try unwrap(FileSelection(url), "同名原件")
        }
        try write(files[100].sourceURL, "edited later")
        try fm.removeItem(at: files[200].sourceURL)
        for mode in [FileOps.Mode.copy, .move] {
            let plan = TransferPlan.build(files, to: target, mode: mode)
            try checkEqual(plan.rows.map(\.file), files, "保持选取顺序")
            try checkEqual(plan.rows.indices.filter { !plan.rows[$0].canExecute }, [100, 200], "只拦截已变化的项目")
            try check(plan.rows[200].issue?.isGone == true && plan.rows[100].destination == nil, "失效原因")
            try checkEqual(plan.rows.compactMap { $0.destination?.lastPathComponent },
                           (81...378).map { "report \($0).txt" }, "跳过已占用的编号")
        }
        let folders = try (0..<300).map { index in
            try unwrap(FileSelection(source.appendingPathComponent("\(index)", isDirectory: true)), "目录")
        }
        let nested = source.appendingPathComponent("7/inside", isDirectory: true)
        try fm.createDirectory(at: nested, withIntermediateDirectories: false)
        files = try folders.map { try unwrap(FileSelection($0.sourceURL), "目录") }
        let into = TransferPlan.build(files, to: nested, mode: .move)
        try checkEqual(into.rows.indices.filter { !into.rows[$0].canExecute }, [7], "目录不能放进自身")
        try check(TransferPlan.build(files, to: source, mode: .move).rows.allSatisfy(\.alreadyThere), "原处移动")
    }
}
