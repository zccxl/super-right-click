import AppKit

/// 快捷面板的读取、等待、目录和预检规则。不联系真实访达，只用临时目录。
extension TestCore {
    static func testPanelFixes() throws {
        try testFinderReply()
        try testFinderAlias()
        try testFinderWaiting()
        try testWaitingKeys()
        try testPasteAndScope()
        try testPDFReadiness()
        try testImageQuality()
        try testRememberedFolders()
        try testFolderProbe()
        try testNewFileChoices()
    }

    // MARK: - 访达读取

    private static func reply(_ count: Int, _ items: [NSAppleEventDescriptor],
                              folder: NSAppleEventDescriptor = .null()) -> FinderContextReader.Reply {
        let list = NSAppleEventDescriptor.list()
        for (index, item) in items.enumerated() { list.insert(item, at: index + 1) }
        let reply = NSAppleEventDescriptor.list()
        for (index, item) in [NSAppleEventDescriptor(int32: Int32(count)), list, folder].enumerated() {
            reply.insert(item, at: index + 1)
        }
        return .items(reply)
    }

    private static func item(_ url: URL) -> NSAppleEventDescriptor { NSAppleEventDescriptor(fileURL: url) }

    private static func testFinderReply() throws {
        let dir = try makeDir("finder-reply")
        // 旧版用 U+001E 分隔路径，这个文件名会被拆成两项
        let odd = dir.appendingPathComponent("甲\u{1E}乙\n丙.txt")
        let package = dir.appendingPathComponent("示例.app", isDirectory: true)
        let folder = dir.appendingPathComponent("夹", isDirectory: true)
        try write(odd, "x")
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        func names(_ result: FinderContextReader.Result) -> [String] { result.selection.map(\.lastPathComponent) }
        let both = FinderContextReader.result(from: reply(2, [item(odd), item(folder)], folder: item(dir)))
        try check(both.failure == nil && !both.timedOut, "正常回复")
        try checkEqual(names(both), [odd.lastPathComponent, "夹"], "特殊文件名不拆分")
        try checkEqual(both.folder?.lastPathComponent, dir.lastPathComponent, "当前目录")
        try check(both.totalBytes == nil, "大小不拖住选区")

        func workingFolder(_ url: URL) throws -> String? {
            let result = FinderContextReader.result(from: reply(1, [item(url)]))
            return QuickPanelContext(generation: 1, isLoading: false, timedOut: false, selection: result.selection,
                                     folder: nil, totalBytes: nil, config: ConfigStore.makeDefault(), cutPaths: [],
                                     undoTitle: nil).workingFolder?.lastPathComponent
        }
        try checkEqual(try workingFolder(folder), "夹", "单选文件夹")
        try checkEqual(try workingFolder(package), dir.lastPathComponent, "应用包不当成文件夹")

        let blank = FinderContextReader.result(from: reply(0, []))
        try check(blank.failure == nil && blank.selection.isEmpty && blank.folder != nil, "空白处")
        let bad: [FinderContextReader.Reply] = [
            reply(3, [item(odd)]), reply(1, [NSAppleEventDescriptor(string: odd.path)]), reply(1, [.null()]),
            .items(.null()), .items(NSAppleEventDescriptor(string: odd.path)), .error(-600),
        ]
        for item in bad {
            let result = FinderContextReader.result(from: item)
            try check(result.failure == .unreadable && result.timedOut && result.selection.isEmpty, "异常回复整体作废")
        }
        try checkEqual(FinderContextReader.result(from: .error(-1743)).failure, .permissionDenied)
        try checkEqual(FinderContextReader.result(from: .error(-1712)).failure, .timedOut)
    }

    /// 真实访达返回的是别名（typeAlias）而不是文件网址，单独核对一次转换。
    private static func testFinderAlias() throws {
        let dir = try makeDir("finder-alias")
        let odd = dir.appendingPathComponent("甲\u{1E}乙\n丙.txt")
        try write(odd, "x")
        // 系统的别名转换随 AppleScript 载入，载入前试过一次并失败的进程不会再重试，所以先编译一段空脚本
        guard NSAppleScript(source: "return 1")?.compileAndReturnError(nil) == true,
              let file = item(odd).coerce(toDescriptorType: typeAlias),
              let folder = item(dir).coerce(toDescriptorType: typeAlias) else {
            print("SKIP  当前环境不能创建别名，未核对别名转换")
            return
        }
        try checkEqual(file.descriptorType, typeAlias)
        let result = FinderContextReader.result(from: reply(2, [file, folder], folder: folder))
        try check(result.failure == nil, "别名回复")
        try checkEqual(result.selection.map { $0.resolvingSymlinksInPath().path },
                       [odd, dir].map { $0.resolvingSymlinksInPath().path }, "别名还原成原路径")
        try checkEqual(result.folder?.resolvingSymlinksInPath().path, dir.resolvingSymlinksInPath().path, "别名目录")
    }

    private static func testFinderWaiting() throws {
        let file = try makeDir("finder-wait").appendingPathComponent("a.txt")
        try write(file, "x")
        let answer = reply(1, [item(file)])
        func reader(_ delay: TimeInterval) -> FinderContextReader {
            FinderContextReader { Thread.sleep(forTimeInterval: delay); return answer }
        }
        var results: [FinderContextReader.Result] = []
        let slow = reader(0.4)
        slow.read(timeoutMs: 150, limitMs: 3000) { results.append($0) }
        try check(waitForMain(timeout: 3) { !results.isEmpty }, "慢于 150 毫秒仍会等到结果")
        try check(results[0].failure == nil && results[0].selection.count == 1, "400 毫秒后读到选区")

        results = []
        let stuck = reader(0.3)
        stuck.read(limitMs: 60) { results.append($0) }
        try check(waitForMain(timeout: 1) { !results.isEmpty }, "到上限就结束")
        try checkEqual(results[0].failure, .timedOut)
        // 重试排在卡住的那次之后，仍能拿到自己的结果
        stuck.read(limitMs: 3000) { results.append($0) }
        try check(waitForMain(timeout: 3) { results.count == 2 }, "重试成功")
        try check(results[1].failure == nil, "迟到的旧结果不算数")

        var order: [String] = []
        let busy = reader(0.05)
        busy.read { _ in order.append("旧") }
        busy.read { _ in order.append("新") }
        try check(waitForMain(timeout: 2) { !order.isEmpty }, "新请求完成")
        busy.read { _ in order.append("已取消") }
        busy.cancel()
        _ = waitForMain(timeout: 0.2) { false }
        try checkEqual(order, ["新"], "被取代或取消的读取不回调")
    }

    // MARK: - 面板规则

    private static func panel(_ names: [String] = []) -> QuickPanelContext {
        let dir = URL(fileURLWithPath: "/test", isDirectory: true)
        return QuickPanelContext(generation: 1, isLoading: false, timedOut: false,
                                 selection: names.map { dir.appendingPathComponent($0, isDirectory: false) }, folder: dir,
                                 totalBytes: nil, config: ConfigStore.makeDefault(), cutPaths: [], undoTitle: nil)
    }

    private static func testWaitingKeys() throws {
        try checkEqual(QuickKey.allCases.filter(\.opensPreview), [.q, .w, .r, .s, .f, .g, .c], "等待时只能先按预览键")
        try checkEqual(QuickKey.allCases.filter(\.worksWithoutSelection), [.z, .b], "与选中项无关的键")
    }

    private static func testPasteAndScope() throws {
        var context = panel()
        try checkEqual(context.pasteState, .nothingCut)
        context.cutCount = 3
        try checkEqual(context.pasteState, .needsRecut, "没有编号不能粘贴")
        context.cutID = "cut"
        try checkEqual(context.pasteState, .ready(3))
        context.movableCutCount = 0
        try checkEqual(context.pasteState, .alreadyHere)
        context.movableCutCount = 2
        try checkEqual(context.pasteState, .ready(2))

        let mixed = panel(["b.HEIC", "1.pdf", "说明.txt", "a.jpg", "2.PDF"])
        try checkEqual(mixed.selectionKind, .other)
        try checkEqual(mixed.images.map(\.lastPathComponent), ["b.HEIC", "a.jpg"], "混选里的图片")
        try checkEqual(mixed.pdfs.map(\.lastPathComponent), ["1.pdf", "2.PDF"], "混选里的 PDF")
    }

    private static func testPDFReadiness() throws {
        func item(_ pages: Int, locked: Bool = false, checking: Bool = false) -> PDFItemInfo {
            PDFItemInfo(url: URL(fileURLWithPath: "/test/\(UUID().uuidString).pdf", isDirectory: false),
                        pageCount: pages, fileSize: 1, isLocked: locked, isChecking: checking)
        }
        let cases: [([PDFItemInfo], PDFMergeState)] = [
            ([item(2), item(3)], .ready(pages: 5)), ([item(2)], .tooFew),
            ([item(2), item(0, checking: true)], .checking), ([item(2), item(0), item(0)], .unreadable(2)),
            ([item(0), item(0, locked: true)], .locked(1)),
        ]
        for (items, expected) in cases {
            let state = PDFMergeState(items)
            try checkEqual(state, expected)
            try checkEqual(state.canMerge, expected == .ready(pages: 5), "只有全部可用才能合并")
        }

        let dir = try makeDir("pdf-ready")
        let good = dir.appendingPathComponent("好.pdf"), broken = dir.appendingPathComponent("坏.pdf")
        try makePDF(good, pageWidths: [200])
        try write(broken, "not a pdf")
        var infos: [PDFItemInfo] = []
        MediaOps.inspectPDFs([good, broken]) { infos = $0 }
        try check(waitForMain(timeout: 5) { !infos.isEmpty }, "PDF 检查完成")
        try checkEqual(PDFMergeState(infos), .unreadable(1), "损坏的 PDF 在合并前拦下")
    }

    private static func testImageQuality() throws {
        var last = LastUsedChoices()
        for preset in ImageProcessPreset.allCases {
            try checkEqual(last.quality(for: preset), ImageConvertRequest(preset: preset).quality, "与右键菜单一致")
        }
        last.imagePreset = .compressSmall
        try checkEqual(last.quality(for: .compressSmall), 0.58, "旧版共用的 0.85 不沿用")
        last.imageQuality = 0.4
        try checkEqual(last.quality(for: .compressSmall), 0.4, "沿用用户调过的质量")
        try checkEqual(last.quality(for: .compressStandard), 0.78, "不影响其他档位")
    }

    // MARK: - 目录

    private static func testRememberedFolders() throws {
        let a = FolderItem(id: "a", name: "甲", path: "/test/甲"), b = FolderItem(id: "b", name: "乙", path: "/test/乙")
        var config = ConfigStore.makeDefault()
        config.folders = [a, b]
        func remembered() -> RememberedFolder { config.rememberedFolder(forPath: config.lastChoices.moveFolderPath) }
        try checkEqual(remembered(), .unused)
        config.lastChoices.moveFolderPath = a.path
        config.lastChoices.openFolderPath = a.path
        config.lastChoices.copyFolderPath = b.path
        config.lastChoices.recentFolderPaths = [a.path, b.path, "/test/其他"]
        try checkEqual(remembered(), .ready(a))
        config.folders[0].isEnabled = false
        try check(remembered() != .ready(a) && config.folderItem(forPath: a.path) == nil, "停用后不再连按")
        config.folders[0].isEnabled = true

        var moved = config
        moved.folders[0].path = b.path + "2"
        moved.lastChoices.relocateFolder(from: a.path, to: b.path + "2")
        try checkEqual(moved.lastChoices.moveFolderPath, b.path + "2", "重定位后跟随新位置")
        try checkEqual(moved.lastChoices.copyFolderPath, b.path, "其他目录不变")
        try checkEqual(moved.lastChoices.recentFolderPaths, [b.path + "2", b.path, "/test/其他"])
        moved.lastChoices.relocateFolder(from: b.path + "2", to: b.path)
        try checkEqual(moved.lastChoices.recentFolderPaths, [b.path, "/test/其他"], "合并后不重复")

        config.folders.removeFirst()
        try checkEqual(remembered(), .removed, "移除后不拿别的目录顶替")
        config.lastChoices.forgetFolder(a.path)
        try checkEqual(remembered(), .unused)
        try check(config.lastChoices.openFolderPath == nil && config.lastChoices.copyFolderPath == b.path, "只清理移除的目录")
        let probe = FolderProbe { _ in FolderProbe.Status() }
        try check(!config.quickPanelFolderSlots(probe: probe).contains { $0.folder?.path == a.path }, "移除的目录不再出现在数字键")
    }

    private static func testFolderProbe() throws {
        let dir = try makeDir("probe"), file = dir.appendingPathComponent("文件")
        try write(file, "x")
        let probe = FolderProbe()
        func status(_ url: URL) throws -> FolderProbe.Status {
            var found: FolderProbe.Status?
            probe.refresh([url.path]) { _, status in found = status }
            try check(waitForMain(timeout: 2) { found != nil }, "目录查询完成")
            return try unwrap(found, "目录状态")
        }
        try check(probe.status(dir.path) == nil, "没查过时不下结论")
        let first = try status(dir)
        try check(!first.isMissing && probe.status(dir.path) == first, "目录可用")
        try check(try status(file).isMissing, "普通文件不算目录")
        try FileManager.default.moveItem(at: dir, to: dir.appendingPathExtension("old"))
        try check(try status(dir).isMissing, "目录消失")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let second = try status(dir)
        try check(!second.isMissing && second != first, "同名重建能认出来")

        // 一个磁盘卡住时，其他磁盘照常返回，重复查询也不会叠加
        let gate = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var stuckReads = 0
        let slow = FolderProbe { path in
            if path.hasPrefix("/Volumes/卡住/") {
                lock.lock(); stuckReads += 1; lock.unlock()
                gate.wait()
            }
            return FolderProbe.Status()
        }
        var done: [String] = []
        slow.refresh(["/Volumes/卡住/a", "/Volumes/正常/b"]) { path, _ in done.append(path) }
        try check(waitForMain(timeout: 2) { done == ["/Volumes/正常/b"] }, "不受卡住的磁盘影响")
        slow.refresh(["/Volumes/卡住/a"]) { path, _ in done.append(path) }
        gate.signal()
        try check(waitForMain(timeout: 2) { done.count == 3 }, "两次查询都收到结果")
        try checkEqual(stuckReads, 1, "正在查时不重复访问磁盘")
    }

    private static func testNewFileChoices() throws {
        func template(_ ext: String, _ name: String, on: Bool = true) -> TemplateItem {
            TemplateItem(id: name, name: name, baseName: name, ext: ext, symbol: "doc", kind: .suffix, isEnabled: on)
        }
        var config = ConfigStore.makeDefault()
        config.templates = [template("md", "停用", on: false), template(".MD", "笔记"), template("md", "重复")]
            + (0..<10).map { template("e\($0)", "模板\($0)") }
        try checkEqual(config.newFileChoices.map(\.ext), ["md"] + (0..<10).map { "e\($0)" }, "启用的模板一个不少")
        try checkEqual(config.newFileChoices[0].baseName, "笔记", "跳过停用的模板")
        for index in config.templates.indices { config.templates[index].isEnabled = false }
        try check(config.newFileChoices.isEmpty, "全部停用后不冒出内置模板")
    }
}
