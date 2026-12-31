import AppKit
import CoreGraphics
import ImageIO
import PDFKit
import UniformTypeIdentifiers

// make test 使用临时目录。make test-integration 还会把一个测试文件移入系统废纸篓并恢复。
@main
enum TestCore {
    struct TestError: Error, CustomStringConvertible {
        let message: String
        var description: String { message }
    }

    static var failures: [String] = []
    static var passed = 0
    static var tempRoot: URL!
    static var testTrash: URL!

    static func main() {
        run("操作提示过滤、主动查询和旧配置", testOperationFeedback)
        run("界面语言切换、设置兼容与访达同步", testLanguageSwitch)
        if CommandLine.arguments.contains("--test-english") {
            run("English UI and existing settings", testEnglish)
            exit(failures.isEmpty ? 0 : 1)
        }
        runTests()
        exit(failures.isEmpty ? 0 : 1)
    }

    static func testOperationFeedback() throws {
        let decoder = JSONDecoder()
        for json in ["{}", #"{"operationFeedback":"future"}"#, #"{"operationFeedback":false}"#] {
            let saved = try decoder.decode(AppConfig.self, from: Data(json.utf8))
            try checkEqual(saved.operationFeedback, .all)
        }
        var config = ConfigStore.makeDefault()
        let normal: [Notice] = [
            Notice(kind: .success, title: "已复制", onUndo: { _ in }),
            Notice(kind: .info, title: "已跳过"),
            Notice(kind: .working, title: "处理中", progress: 0.4, jobID: 1),
        ]
        let issues: [Notice] = [
            Notice(kind: .attention, title: "请重新选择"),
            Notice.failure("移动", done: 1, [("文件", .noPermission)]),
        ]
        for mode in [OperationFeedback.all, .issuesOnly, .off] {
            config.operationFeedback = mode
            let data = try JSONEncoder().encode(config)
            let saved = try decoder.decode(AppConfig.self, from: data)
            try checkEqual(saved.operationFeedback, mode)
            for notice in normal { try checkEqual(notice.shouldShow(in: mode), mode == .all) }
            for notice in issues { try checkEqual(notice.shouldShow(in: mode), mode != .off) }
            for kind in [Notice.Kind.info, .success, .failure] {
                let result = Notice(kind: kind, title: "查询结果", isQueryResult: true)
                try check(result.shouldShow(in: mode), "保留主动查询结果")
            }
        }
    }

    static func testLanguageSwitch() throws {
        let systemChinese = L10n.isChinese
        defer { L10n.apply(.system) }
        let decoder = JSONDecoder()
        for json in ["{}", #"{"language":"unknown"}"#, #"{"language":12}"#] {
            let legacy = try decoder.decode(AppConfig.self, from: Data(json.utf8))
            try checkEqual(legacy.language, .system)
        }

        var config = ConfigStore.makeDefault()
        config.templates[0].baseName = "我的笔记 %@"
        config.templates[0].initialContent = "只留在主程序的模板正文"
        config.templates[0].customPath = "/test/original"
        config.folders = [FolderItem(id: "folder.Downloads", name: "下载", path: "/test/Downloads"),
                          FolderItem(id: "custom", name: "下载", path: "/test/下载")]
        for language in [AppLanguage.english, .simplifiedChinese, .english, .system] {
            let chinese = language == .system ? systemChinese : language == .simplifiedChinese
            config.language = language
            config.localizeDefaults()
            let saved = try JSONEncoder().encode(config)
            let loaded = try decoder.decode(AppConfig.self, from: saved)
            try checkEqual(loaded, config)
            try checkEqual(loaded.templates[0].name, chinese ? "文本文档" : "Text File")
            try checkEqual(loaded.templates[0].baseName, "我的笔记 %@")
            try checkEqual(loaded.openInApps.first?.name, chinese ? "终端" : "Terminal")
            try checkEqual(loaded.folders.map(\.name), [chinese ? "下载" : "Downloads", "下载"])

            // 扩展可能在另一种语言下解码主程序响应，第一次构造菜单就要用新语言。
            L10n.apply(chinese ? .english : .simplifiedChinese)
            let outgoing = loaded.finderConfig
            try checkEqual(outgoing.language, chinese ? .simplifiedChinese : .english)
            try check(outgoing.templates[0].initialContent == nil && outgoing.templates[0].customPath == nil,
                      "访达菜单不需要正文或模板路径")
            try checkEqual(loaded.templates[0].initialContent, "只留在主程序的模板正文")
            let revision = UUID()
            let response = try JSONEncoder().encode(ChannelResponse(op: .sync, config: outgoing, configRevision: revision))
            let received = try decoder.decode(ChannelResponse.self, from: response)
            try checkEqual(received.config, outgoing)
            try checkEqual(received.configRevision, revision)
            try checkEqual(L10n.isChinese, !chinese)
            L10n.apply(received.config?.language ?? .system)
            try checkEqual(MenuCatalog.name(of: "delivery"), chinese ? "交付清单" : "Delivery Checklist")
            try checkEqual(Problem.noPermission.reason, chinese ? "没有权限" : "Permission denied")
            try checkEqual(L10n.text("跟随系统"), chinese ? "跟随系统" : "System Default")
        }
    }

    static func testEnglish() throws {
        try checkEqual(L10n.text("检查更新…"), "Check for Updates…")
        try checkEqual(DeliveryViewState().fileName, "Submission.pdf")
        try checkEqual(MenuCatalog.name(of: "delivery"), "Delivery Checklist")
        try checkEqual(L10n.text("发现新版本 %@", "3.2.0"), "Version 3.2.0 is available")
        try check(!L10n.isChinese && L10n.text("复制路径") == "Copy Path", "English resources missing")
        var saved = ConfigStore.makeDefault()
        saved.templates = ConfigStore.templateDefaults
        saved.templates[0].baseName = "我的笔记 %1$@"
        saved.folders = [
            FolderItem(id: "folder.Downloads", name: "下载", path: "/test/Downloads"),
            FolderItem(id: "custom", name: "下载", path: "/test/下载"),
        ]
        let data = try JSONEncoder().encode(saved)
        let config = try JSONDecoder().decode(AppConfig.self, from: data)
        try check(config.templates[0].title == "Text File", "Localize the built-in display name")
        try check(config.templates[0].baseName == "我的笔记 %1$@", "Keep custom base names")
        try check(config.folders[0].name == "Downloads" && config.folders[1].name == "下载", "Folder IDs")
        try check(config.folders[1].path == "/test/下载", "Keep paths verbatim")
        let problem = Problem.cannotWrite(URL(fileURLWithPath: "/tmp/报告 %@"))
        try check(problem.isWriteDenied && problem.reason == "No write access to “报告 %@”", "Permission errors")
        try check(L10n.text("「%@」没能%@", "x", "Copy") == "Copy failed for “x”", "Positional arguments")
    }

    static func testUpdates() throws {
        let data = Data(#"{"tag_name":"v3.10.0","body":"New features","draft":false,"prerelease":false}"#.utf8)
        var release = try JSONDecoder().decode(UpdateRelease.self, from: data)
        try check(try release.isNewer(than: "3.9.99"), "逐段比较版本号")
        try checkEqual(release.page.absoluteString, "https://github.com/zccxl/super-right-click/releases/tag/v3.10.0")
        try checkEqual(release.body, "New features")
        try checkEqual(try release.isNewer(than: "3.10.0"), false)
        try checkEqual(try release.isNewer(than: "4.0.0"), false)
        for tag in ["v3.1.2-beta.1", "3.1", "3.01.2", "v3.1.2/other", "3..2", "3.1.-1", "v4.0.0+test"] {
            release = UpdateRelease(tagName: tag, body: nil, draft: false, prerelease: false)
            try check((try? release.isNewer(than: "3.1.1")) == nil, "拒绝无效版本 " + tag)
        }
        for draft in [true, false] {
            release = UpdateRelease(tagName: "4.0.0", body: nil, draft: draft, prerelease: !draft)
            try check((try? release.isNewer(than: "3.1.1")) == nil, "拒绝草稿和预发布")
        }
        let now = Date()
        try checkEqual(UpdateRelease.nextCheck(after: nil, now: now), now)
        try checkEqual(UpdateRelease.nextCheck(after: now.addingTimeInterval(-1), now: now),
                       now.addingTimeInterval(86399))
        try checkEqual(UpdateRelease.nextCheck(after: now.addingTimeInterval(-86400), now: now), now)
        try checkEqual(UpdateRelease.nextCheck(after: now.addingTimeInterval(3600), now: now), now)
    }

    static func runTests() {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("src-core-tests-\(UUID().uuidString)", isDirectory: true)
        testTrash = tempRoot.appendingPathComponent("test-trash", isDirectory: true)
        defer {
            UndoCenter.shared.clear()
            try? FileManager.default.removeItem(at: tempRoot)
        }
        do {
            try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: testTrash, withIntermediateDirectories: true)
        } catch {
            print("无法创建测试临时目录：\(error)")
            failures.append("无法创建临时目录")
            return
        }
        FinderBridge.revealEnabled = false
        UndoCenter.shared.trashHandler = { url in
            let destination = testTrash.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: destination)
            return destination
        }

        run("配置向后兼容（2.1.0 → v3）", testConfigBackwardCompatibility)
        run("正式版更新、下载地址与检查间隔", testUpdates)
        run("中文界面与英文配置", {
            try check(L10n.isChinese && L10n.text("复制路径") == "复制路径", "中文界面")
            let saved = FolderItem(id: "folder.Desktop", name: "Desktop", path: "/test/Desktop")
            let data = try JSONEncoder().encode(saved)
            let folder = try JSONDecoder().decode(FolderItem.self, from: data)
            try check(folder.name == "桌面" && folder.path == saved.path, "保留路径，只转换内置名称")
        })
        run("路径格式化（4 种格式）", testPathFormatting)
        run("批量改名规划（规则/冲突/拓扑）", testBatchRenamePlanning)
        run("批量改名真实文件系统（链/环/回滚）", testBatchRenameExecution)
        run("UndoCenter 真实文件闭环", testUndoCenter)
        run("MediaOps 图片转换/压缩/估算", testMediaImages)
        run("MediaOps PDF 检查/合并/异常", testMediaPDFs)
        run("新建指定文件名", testCreateFileNamed)
        run("删除、剪切、改名拒绝同名替换件", testSelectionIdentity)
        run("ZIP 目录跨块读取、密码和中文编码", testZipDirectory)
        run("目录复制与解压的深层修改保护", testDirectoryUndo)
        run("旧撤销入口与访达真实落点", testUndoTokenAndFinderResult)
        run("批量转图的撤销快照与低质量压缩", testImageRegression)
        run("混合选区与停用目录", testPanelSelection)
        run("访达回复、等待按键、慢目录与面板预检", testPanelFixes)
        run("访达菜单选区、目标目录和动作回收", testMenuSelection)
        run("目录删除、身份核验与撤销恢复", testFileSafetyFixes)
        run("剪切批次、选区与小体积同步", testActionState)
        run("搬运预览、冲突与独占落位", testTransferPlan)
        run("多帧图片、预估、PDF 与改名重试", testMediaFixes)
        run("交付清单预检、缺件与换件", testDeliveryReview)
        run("交付清单混排、体积与独占导出", testDeliveryExport)
        run("跨目录补件、两版导出、撤销和编辑保护", testDeliveryFlow)
        run("分件隐私预检与预算", testSplitPrivacy)
        run("分件隔离、附件与原子发布", testSplitExport)
        run("跨版复用、内部限制和按需换版", testSplitReview)
        if CommandLine.arguments.contains("--include-system-trash") {
            run("系统废纸篓移回", testSystemTrash)
        }

        print("\n===== 测试汇总 =====")
        print("通过: \(passed) 项，失败: \(failures.count) 项")
        for failure in failures { print("FAIL: \(failure)") }
    }

    // MARK: - 测试框架

    static func run(_ name: String, _ body: () throws -> Void) {
        do {
            try body()
            passed += 1
            print("PASS  \(name)")
        } catch {
            failures.append("\(name): \(error)")
            print("FAIL  \(name): \(error)")
        }
    }

    static func check(_ condition: Bool, _ message: String, line: UInt = #line) throws {
        if !condition { throw TestError(message: "\(message)（第 \(line) 行）") }
    }

    static func checkEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String = "",
                                         line: UInt = #line) throws {
        if actual != expected {
            throw TestError(message: "\(message) 期望 \(expected)，实际 \(actual)（第 \(line) 行）")
        }
    }

    static func checkContains(_ text: String, _ needle: String, _ message: String = "",
                              line: UInt = #line) throws {
        if !text.contains(needle) {
            throw TestError(message: "\(message) 「\(text)」不包含「\(needle)」（第 \(line) 行）")
        }
    }

    static func makeDir(_ name: String) throws -> URL {
        let url = tempRoot.appendingPathComponent("\(name)-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func write(_ url: URL, _ text: String) throws {
        try Data(text.utf8).write(to: url)
    }

    static func read(_ url: URL) throws -> String {
        String(decoding: try Data(contentsOf: url), as: UTF8.self)
    }

    static func hiddenRenameTemps(in folder: URL) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { $0.hasPrefix(".超右改名临时-") || $0.hasPrefix(".超右临时-") }
    }

    static func waitForMain(timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        return condition()
    }

    // MARK: - 1. 配置向后兼容

    static func testConfigBackwardCompatibility() throws {
        let legacy = """
        {
          "templates": [
            {
              "id": "tpl.txt",
              "name": "文本文档",
              "baseName": "新建文本文档",
              "ext": "txt",
              "symbol": "doc.plaintext",
              "kind": "builtin",
              "builtinKey": "txt",
              "isEnabled": true
            }
          ],
          "openInApps": [
            {
              "id": "terminal",
              "name": "终端",
              "symbol": "terminal",
              "bundleID": "com.apple.Terminal",
              "launchMode": "openPath",
              "category": "terminal",
              "isEnabled": true
            }
          ],
          "folders": [
            { "id": "folder.Desktop", "name": "桌面", "path": "/Users/test/Desktop", "isEnabled": true }
          ],
          "modules": { "newFile": true, "openTerminal": false },
          "autoOpenNewFile": false,
          "autoRenameNewFile": false,
          "moduleOrder": ["newFile", "openTerminal", "batchRename"]
        }
        """
        let data = Data(legacy.utf8)
        let losses = DecodeLosses()
        let decoder = JSONDecoder()
        decoder.userInfo[DecodeLosses.key] = losses
        let config = try decoder.decode(AppConfig.self, from: data)

        try checkEqual(losses.count, 0, "旧配置不应有解码损失")
        try checkEqual(config.templates.count, 1, "旧模板保留")
        try checkEqual(config.templates[0].id, "tpl.txt", "旧模板 id")
        try checkEqual(config.openInApps.count, 1, "旧打开方式保留")
        try checkEqual(config.openInApps[0].bundleID, "com.apple.Terminal", "旧打开方式 bundleID")
        try checkEqual(config.folders.count, 1, "旧目录保留")
        try checkEqual(config.folders[0].path, "/Users/test/Desktop", "旧目录路径")
        try checkEqual(config.modules.newFile, true, "旧模块开关保留")
        try checkEqual(config.modules.openTerminal, false, "旧模块关闭状态保留")
        try checkEqual(config.modules.batchRename, true, "缺失模块获得默认 true")
        try checkEqual(config.autoOpenNewFile, false, "旧自动打开开关保留")
        try checkEqual(config.autoRenameNewFile, false, "旧自动改名开关保留")
        try checkEqual(Array(config.moduleOrder.prefix(3)), ["newFile", "openTerminal", "batchRename"],
                       "旧菜单顺序保留并补齐")

        try checkEqual(config.quickPanelHotKey, .defaultQuickPanel, "v3 热键默认值")
        try checkEqual(config.quickPanelEnabled, true, "v3 快捷面板开关默认值")
        try checkEqual(config.primaryTerminalID, nil, "v3 主力终端默认 nil")
        try checkEqual(config.primaryEditorID, nil, "v3 主力编辑器默认 nil")
        try checkEqual(config.lastChoices, LastUsedChoices(), "v3 连按记忆默认值")

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let saved = try encoder.encode(config)
        let object = try JSONSerialization.jsonObject(with: saved) as? [String: Any]
        try check(object != nil, "保存后的 JSON 可解析")
        for key in ["templates", "openInApps", "folders", "modules", "autoOpenNewFile",
                    "autoRenameNewFile", "moduleOrder"] {
            try check(object?[key] != nil, "保存后旧字段 \(key) 仍在")
        }
        for key in ["quickPanelHotKey", "quickPanelEnabled", "lastChoices"] {
            try check(object?[key] != nil, "保存后新字段 \(key) 存在")
        }
        try checkEqual(object?["autoOpenNewFile"] as? Bool, false, "保存后旧开关值不变")
        let folders = object?["folders"] as? [[String: Any]]
        try checkEqual(folders?.first?["path"] as? String, "/Users/test/Desktop", "保存后旧目录路径不变")

        let roundTrip = try JSONDecoder().decode(AppConfig.self, from: saved)
        try checkEqual(roundTrip, config, "保存再读回配置一致")
    }

    // MARK: - 2. 路径格式化

    static func testPathFormatting() throws {
        try checkEqual(PathCopyFormat.allCases.count, 4, "4 种路径格式")
        let home = FileManager.default.homeDirectoryForCurrentUser
        let file = home.appendingPathComponent("Desktop/第1.2节 接口说明 (终版).md")

        try checkEqual(PathCopyFormat.absolute.format(file), file.path, "完整路径")
        try checkEqual(PathCopyFormat.tilde.format(file), "~/Desktop/第1.2节 接口说明 (终版).md", "~ 简写")
        try checkEqual(PathCopyFormat.shell.format(file),
                       "~/Desktop/第1.2节\\ 接口说明\\ \\(终版\\).md", "终端转义")
        let encoded = file.absoluteString
            .replacingOccurrences(of: "(", with: "%28")
            .replacingOccurrences(of: ")", with: "%29")
        try checkEqual(PathCopyFormat.markdown.format(file),
                       "[第1.2节 接口说明 (终版).md](\(encoded))", "Markdown 链接")

        let outside = URL(fileURLWithPath: "/tmp/超右 测试 (1)/a$b.txt")
        try checkEqual(PathCopyFormat.absolute.format(outside), outside.path, "非 home 完整路径")
        try checkEqual(PathCopyFormat.tilde.format(outside), outside.path, "非 home 不用 ~")
        try checkEqual(PathCopyFormat.shell.format(outside),
                       "/tmp/超右\\ 测试\\ \\(1\\)/a\\$b.txt", "非 home 终端转义")
        let markdown = PathCopyFormat.markdown.format(outside)
        try checkContains(markdown, "[a$b.txt](file:///tmp/", "Markdown 文件名与链接")
        try checkContains(markdown, "%28", "Markdown 转义左括号")
        try checkContains(markdown, "%29", "Markdown 转义右括号")

        try checkEqual(PathCopyFormat.tilde.format(home), "~", "home 本身 ~")
        try checkEqual(PathCopyFormat.shell.format(home), "~", "home 本身终端不转义 ~")
    }

    // MARK: - 3. 批量改名规划

    static func testBatchRenamePlanning() throws {
        let dir = try makeDir("rename-plan")
        let img1 = dir.appendingPathComponent("IMG_4081.HEIC")
        let img2 = dir.appendingPathComponent("IMG_4082.HEIC")
        let doc = dir.appendingPathComponent("第1.2节 接口说明.md")
        try write(img1, "1")
        try write(img2, "2")
        try write(doc, "doc")

        var rules = BatchRenameRules()
        rules.replaceEnabled = true
        rules.findText = "IMG"
        rules.replaceText = "照片"
        rules.affixEnabled = true
        rules.prefix = "交付_"
        rules.suffix = "_终版"
        rules.numberEnabled = true
        rules.startNumber = 1
        rules.digits = 2
        rules.step = 1
        rules.separator = "_"
        rules.numberPosition = .suffix
        rules.keepExtension = true

        let plan = BatchRenamePlan.build(urls: [img1, img2, doc], rules: rules, checkExistingOnDisk: true)
        try checkEqual(plan.items.count, 3, "3 项")
        try checkEqual(plan.items[0].newName, "交付_照片_4081_终版_01.HEIC", "替换+前后缀+编号")
        try checkEqual(plan.items[1].newName, "交付_照片_4082_终版_02.HEIC", "编号递增")
        try checkEqual(plan.items[2].originalBase, "第1.2节 接口说明", "不误切扩展名")
        try checkEqual(plan.items[2].originalExt, "md", "扩展名单独保留")
        try checkEqual(plan.items[2].newName, "交付_第1.2节 接口说明_终版_03.md", "文档改名")
        try checkEqual(plan.changedCount, 3, "3 项变化")
        try check(plan.canExecute, "方案可执行")

        // 复用预览选区时，源顺序固定，目录内新增和移除的占位文件都要即时反映。
        let sources = BatchRenamePlan.Sources(urls: [img1, img2, img1, doc])
        try checkEqual(BatchRenamePlan.build(sources: sources, rules: rules), plan)
        let occupied = plan.items[1].destinationURL
        try write(occupied, "another file")
        let blocked = BatchRenamePlan.build(sources: sources, rules: rules)
        try checkEqual(blocked.items[1].conflict, .occupiedByUnselected(occupied.lastPathComponent))
        try check(!blocked.canExecute, "预览后出现重名应阻止提交")
        try FileManager.default.removeItem(at: occupied)
        try checkEqual(BatchRenamePlan.build(sources: sources, rules: rules), plan)

        let split = BatchRenamePlan.splitFileName(for: URL(fileURLWithPath: "/tmp/第1.2节 接口说明.md"))
        try checkEqual(split.base, "第1.2节 接口说明", "splitFileName 主名")
        try checkEqual(split.ext, "md", "splitFileName 扩展名")

        let folder = try makeDir("资料.2026")
        let folderSplit = BatchRenamePlan.splitFileName(for: folder)
        try checkEqual(folderSplit.base, folder.lastPathComponent, "文件夹不拆扩展名")
        try checkEqual(folderSplit.ext, "", "文件夹扩展名为空")

        var noKeepRules = BatchRenameRules()
        noKeepRules.keepExtension = false
        noKeepRules.affixEnabled = true
        noKeepRules.prefix = "定稿_"
        let noKeepPlan = BatchRenamePlan.build(urls: [doc], rules: noKeepRules, checkExistingOnDisk: false)
        try checkEqual(noKeepPlan.items[0].newName, "定稿_第1.2节 接口说明.md",
                       "不保留扩展名时仍只拆最后扩展名")

        // 多目录同名文件互不冲突
        let multi1 = try makeDir("rename-multi-1")
        let multi2 = try makeDir("rename-multi-2")
        let multiFile1 = multi1.appendingPathComponent("a.txt")
        let multiFile2 = multi2.appendingPathComponent("a.txt")
        try write(multiFile1, "1")
        try write(multiFile2, "2")
        var multiRules = BatchRenameRules()
        multiRules.affixEnabled = true
        multiRules.prefix = "x_"
        let multiPlan = BatchRenamePlan.build(urls: [multiFile1, multiFile2], rules: multiRules,
                                              checkExistingOnDisk: true)
        try check(multiPlan.canExecute, "多目录同名不冲突")
        try checkEqual(multiPlan.items.map(\.newName), ["x_a.txt", "x_a.txt"], "多目录各自改名")

        var badRules = BatchRenameRules()
        badRules.affixEnabled = true
        badRules.prefix = "a/b"
        let badPlan = BatchRenamePlan.build(urls: [img1], rules: badRules, checkExistingOnDisk: false)
        try check(badPlan.hasErrors, "斜杠应报错")
        try checkEqual(badPlan.firstErrorMessage, "文件名不能包含 / 或 :", "斜杠错误文案")
        try check(badPlan.conflicts.contains { if case .invalidCharacters = $0 { return true }; return false },
                  "冲突类型为非法字符")

        var colonRules = BatchRenameRules()
        colonRules.affixEnabled = true
        colonRules.prefix = "a:b"
        let colonPlan = BatchRenamePlan.build(urls: [img1], rules: colonRules, checkExistingOnDisk: false)
        try check(colonPlan.hasErrors, "冒号应报错")

        var emptyRules = BatchRenameRules()
        emptyRules.replaceEnabled = true
        emptyRules.findText = "x.txt"
        emptyRules.replaceText = ""
        emptyRules.keepExtension = false
        let x = dir.appendingPathComponent("x.txt")
        try write(x, "x")
        let emptyPlan = BatchRenamePlan.build(urls: [x], rules: emptyRules, checkExistingOnDisk: false)
        try check(emptyPlan.conflicts.contains { if case .emptyName = $0 { return true }; return false },
                  "空文件名应报错")

        // 大小写不敏感卷上的重复目标：a.txt -> b.txt，b.txt 保持 b.txt
        let a = dir.appendingPathComponent("a.txt")
        let b = dir.appendingPathComponent("b.txt")
        try write(a, "a")
        try write(b, "b")
        var dupRules = BatchRenameRules()
        dupRules.replaceEnabled = true
        dupRules.findText = "a"
        dupRules.replaceText = "b"
        let dupPlan = BatchRenamePlan.build(urls: [a, b], rules: dupRules, checkExistingOnDisk: true)
        try check(dupPlan.conflicts.contains { if case .duplicateTarget = $0 { return true }; return false },
                  "重复目标应报错")

        // 大小写不敏感卷：未选中的 B.txt 占用 a.txt -> b.txt 的目标
        let caseDir = try makeDir("rename-case")
        let lower = caseDir.appendingPathComponent("a.txt")
        let upper = caseDir.appendingPathComponent("B.txt")
        try write(lower, "lower")
        try write(upper, "upper")
        var caseRules = BatchRenameRules()
        caseRules.replaceEnabled = true
        caseRules.findText = "a"
        caseRules.replaceText = "b"
        let casePlan = BatchRenamePlan.build(urls: [lower], rules: caseRules, checkExistingOnDisk: true)
        let caseSensitive = BatchRenamePlan.isCaseSensitiveVolume(caseDir)
        if !caseSensitive {
            try check(casePlan.conflicts.contains {
                if case .occupiedByUnselected = $0 { return true }
                return false
            }, "大小写不敏感卷应检测未选中占用")
        } else {
            try check(!casePlan.hasErrors, "大小写敏感卷 b.txt 与 B.txt 不冲突")
        }

        // Unicode NFC/NFD 等价碰撞
        let unicodeDir = try makeDir("rename-unicode")
        let nfc = unicodeDir.appendingPathComponent("café.txt")
        let other = unicodeDir.appendingPathComponent("other.txt")
        try write(nfc, "nfc")
        try write(other, "other")
        let nfcKey = BatchRenamePlan.normalizedKey("café.txt", in: unicodeDir)
        let nfdKey = BatchRenamePlan.normalizedKey("cafe\u{301}.txt", in: unicodeDir)
        try checkEqual(nfcKey, nfdKey, "NFC/NFD 规范化键一致")
        var unicodeRules = BatchRenameRules()
        unicodeRules.replaceEnabled = true
        unicodeRules.findText = "other"
        unicodeRules.replaceText = "cafe\u{301}"
        let unicodePlan = BatchRenamePlan.build(urls: [other], rules: unicodeRules, checkExistingOnDisk: true)
        try check(unicodePlan.conflicts.contains {
            if case .occupiedByUnselected = $0 { return true }
            return false
        }, "NFC/NFD 等价名应检测未选中占用")

        // 拓扑：环需要中间名，链按目标先空出的顺序
        let cyclePairs = [
            BatchRenamePair(source: dir.appendingPathComponent("a.txt"),
                            destination: dir.appendingPathComponent("b.txt")),
            BatchRenamePair(source: dir.appendingPathComponent("b.txt"),
                            destination: dir.appendingPathComponent("a.txt")),
        ]
        let cycle = BatchRenameTopology.components(for: cyclePairs)
        try checkEqual(cycle.count, 1, "环是一个分量")
        try check(cycle[0].needsStaging, "环需要隐藏中间名")
        try checkEqual(cycle[0].pairs.count, 2, "环包含 2 项")

        let chainPairs = [
            BatchRenamePair(source: dir.appendingPathComponent("1.png"),
                            destination: dir.appendingPathComponent("2.png")),
            BatchRenamePair(source: dir.appendingPathComponent("2.png"),
                            destination: dir.appendingPathComponent("3.png")),
        ]
        let chain = BatchRenameTopology.components(for: chainPairs)
        try checkEqual(chain.count, 1, "链是一个分量")
        try check(!chain[0].needsStaging, "链不需要中间名")
        try checkEqual(chain[0].pairs.map(\.source.lastPathComponent), ["2.png", "1.png"],
                       "链按目标先空出的顺序")

        let independent = BatchRenameTopology.components(for: [
            BatchRenamePair(source: dir.appendingPathComponent("a.txt"),
                            destination: dir.appendingPathComponent("b.txt")),
            BatchRenamePair(source: dir.appendingPathComponent("c.txt"),
                            destination: dir.appendingPathComponent("d.txt")),
        ])
        try checkEqual(independent.count, 2, "独立项拆成两个分量")

        let caseOnly = BatchRenameTopology.components(for: [
            BatchRenamePair(source: dir.appendingPathComponent("case.txt"),
                            destination: dir.appendingPathComponent("CASE.txt")),
        ])
        try checkEqual(caseOnly.count, 1, "仅大小写改名是一个分量")
        try check(!caseOnly[0].needsStaging, "仅大小写改名不需要中间名")

        let manualCycle = BatchRenamePlan(items: [
            BatchRenameItem(id: a, sourceURL: a, isDirectory: false,
                            originalBase: "a", originalExt: "txt", newBase: "b", newExt: "txt", conflict: nil),
            BatchRenameItem(id: b, sourceURL: b, isDirectory: false,
                            originalBase: "b", originalExt: "txt", newBase: "a", newExt: "txt", conflict: nil),
        ])
        let execution = manualCycle.executionPlan()
        try checkEqual(execution.components.count, 1, "executionPlan 环分量")
        try check(execution.components[0].needsStaging, "executionPlan 标记需要中间名")
        try checkEqual(execution.stagedPairs.count, 2, "stagedPairs 包含环内 2 项")
    }

    // MARK: - 4. 批量改名真实文件系统

    static func testBatchRenameExecution() throws {
        // 规则批量改名 + 撤销
        let dir = try makeDir("rename-exec")
        let a = dir.appendingPathComponent("a.txt")
        let b = dir.appendingPathComponent("b.txt")
        try write(a, "A")
        try write(b, "B")
        var rules = BatchRenameRules()
        rules.affixEnabled = true
        rules.prefix = "定稿_"
        let plan = BatchRenamePlan.build(urls: [a, b], rules: rules, checkExistingOnDisk: true)
        try check(plan.canExecute, "规则方案可执行")
        let result = FileOps.executeBatchRename(plan)
        try checkEqual(result.succeeded.count, 2, "2 项改名成功")
        try check(result.failed.isEmpty, "无失败项")
        try checkEqual(result.completed, 2, "进度完成")
        try checkEqual(result.total, 2, "总数")
        let renamedA = dir.appendingPathComponent("定稿_a.txt")
        let renamedB = dir.appendingPathComponent("定稿_b.txt")
        try checkEqual(try read(renamedA), "A", "改名后内容 A")
        try checkEqual(try read(renamedB), "B", "改名后内容 B")
        try check(!FileManager.default.fileExists(atPath: a.path), "原名 a 已消失")
        try check(hiddenRenameTemps(in: dir).isEmpty, "无隐藏临时文件")

        UndoCenter.shared.record(.batchRename(items: result.succeeded.map {
            UndoCenter.RenameItem(oldURL: $0.source, newURL: $0.destination, identity: $0.identity)
        }))
        let undo = UndoCenter.shared.undo()
        guard case .success(let message) = undo else {
            throw TestError(message: "批量改名撤销失败：\(undo)")
        }
        try checkContains(message, "已恢复 2 项原名")
        try checkEqual(try read(a), "A", "撤销后 a 内容")
        try checkEqual(try read(b), "B", "撤销后 b 内容")
        try check(!FileManager.default.fileExists(atPath: renamedA.path), "撤销后新名消失")
        try check(hiddenRenameTemps(in: dir).isEmpty, "撤销后无隐藏临时文件")

        // 环形交换 a <-> b
        let cycleDir = try makeDir("rename-cycle")
        let x = cycleDir.appendingPathComponent("x.txt")
        let y = cycleDir.appendingPathComponent("y.txt")
        try write(x, "X")
        try write(y, "Y")
        let swap = FileOps.executeRenamePairs([
            FileOps.RenameRequest(source: x, destination: y),
            FileOps.RenameRequest(source: y, destination: x),
        ])
        try checkEqual(swap.succeeded.count, 2, "环形交换 2 项成功")
        try check(swap.failed.isEmpty, "环形交换无失败")
        try checkEqual(try read(x), "Y", "交换后 x 是 Y")
        try checkEqual(try read(y), "X", "交换后 y 是 X")
        try check(hiddenRenameTemps(in: cycleDir).isEmpty, "环形交换无隐藏临时文件")

        let xIdentity = try unwrap(FileIdentity.capture(x), "x 身份")
        let yIdentity = try unwrap(FileIdentity.capture(y), "y 身份")
        UndoCenter.shared.record(.batchRename(items: [
            UndoCenter.RenameItem(oldURL: x, newURL: y, identity: yIdentity),
            UndoCenter.RenameItem(oldURL: y, newURL: x, identity: xIdentity),
        ]))
        guard case .success = UndoCenter.shared.undo() else {
            throw TestError(message: "环形交换撤销失败")
        }
        try checkEqual(try read(x), "X", "撤销交换后 x 是 X")
        try checkEqual(try read(y), "Y", "撤销交换后 y 是 Y")

        // 链 1.png -> 2.png, 2.png -> 3.png
        let chainDir = try makeDir("rename-chain")
        let one = chainDir.appendingPathComponent("1.png")
        let two = chainDir.appendingPathComponent("2.png")
        let three = chainDir.appendingPathComponent("3.png")
        try write(one, "1")
        try write(two, "2")
        let chain = FileOps.executeRenamePairs([
            FileOps.RenameRequest(source: one, destination: two),
            FileOps.RenameRequest(source: two, destination: three),
        ])
        try checkEqual(chain.succeeded.count, 2, "链式改名 2 项成功")
        try checkEqual(try read(two), "1", "链式改名 2.png 是 1")
        try checkEqual(try read(three), "2", "链式改名 3.png 是 2")
        try check(!FileManager.default.fileExists(atPath: one.path), "链式改名 1.png 消失")
        try check(hiddenRenameTemps(in: chainDir).isEmpty, "链式改名无隐藏临时文件")

        let twoIdentity = try unwrap(FileIdentity.capture(two), "2.png 身份")
        let threeIdentity = try unwrap(FileIdentity.capture(three), "3.png 身份")
        UndoCenter.shared.record(.batchRename(items: [
            UndoCenter.RenameItem(oldURL: one, newURL: two, identity: twoIdentity),
            UndoCenter.RenameItem(oldURL: two, newURL: three, identity: threeIdentity),
        ]))
        guard case .success = UndoCenter.shared.undo() else {
            throw TestError(message: "链式改名撤销失败")
        }
        try checkEqual(try read(one), "1", "撤销链后 1.png 是 1")
        try checkEqual(try read(two), "2", "撤销链后 2.png 是 2")
        try check(!FileManager.default.fileExists(atPath: three.path), "撤销链后 3.png 消失")

        // 失败回滚：b -> c 的目标 c 被未选中文件占用
        let rollbackDir = try makeDir("rename-rollback")
        let ra = rollbackDir.appendingPathComponent("a.txt")
        let rb = rollbackDir.appendingPathComponent("b.txt")
        let rc = rollbackDir.appendingPathComponent("c.txt")
        try write(ra, "A")
        try write(rb, "B")
        try write(rc, "C")
        let failed = FileOps.executeRenamePairs([
            FileOps.RenameRequest(source: ra, destination: rb),
            FileOps.RenameRequest(source: rb, destination: rc),
        ])
        try check(failed.succeeded.isEmpty, "失败分量不应有成功项")
        try checkEqual(failed.failed.count, 2, "失败分量两项都报告")
        try checkEqual(try read(ra), "A", "回滚后 a 内容")
        try checkEqual(try read(rb), "B", "回滚后 b 内容")
        try checkEqual(try read(rc), "C", "回滚后 c 内容")
        try check(hiddenRenameTemps(in: rollbackDir).isEmpty, "回滚后无隐藏临时文件")

        // 仅大小写改名
        let caseDir = try makeDir("rename-case-exec")
        let lower = caseDir.appendingPathComponent("case.txt")
        let upper = caseDir.appendingPathComponent("CASE.txt")
        try write(lower, "C")
        let caseResult = FileOps.executeRenamePairs([
            FileOps.RenameRequest(source: lower, destination: upper),
        ])
        try checkEqual(caseResult.succeeded.count, 1, "仅大小写改名成功")
        let names = try FileManager.default.contentsOfDirectory(atPath: caseDir.path)
        try check(names.contains("CASE.txt"), "目录里出现 CASE.txt")
        try checkEqual(try read(upper), "C", "仅大小写改名内容不变")

        // Unicode NFC/NFD 等价改名
        let unicodeDir = try makeDir("rename-unicode-exec")
        let nfc = unicodeDir.appendingPathComponent("café.txt")
        let nfd = unicodeDir.appendingPathComponent("cafe\u{301}.txt")
        try write(nfc, "U")
        let unicodeResult = FileOps.executeRenamePairs([
            FileOps.RenameRequest(source: nfc, destination: nfd),
        ])
        try checkEqual(unicodeResult.succeeded.count, 1, "Unicode 规范化改名成功")
        let unicodeNames = try FileManager.default.contentsOfDirectory(atPath: unicodeDir.path)
        try check(unicodeNames.contains { $0.precomposedStringWithCanonicalMapping == "café.txt" },
                  "目录里仍有等价文件名")
        try checkEqual(try read(nfd), "U", "Unicode 改名内容不变")

        // 三元环 a -> b -> c -> a
        let threeDir = try makeDir("rename-three-cycle")
        let ta = threeDir.appendingPathComponent("a.txt")
        let tb = threeDir.appendingPathComponent("b.txt")
        let tc = threeDir.appendingPathComponent("c.txt")
        try write(ta, "A")
        try write(tb, "B")
        try write(tc, "C")
        let threeCycle = FileOps.executeRenamePairs([
            FileOps.RenameRequest(source: ta, destination: tb),
            FileOps.RenameRequest(source: tb, destination: tc),
            FileOps.RenameRequest(source: tc, destination: ta),
        ])
        try checkEqual(threeCycle.succeeded.count, 3, "三元环 3 项成功")
        try check(threeCycle.failed.isEmpty, "三元环无失败")
        try checkEqual(try read(ta), "C", "三元环 a 是 C")
        try checkEqual(try read(tb), "A", "三元环 b 是 A")
        try checkEqual(try read(tc), "B", "三元环 c 是 B")
        try check(hiddenRenameTemps(in: threeDir).isEmpty, "三元环无隐藏临时文件")
    }

    static func unwrap<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw TestError(message: "\(message) 为 nil") }
        return value
    }

    // MARK: - 5. UndoCenter 真实文件闭环

    static func testUndoCenter() throws {
        // 移动（重名自动编号）后撤销恢复原名
        let moveRoot = try makeDir("undo-move")
        let src = moveRoot.appendingPathComponent("src", isDirectory: true)
        let dst = moveRoot.appendingPathComponent("dst", isDirectory: true)
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dst, withIntermediateDirectories: true)
        let source = src.appendingPathComponent("report.txt")
        let existing = dst.appendingPathComponent("report.txt")
        try write(source, "hello")
        try write(existing, "existing")

        let outcome = FileOps.transfer(source, into: dst, mode: .move)
        guard case .done(let moved) = outcome else {
            throw TestError(message: "移动失败：\(outcome)")
        }
        try checkEqual(moved.lastPathComponent, "report 2.txt", "重名自动编号")
        try checkEqual(try read(moved), "hello", "移动后内容")
        let movedIdentity = try unwrap(FileIdentity.capture(moved), "移动后身份")
        UndoCenter.shared.record(.transfer(verb: "移动", folder: dst, items: [
            UndoCenter.TransferItem(source: source, destination: moved, identity: movedIdentity),
        ]))
        try checkEqual(UndoCenter.shared.currentTitle, "移动「report.txt」到「\(dst.lastPathComponent)」",
                       "撤销标题")
        guard case .success(let moveMessage) = UndoCenter.shared.undo() else {
            throw TestError(message: "移动撤销失败")
        }
        try checkEqual(moveMessage, "已移回「report.txt」", "移动撤销文案")
        try checkEqual(try read(source), "hello", "撤销后原名恢复")
        try check(!FileManager.default.fileExists(atPath: moved.path), "撤销后编号文件消失")
        try checkEqual(try read(existing), "existing", "未覆盖目标目录原有同名文件")
        try checkEqual(UndoCenter.shared.currentTitle, nil, "撤销成功后清空记录")

        // 复制后撤销只清产物
        let copyOutcome = FileOps.transfer(source, into: dst, mode: .copy)
        guard case .done(let copied) = copyOutcome else {
            throw TestError(message: "复制失败：\(copyOutcome)")
        }
        try checkEqual(try read(copied), "hello", "复制产物内容")
        let copiedSnapshot = try FileSnapshot(copied, expected: nil)
        UndoCenter.shared.record(.products(kind: .copy,
                                           title: "复制「report.txt」到「\(dst.lastPathComponent)」",
                                           items: [UndoCenter.ProductItem(url: copied, snapshot: copiedSnapshot)]))
        guard case .success(let copyMessage) = UndoCenter.shared.undo() else {
            throw TestError(message: "复制撤销失败")
        }
        try checkContains(copyMessage, "已撤销复制")
        try check(!FileManager.default.fileExists(atPath: copied.path), "复制产物已回收")
        try checkEqual(try read(source), "hello", "复制撤销不影响源文件")

        // 产物被修改后拒绝盲删
        let generated = moveRoot.appendingPathComponent("generated.txt")
        try write(generated, "v1")
        let generatedSnapshot = try FileSnapshot(generated, expected: nil)
        UndoCenter.shared.record(.products(kind: .newFile, title: "新建「generated.txt」",
                                           items: [UndoCenter.ProductItem(url: generated, snapshot: generatedSnapshot)]))
        try write(generated, "version 2 with different size")
        let modifiedUndo = UndoCenter.shared.undo()
        guard case .failure(let modifiedProblem) = modifiedUndo else {
            throw TestError(message: "修改过的产物不应被删除")
        }
        try checkContains(modifiedProblem.reason, "已经被修改过")
        try checkEqual(try read(generated), "version 2 with different size", "修改过的产物保留")
        try checkEqual(UndoCenter.shared.currentTitle, nil, "拒绝盲删后清空记录")

        // 原位置被占用：不覆盖、保留记录可重试
        let retryRoot = try makeDir("undo-retry")
        let retrySrc = retryRoot.appendingPathComponent("src", isDirectory: true)
        let retryDst = retryRoot.appendingPathComponent("dst", isDirectory: true)
        try FileManager.default.createDirectory(at: retrySrc, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: retryDst, withIntermediateDirectories: true)
        let retrySource = retrySrc.appendingPathComponent("move.txt")
        try write(retrySource, "M")
        let retryOutcome = FileOps.transfer(retrySource, into: retryDst, mode: .move)
        guard case .done(let retryMoved) = retryOutcome else {
            throw TestError(message: "重试测试移动失败")
        }
        let retryIdentity = try unwrap(FileIdentity.capture(retryMoved), "重试移动身份")
        UndoCenter.shared.record(.transfer(verb: "移动", folder: retryDst, items: [
            UndoCenter.TransferItem(source: retrySource, destination: retryMoved, identity: retryIdentity),
        ]))
        try write(retrySource, "new occupant")
        let blocked = UndoCenter.shared.undo()
        guard case .failure(let blockedProblem) = blocked else {
            throw TestError(message: "原位置被占用时不应覆盖")
        }
        try checkContains(blockedProblem.reason, "原位置已经有同名文件")
        try checkEqual(try read(retrySource), "new occupant", "占用文件未被覆盖")
        try checkEqual(try read(retryMoved), "M", "待撤销文件仍在目标位置")
        try check(UndoCenter.shared.currentTitle != nil, "失败后保留撤销记录")
        try FileManager.default.removeItem(at: retrySource)
        guard case .success = UndoCenter.shared.undo() else {
            throw TestError(message: "清除占用后重试撤销失败")
        }
        try checkEqual(try read(retrySource), "M", "重试后恢复原名")
        try checkEqual(UndoCenter.shared.currentTitle, nil, "重试成功后清空记录")
    }

    static func testSystemTrash() throws {
        // 真实 trashItem 移到废纸篓后撤销移回原处
        let trashRoot = try makeDir("undo-trash")
        let keep = trashRoot.appendingPathComponent("keep.txt")
        try write(keep, "important")
        let trashed = try FileOps.trash(keep)
        let trashedURL = try unwrap(trashed.trashed, "trashItem 返回落点")
        try check(!FileManager.default.fileExists(atPath: keep.path), "原路径已移走")
        try check(FileManager.default.fileExists(atPath: trashedURL.path), "废纸篓落点存在")
        UndoCenter.shared.record(.trash(items: [
            UndoCenter.TrashItem(source: keep, trashedURL: trashedURL, identity: trashed.identity),
        ]))
        guard case .success(let trashMessage) = UndoCenter.shared.undo() else {
            throw TestError(message: "废纸篓撤销失败")
        }
        try checkEqual(trashMessage, "已移回「keep.txt」", "废纸篓撤销文案")
        try checkEqual(try read(keep), "important", "废纸篓撤销后文件完整回来")
        try check(!FileManager.default.fileExists(atPath: trashedURL.path), "废纸篓落点已移走")
        try checkEqual(UndoCenter.shared.currentTitle, nil, "废纸篓撤销后清空记录")
    }

    // MARK: - 6. MediaOps 图片

    static func testMediaImages() throws {
        let dir = try makeDir("media-images")
        let png = dir.appendingPathComponent("IMG_4081.png")
        let heic = dir.appendingPathComponent("IMG_4082.heic")
        try writeImage(makeNoiseImage(width: 320, height: 240), to: png, type: .png, orientation: 6)
        try writeImage(makeNoiseImage(width: 320, height: 240), to: heic, type: .heic,
                       quality: 1.0, orientation: 6)
        try checkEqual(imageOrientation(png), 6, "源 PNG 方向 6")
        try checkEqual(imageOrientation(heic), 6, "源 HEIC 方向 6")

        UndoCenter.shared.clear()
        let toJPG = MediaOps.convertImages([png], request: ImageConvertRequest(preset: .jpg))
        try check(toJPG.failed.isEmpty, "PNG→JPG 无失败：\(toJPG.failed)")
        try checkEqual(toJPG.products.count, 1, "PNG→JPG 产物数")
        let jpg = toJPG.products[0]
        try checkEqual(jpg.lastPathComponent, "IMG_4081.jpg", "JPG 输出名")
        try check(FileManager.default.fileExists(atPath: png.path), "原 PNG 保留")
        try checkEqual(imagePixelSize(jpg).0, 320, "JPG 宽")
        try checkEqual(imagePixelSize(jpg).1, 240, "JPG 高")
        try checkEqual(imageOrientation(jpg), 6, "JPG 保留方向")
        try check(imageICCData(jpg) != nil, "JPG 保留色彩配置")
        try check(UndoCenter.shared.currentTitle != nil, "图片转换写入 UndoCenter")

        let toPNG = MediaOps.convertImages([png], request: ImageConvertRequest(preset: .png))
        try check(toPNG.failed.isEmpty, "PNG→PNG 无失败")
        try checkEqual(toPNG.products.first?.lastPathComponent, "IMG_4081 2.png", "PNG 重名自动编号")
        try checkEqual(imageOrientation(toPNG.products[0]), 6, "PNG 保留方向")

        let toHEIC = MediaOps.convertImages([png], request: ImageConvertRequest(preset: .heic))
        try check(toHEIC.failed.isEmpty, "PNG→HEIC 无失败：\(toHEIC.failed)")
        try checkEqual(toHEIC.products.first?.lastPathComponent, "IMG_4081.heic", "HEIC 输出名")
        try checkEqual(imageOrientation(toHEIC.products[0]), 6, "HEIC 保留方向")

        let heicToJPG = MediaOps.convertImages([heic], request: ImageConvertRequest(preset: .jpg))
        try check(heicToJPG.failed.isEmpty, "HEIC→JPG 无失败：\(heicToJPG.failed)")
        try checkEqual(heicToJPG.products.first?.lastPathComponent, "IMG_4082.jpg", "HEIC→JPG 输出名")
        try checkEqual(imagePixelSize(heicToJPG.products[0]).0, 320, "HEIC→JPG 宽")
        try checkEqual(imageOrientation(heicToJPG.products[0]), 6, "HEIC→JPG 方向")

        // 透明 PNG 转 JPG 铺白底
        let alpha = dir.appendingPathComponent("alpha.png")
        try writeImage(makeAlphaImage(), to: alpha, type: .png)
        let alphaToJPG = MediaOps.convertImages([alpha], request: ImageConvertRequest(preset: .jpg))
        try check(alphaToJPG.failed.isEmpty, "透明 PNG→JPG 无失败")
        let corner = pixelRGBA(alphaToJPG.products[0], x: 5, y: 5)
        try check(corner.0 > 240 && corner.1 > 240 && corner.2 > 240,
                  "透明区域应铺白底，实际 \(corner)")

        // 两档压缩：PNG 噪声图 → JPG
        let bigPNG = dir.appendingPathComponent("big.png")
        try writeImage(makeNoiseImage(width: 1024, height: 768, opaque: true),
                       to: bigPNG, type: .png, orientation: 6)
        let originalPNGSize = fileSize(bigPNG)
        let standard = MediaOps.convertImages([bigPNG], request: ImageConvertRequest(preset: .compressStandard))
        try check(standard.failed.isEmpty, "标准压缩无失败：\(standard.failed)")
        try checkEqual(standard.products.count, 1, "标准压缩产物数")
        let standardURL = standard.products[0]
        let standardSize = fileSize(standardURL)
        try check(standardSize < originalPNGSize, "标准压缩体积减小：\(standardSize) < \(originalPNGSize)")
        try checkEqual(imagePixelSize(standardURL).0, 1024, "标准压缩宽")
        try checkEqual(imagePixelSize(standardURL).1, 768, "标准压缩高")
        try checkEqual(imageOrientation(standardURL), 6, "标准压缩方向")

        let small = MediaOps.convertImages([bigPNG], request: ImageConvertRequest(preset: .compressSmall))
        try check(small.failed.isEmpty, "更小体积压缩无失败：\(small.failed)")
        try checkEqual(small.products.count, 1, "更小体积产物数")
        let smallURL = small.products[0]
        let smallSize = fileSize(smallURL)
        try check(smallSize < originalPNGSize, "更小体积压缩减小：\(smallSize) < \(originalPNGSize)")
        try check(smallSize <= standardSize, "更小体积不大于标准压缩：\(smallSize) <= \(standardSize)")
        try checkEqual(imagePixelSize(smallURL).0, 1024, "更小体积宽")
        try checkEqual(imagePixelSize(smallURL).1, 768, "更小体积高")
        try checkEqual(imageOrientation(smallURL), 6, "更小体积方向")

        // 极小图不生成比原图更大的压缩文件
        let tiny = dir.appendingPathComponent("tiny.png")
        try writeImage(makeNoiseImage(width: 1, height: 1), to: tiny, type: .png)
        let tinyResult = MediaOps.convertImages([tiny], request: ImageConvertRequest(preset: .compressStandard))
        try check(tinyResult.products.isEmpty, "极小图不生成更大的压缩文件")
        try checkEqual(tinyResult.skipped.count, 1, "极小图标记为跳过")

        // 两档压缩：HEIC 噪声图 → HEIC
        let bigHEIC = dir.appendingPathComponent("big.heic")
        try writeImage(makeNoiseImage(width: 1024, height: 768, opaque: true), to: bigHEIC, type: .heic,
                       quality: 1.0, orientation: 6)
        let originalHEICSize = fileSize(bigHEIC)
        let heicStandard = MediaOps.convertImages([bigHEIC],
                                                  request: ImageConvertRequest(preset: .compressStandard))
        try check(heicStandard.failed.isEmpty, "HEIC 标准压缩无失败：\(heicStandard.failed)")
        try checkEqual(heicStandard.products.count, 1, "HEIC 标准压缩产物数")
        let heicStandardSize = fileSize(heicStandard.products[0])
        try check(heicStandardSize < originalHEICSize,
                  "HEIC 标准压缩减小：\(heicStandardSize) < \(originalHEICSize)")
        try checkEqual(imagePixelSize(heicStandard.products[0]).0, 1024, "HEIC 标准压缩宽")
        try checkEqual(imageOrientation(heicStandard.products[0]), 6, "HEIC 标准压缩方向")

        let heicSmall = MediaOps.convertImages([bigHEIC],
                                               request: ImageConvertRequest(preset: .compressSmall))
        try check(heicSmall.failed.isEmpty, "HEIC 更小体积无失败：\(heicSmall.failed)")
        try checkEqual(heicSmall.products.count, 1, "HEIC 更小体积产物数")
        let heicSmallSize = fileSize(heicSmall.products[0])
        try check(heicSmallSize < originalHEICSize,
                  "HEIC 更小体积减小：\(heicSmallSize) < \(originalHEICSize)")
        try check(heicSmallSize <= heicStandardSize,
                  "HEIC 更小体积不大于标准：\(heicSmallSize) <= \(heicStandardSize)")

        // 异步估算
        var estimates: [ImageEstimate] = []
        var done = false
        MediaOps.estimateImages([bigPNG, bigHEIC], preset: .compressStandard, quality: 0.78) { result in
            estimates = result
            done = true
        }
        try check(waitForMain(timeout: 5) { done }, "估算回调超时")
        try checkEqual(estimates.count, 2, "估算 2 项")
        try checkEqual(estimates[0].sourceURL, bigPNG, "估算顺序 1")
        try checkEqual(estimates[1].sourceURL, bigHEIC, "估算顺序 2")
        try check(estimates[0].originalBytes > 0, "估算原大小")
        try check(estimates[0].estimatedBytes > 0, "估算预计大小")
        try check(estimates[0].estimatedBytes <= estimates[0].originalBytes, "压缩估算不大于原图")
        try check(estimates[0].outputName.hasSuffix(".jpg"), "PNG 压缩估算输出 JPG")
        try check(estimates[1].outputName.hasSuffix(".heic"), "HEIC 压缩估算输出 HEIC")

        // 同格式预设共享采样，但每个预设的输出名和压缩上限独立计算。
        let presets: [ImageProcessPreset] = [.jpg, .compressStandard, .compressSmall]
        let preview = MediaOps.estimates([bigPNG], presets: presets, quality: 0.85)
        let normal = try unwrap(preview[.jpg]?.first, "JPG 预估")
        for preset in [ImageProcessPreset.compressStandard, .compressSmall] {
            let compressed = try unwrap(preview[preset]?.first, "压缩预估")
            try checkEqual(compressed.estimatedBytes, min(normal.estimatedBytes, normal.originalBytes))
            try checkEqual(compressed.outputName, normal.outputName)
        }
        let occupied = dir.appendingPathComponent(normal.outputName)
        try write(occupied, "new file")
        MediaOps.releaseThumbnails()
        let refreshed = MediaOps.estimates([bigPNG], presets: presets, quality: 0.85)
        try checkEqual(refreshed[.jpg]?.first?.estimatedBytes, normal.estimatedBytes)
        try check(refreshed[.jpg]?.first?.outputName != normal.outputName, "命中缓存后仍检查重名")

        let replaced = dir.appendingPathComponent("replaced.png")
        try FileManager.default.copyItem(at: bigPNG, to: replaced)
        let before = MediaOps.estimates([replaced], presets: [.jpg], quality: 0.85)
        try FileManager.default.removeItem(at: replaced)
        try FileManager.default.copyItem(at: tiny, to: replaced)
        let after = MediaOps.estimates([replaced], presets: [.jpg], quality: 0.85)
        let current = try unwrap(after[.jpg]?.first, "同名替换后重新估算")
        try checkEqual(current.originalBytes, fileSize(tiny))
        try check(current.estimatedBytes != before[.jpg]?.first?.estimatedBytes, "同名替换使缩略图和体积缓存失效")

        // 撤销图片处理产物
        UndoCenter.shared.clear()
        let undoSource = dir.appendingPathComponent("undo-src.png")
        try writeImage(makeNoiseImage(width: 200, height: 150), to: undoSource, type: .png)
        let converted = MediaOps.convertImages([undoSource], request: ImageConvertRequest(preset: .jpg))
        let product = try unwrap(converted.products.first, "撤销测试产物")
        try check(FileManager.default.fileExists(atPath: product.path), "产物存在")
        guard case .success = UndoCenter.shared.undo() else {
            throw TestError(message: "图片处理撤销失败")
        }
        try check(!FileManager.default.fileExists(atPath: product.path), "图片处理产物已回收")
        try check(FileManager.default.fileExists(atPath: undoSource.path), "原图保留")
    }

    // MARK: - 7. MediaOps PDF

    static func testMediaPDFs() throws {
        let dir = try makeDir("media-pdfs")
        let pdfA = dir.appendingPathComponent("01-报价单_终版.pdf")
        let pdfB = dir.appendingPathComponent("02-合同附件(已签章).pdf")
        try makePDF(pdfA, pageWidths: [100, 110, 120])
        try makePDF(pdfB, pageWidths: [200, 210])
        let originalA = try Data(contentsOf: pdfA)
        let originalB = try Data(contentsOf: pdfB)

        var infos: [PDFItemInfo] = []
        var inspected = false
        MediaOps.inspectPDFs([pdfA, pdfB]) { result in
            infos = result
            inspected = true
        }
        try check(waitForMain(timeout: 5) { inspected }, "PDF 检查回调超时")
        try checkEqual(infos.count, 2, "检查 2 份 PDF")
        try checkEqual(infos[0].pageCount, 3, "PDF A 3 页")
        try checkEqual(infos[1].pageCount, 2, "PDF B 2 页")
        try check(infos[0].fileSize > 0 && infos[1].fileSize > 0, "PDF 文件大小")
        try check(!infos[0].isLocked && !infos[1].isLocked, "普通 PDF 未加密")

        UndoCenter.shared.clear()
        var progress: [Int] = []
        var publishedAtCompletion = false
        let merged = MediaOps.mergePDFs([pdfB, pdfA]) { completed, total in
            progress.append(completed)
            if completed == total {
                let url = dir.appendingPathComponent("02-合同附件(已签章)-合并.pdf")
                publishedAtCompletion = FileManager.default.fileExists(atPath: url.path)
            }
        }
        try check(publishedAtCompletion && progress == progress.sorted(), "PDF 只在落盘后报告完成")
        guard case .success(let mergeResult) = merged else {
            throw TestError(message: "PDF 合并失败：\(merged)")
        }
        try checkEqual(mergeResult.pageCount, 5, "合并总页数")
        try checkEqual(mergeResult.url.lastPathComponent, "02-合同附件(已签章)-合并.pdf", "合并输出名")
        try checkEqual(pdfPageWidths(mergeResult.url), [200, 210, 100, 110, 120], "严格按传入顺序追加")
        try checkEqual(try Data(contentsOf: pdfA), originalA, "原 PDF A 未被覆写")
        try checkEqual(try Data(contentsOf: pdfB), originalB, "原 PDF B 未被覆写")
        try checkEqual(UndoCenter.shared.currentTitle, "合并 2 份 PDF", "合并写入 UndoCenter")

        guard case .success = UndoCenter.shared.undo() else {
            throw TestError(message: "PDF 合并撤销失败")
        }
        try check(!FileManager.default.fileExists(atPath: mergeResult.url.path), "合并产物已回收")
        try check(FileManager.default.fileExists(atPath: pdfA.path), "原 PDF A 保留")

        // 重名自动编号
        let occupied = dir.appendingPathComponent("02-合同附件(已签章)-合并.pdf")
        try write(occupied, "occupied")
        let merged2 = MediaOps.mergePDFs([pdfB, pdfA])
        guard case .success(let mergeResult2) = merged2 else {
            throw TestError(message: "重名合并失败：\(merged2)")
        }
        try checkEqual(mergeResult2.url.lastPathComponent, "02-合同附件(已签章)-合并 2.pdf", "合并重名编号")
        try checkEqual(try read(occupied), "occupied", "未覆盖已有同名文件")
        UndoCenter.shared.clear()

        // 加密 PDF
        let locked = dir.appendingPathComponent("locked.pdf")
        try makeEncryptedPDF(locked)
        var lockedInfos: [PDFItemInfo] = []
        var lockedDone = false
        MediaOps.inspectPDFs([locked]) { result in
            lockedInfos = result
            lockedDone = true
        }
        try check(waitForMain(timeout: 5) { lockedDone }, "加密 PDF 检查超时")
        try checkEqual(lockedInfos.first?.isLocked, true, "加密 PDF 标记为锁定")
        let lockedMerge = MediaOps.mergePDFs([pdfA, locked])
        guard case .failure(let lockedProblem) = lockedMerge else {
            throw TestError(message: "加密 PDF 不应合并成功")
        }
        try checkContains(lockedProblem.reason, "有密码保护")
        try checkContains(lockedProblem.reason, "预览")

        // 损坏 PDF
        let bad = dir.appendingPathComponent("bad.pdf")
        try write(bad, "not a pdf")
        let badMerge = MediaOps.mergePDFs([pdfA, bad])
        guard case .failure(let badProblem) = badMerge else {
            throw TestError(message: "损坏 PDF 不应合并成功")
        }
        try checkContains(badProblem.reason, "打不开")

        // 只读磁盘/文件夹
        let readOnlyDir = try makeDir("media-pdf-ro")
        let roA = readOnlyDir.appendingPathComponent("a.pdf")
        let roB = readOnlyDir.appendingPathComponent("b.pdf")
        try FileManager.default.copyItem(at: pdfA, to: roA)
        try FileManager.default.copyItem(at: pdfB, to: roB)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: readOnlyDir.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: readOnlyDir.path) }
        let roMerge = MediaOps.mergePDFs([roA, roB])
        guard case .failure(let roProblem) = roMerge else {
            throw TestError(message: "只读文件夹不应合并成功")
        }
        try check(roProblem.reason.contains("没有写入权限") || roProblem.reason.contains("只读"),
                  "只读提示：\(roProblem.reason)")

        // 不足两份
        let single = MediaOps.mergePDFs([pdfA])
        guard case .failure(let singleProblem) = single else {
            throw TestError(message: "单份 PDF 不应合并")
        }
        try checkContains(singleProblem.reason, "至少要选两份")
    }

    // MARK: - 8. 新建指定文件名

    static func testCreateFileNamed() throws {
        let dir = try makeDir("create-named")
        let output = try FileOps.createFileNamed("clean.py", contents: Data("print('hi')\n".utf8), in: dir)
        let first = output.url
        try checkEqual(first.lastPathComponent, "clean.py", "完整文件名创建")
        try checkEqual(try read(first), "print('hi')\n", "模板内容写入")

        let second = try FileOps.createFileNamed("clean.py", contents: Data("second".utf8), in: dir).url
        try checkEqual(second.lastPathComponent, "clean 2.py", "重名自动编号")
        try checkEqual(try read(second), "second", "新文件内容")
        try checkEqual(try read(first), "print('hi')\n", "原文件未被覆盖")

        let doc = try FileOps.createFileNamed("第1.2节 接口说明.md", contents: Data("# 标题\n".utf8), in: dir).url
        try checkEqual(doc.lastPathComponent, "第1.2节 接口说明.md", "带点中文名不误切")
        let doc2 = try FileOps.createFileNamed("第1.2节 接口说明.md", contents: Data(), in: dir).url
        try checkEqual(doc2.lastPathComponent, "第1.2节 接口说明 2.md", "带点中文名重名编号")

        try FileManager.default.moveItem(at: first, to: dir.appendingPathComponent("saved.py"))
        try write(first, "replacement")
        let item = try unwrap(output.undoItem, "新建提交时的快照")
        UndoCenter.shared.record(.products(kind: .newFile, title: "新建", items: [item]))
        guard case .failure = UndoCenter.shared.undo() else { throw TestError(message: "误撤销新建替换件") }
        try checkEqual(try read(first), "replacement")

        do {
            _ = try FileOps.createFileNamed("a/b.txt", contents: Data(), in: dir)
            throw TestError(message: "非法文件名应被拒绝")
        } catch let problem as Problem {
            try checkContains(problem.reason, "不能包含")
        }
    }

    static func testSelectionIdentity() throws {
        let fm = FileManager.default
        let src = try makeDir("selection")
        let dst = try makeDir("selection-target")
        let file = src.appendingPathComponent("report.txt")
        try write(file, "first")
        let before = try unwrap(FileSelection(file), "原件快照")
        let data = try JSONEncoder().encode(ConfigStore.CutBoard(id: UUID(), files: [before]))
        let board = try JSONDecoder().decode(ConfigStore.CutBoard.self, from: data)
        try fm.moveItem(at: file, to: src.appendingPathComponent("moved.txt"))
        try write(file, "second")
        do {
            try FileOps.removeForever(file, expected: before.identity)
            throw TestError(message: "误删替换件")
        } catch is Problem {}
        guard case .failed = FileOps.transfer(file, into: dst, mode: .move, expected: board.files[0].identity) else {
            throw TestError(message: "误移动替换件")
        }
        let plan = BatchRenamePlan.build(urls: [file], rules: BatchRenameRules(prefix: "final-"))
        let renamed = FileOps.executeBatchRename(plan, selection: [before])
        try check(renamed.failed.count == 1 && renamed.succeeded.isEmpty, "改名跳过替换件")
        try checkEqual(try read(file), "second")
        let current = try unwrap(FileSelection(file), "新快照")
        try write(file, "edited")
        guard case .done(let moved) = FileOps.transfer(file, into: dst, mode: .move, expected: current.identity) else {
            throw TestError(message: "同一文件原地修改后仍可粘贴")
        }
        try FileOps.removeForever(moved, expected: current.identity)
        try check(!fm.fileExists(atPath: moved.path), "正常确认删除")
        let link = src.appendingPathComponent("alias")
        let target = src.appendingPathComponent("moved.txt")
        try fm.createSymbolicLink(at: link, withDestinationURL: target)
        try FileOps.removeForever(link, expected: try unwrap(FileIdentity.capture(link), "链接身份"))
        try checkEqual(try read(target), "first", "删除链接保留指向的文件")
        do {
            try FileOps.withVerifiedItem(target, expected: before.identity) { _ in
                try write(target, "occupied")
                throw Problem(reason: "模拟操作失败")
            }
            throw TestError(message: "模拟操作必须失败")
        } catch let problem as Problem {
            try checkContains(problem.reason, "已恢复到")
        }
        try checkEqual(try read(target), "occupied", "回滚保留同名占用件")
        try checkEqual(try read(src.appendingPathComponent("moved 2.txt")), "first", "回滚恢复原件")
        let leftovers = try fm.contentsOfDirectory(atPath: src.path).filter { $0.hasPrefix(".超右核验-") }
        try check(leftovers.isEmpty, "回滚后清除空隔离目录")
        do {
            _ = try FileOps.createFileNamed(String(repeating: "x", count: 260), contents: Data(), in: src)
            throw TestError(message: "超长名称应被拒绝")
        } catch let problem as Problem {
            try checkContains(problem.reason, "太长")
        }
    }

    static func testZipDirectory() throws {
        // 只构造索引，不解压。让第三个条目的文件名横跨 128 KiB 分界。
        let url = try makeDir("zip-directory").appendingPathComponent("index.zip")
        func entry(_ name: [UInt8], flags: UInt8, comment: Int = 0) -> Data {
            var header = Data(count: 46)
            header.replaceSubrange(0..<4, with: [0x50, 0x4B, 1, 2])
            header[8] = flags
            header[28] = UInt8(name.count)
            header[32] = UInt8(comment & 255)
            header[33] = UInt8(comment >> 8)
            return header + Data(name) + Data(count: comment)
        }
        var directory = entry([65], flags: 0, comment: 65535)
        let padding = (128 << 10) - directory.count - entry([66], flags: 0).count - 46 - 1
        directory += entry([66], flags: 0, comment: padding)
        directory += entry([0xD6, 0xD0], flags: 1) // GBK 的「中」
        func readIndex() throws -> ZipIndex {
            var end = Data(count: 22)
            end.replaceSubrange(0..<4, with: [0x50, 0x4B, 5, 6])
            for byte in 0..<4 { end[12 + byte] = UInt8(truncatingIfNeeded: directory.count >> (8 * byte)) }
            try (directory + end).write(to: url)
            return try unwrap(ZipIndex(url), "ZIP 目录")
        }
        let index = try readIndex()
        try check(index.isEncrypted && index.usesGBK, "跨块的条目丢失了密码标记或中文编码")
        directory += entry([0xFF], flags: 0)
        let mixed = try readIndex()
        try check(mixed.isEncrypted && !mixed.usesGBK, "有无法按 GBK 读取的名称时不能判为 GBK")
    }

    static func testDirectoryUndo() throws {
        let folder = try makeDir("tree")
        let dst = try makeDir("trees")
        let nested = folder.appendingPathComponent("nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: false)
        try write(nested.appendingPathComponent("report.txt"), "original")
        var copy: UndoCenter.ProductItem?
        let outcome = FileOps.transfer(folder, into: dst, mode: .copy) { url, _, snapshot in
            copy = FileOps.Output(url: url, snapshot: snapshot).undoItem
        }
        guard case .done = outcome else { throw TestError(message: "复制目录失败") }
        let copied = try unwrap(copy, "复制快照")
        let archive = try Archive.compress([folder])
        let extracted = try Archive.extract(archive.url)
        let product = try unwrap(extracted.undoItem, "解压快照")
        for (item, kind, name) in [(copied, UndoCenter.ProductKind.copy, "report.txt"),
                                   (product, .extract, "new.txt")] {
            let child = item.url.appendingPathComponent("nested/" + name)
            UndoCenter.shared.record(.products(kind: kind, title: "test", items: [item]))
            try write(child, "edited or added")
            guard case .failure = UndoCenter.shared.undo() else {
                throw TestError(message: "修改后回收了整个目录")
            }
            try checkEqual(try read(child), "edited or added")
            try checkEqual(UndoCenter.shared.currentTitle, nil, "跳过改动目录后清除旧撤销入口")
        }
        let clean = try Archive.extract(archive.url)
        let cleanProduct = try unwrap(clean.undoItem, "干净的解压快照")
        UndoCenter.shared.record(.products(kind: .extract, title: "test", items: [cleanProduct]))
        _ = try UndoCenter.shared.undo().get()
        try check(!FileManager.default.fileExists(atPath: clean.url.path), "未改动目录正常回收")
    }

    static func testUndoTokenAndFinderResult() throws {
        let folder = try makeDir("undo-token")
        let a = folder.appendingPathComponent("file 2.txt")
        let b = folder.appendingPathComponent("file notes.txt")
        try write(a, "A")
        try write(b, "B")
        let first = UndoCenter.ProductItem(url: a, snapshot: try FileSnapshot(a, expected: nil))
        let second = UndoCenter.ProductItem(url: b, snapshot: try FileSnapshot(b, expected: nil))
        let old = UndoCenter.shared.record(.products(kind: .copy, title: "复制", items: [first]))
        let latest = UndoCenter.shared.record(.products(kind: .copy, title: "复制", items: [second]))
        guard case .failure = UndoCenter.shared.undo(expectedID: old) else {
            throw TestError(message: "同标题旧入口误撤销")
        }
        try checkEqual(UndoCenter.shared.current?.id, latest, "保留最新事务")
        try checkEqual(try read(b), "B")
        let verified = FinderBridge.verifiedDestination(a.path, in: folder, mode: .move,
                                                        before: nil, sourceIdentity: first.identity)
        try checkEqual(verified?.path, a.path)
        try check(FinderBridge.verifiedDestination(b.path, in: folder, mode: .move,
                                                 before: nil, sourceIdentity: first.identity) == nil, "拒绝相近名称")
        try check(FinderBridge.verifiedDestination(b.path, in: folder, mode: .copy,
                                                 before: [b.lastPathComponent], sourceIdentity: first.identity) == nil,
                  "拒绝已有副本")
        _ = try UndoCenter.shared.undo(expectedID: latest).get()
    }

    static func testImageRegression() throws {
        let dir = try makeDir("image-replace")
        let inputs = ["a.png", "b.png"].map { dir.appendingPathComponent($0) }
        let image = makeNoiseImage(width: 800, height: 600)
        for url in inputs { try writeImage(image, to: url, type: .png) }
        let first = dir.appendingPathComponent("a.jpg")
        var replacementError: Error?
        let result = MediaOps.convertImages(inputs, request: .init(preset: .jpg)) { completed, _ in
            guard completed == 1 else { return }
            do {
                try FileManager.default.moveItem(at: first, to: dir.appendingPathComponent("saved.jpg"))
                try write(first, "replacement")
            } catch { replacementError = error }
        }
        if let replacementError { throw replacementError }
        try checkEqual(result.products.count, 2)
        guard case .failure = UndoCenter.shared.undo(expectedID: result.undoID) else {
            throw TestError(message: "误回收了第一张的同名替换件")
        }
        try checkEqual(try read(first), "replacement")
        try check(!FileManager.default.fileExists(atPath: result.products[1].path), "正常回收第二张")
        for q in [0.30, 0.49] {
            let out = MediaOps.convertImages([inputs[0]], request: .init(preset: .compressStandard, quality: q))
            let output = try unwrap(out.products.first, "低质量压缩应实际编码")
            try check(fileSize(output) < fileSize(inputs[0]), "标准压缩体积缩小")
        }
    }

    static func testPanelSelection() throws {
        let folder = try makeDir("disabled")
        var config = ConfigStore.makeDefault()
        config.folders = [FolderItem(id: "folder", name: "关闭", path: folder.path, isEnabled: false)]
        config.lastChoices.recentFolderPaths = [folder.path]
        try check(config.quickPanelFolderSlots().allSatisfy { $0.folder == nil }, "停用目录移出快捷位")
        try check(config.folderItem(forPath: folder.path) == nil, "连按跳过停用目录")
        var ctx = QuickPanelContext.loading(generation: 1, config: config, cutPaths: [], undoTitle: nil)
        ctx.isLoading = false
        ctx.selection = ["photo.jpg", "notes.txt"].map { folder.appendingPathComponent($0) }
        try checkEqual(ctx.recommendedKey, .q)
        ctx.selection.removeLast()
        try checkEqual(ctx.recommendedKey, .f)
        ctx.selection = [folder.appendingPathComponent("first.PDF")]
        try checkEqual(ctx.selectionKind, .pdfs)
        try checkEqual(ctx.recommendedKey, .q)
        ctx.selection.append(folder.appendingPathComponent("second.pdf"))
        try checkEqual(ctx.recommendedKey, .f)
        ctx.selection = [folder.appendingPathComponent("archive.ZIP")]
        try checkEqual(ctx.recommendedKey, .a)
        ctx.selection.removeAll()
        try checkEqual(ctx.recommendedKey, .w)
        ctx.timedOut = true
        try checkEqual(ctx.recommendedKey, .r)
    }

    static func testMenuSelection() throws {
        let dir = try makeDir("menu")
        let selected = dir.appendingPathComponent("Work", isDirectory: true)
        try FileManager.default.createDirectory(at: selected, withIntermediateDirectories: false)
        let similar = dir.appendingPathComponent("Workshop", isDirectory: true)
        let folders = [dir, selected, selected.appendingPathComponent("sub"), similar].map {
            FolderItem(id: $0.path, name: $0.lastPathComponent, path: $0.path)
        }
        let config = AppConfig(templates: [], openInApps: [], folders: folders, modules: ModuleToggles())
        func context(_ urls: [URL]) -> MenuContext {
            MenuContext(scene: .items, config: config, availableFolders: folders, folder: dir, selection: urls)
        }
        func actions(_ module: String, _ context: MenuContext) -> [ActionInfo] {
            MenuCatalog.entries(for: module, in: context).flatMap { entry in
                if let action = entry.action { return [action] }
                return entry.submenu.compactMap(\.action)
            }
        }
        let single = context([selected])
        try checkEqual(single.workingFolder, selected)
        try checkEqual(actions("moveTo", single).compactMap(\.payload), [similar.path])
        let urls = ["1.HEIC", "b.PDF", "3.zip", "a.pdf", "2.JPG"].map { dir.appendingPathComponent($0) }
        let mixed = context([selected] + urls)
        try checkEqual(actions("copyTo", mixed).compactMap(\.payload), [dir.path, similar.path])
        try checkEqual(actions("moveTo", mixed).compactMap(\.payload), [similar.path])
        let media = actions("media", mixed)
        try checkEqual(media.first?.urls, [urls[0], urls[4]])
        try checkEqual(media.last?.urls, [urls[1], urls[3]])
        let delivery = actions("delivery", mixed)
        try checkEqual(delivery.first?.kind, .delivery)
        try checkEqual(delivery.first?.urls, mixed.selection, "清单保留选区原顺序并提示无法处理的项目")
        let background = MenuContext(scene: .background, config: config, folder: dir)
        try checkEqual(actions("delivery", background).first?.urls, [], "空白处打开当前清单")
        try check(actions("delivery", single).isEmpty, "纯文件夹选区隐藏加入入口")
        let old = try JSONDecoder().decode(AppConfig.self, from: Data(#"{"modules":{"media":false},"moduleOrder":["media","newFile"]}"#.utf8))
        try check(!old.modules.media && old.modules.delivery, "旧配置补齐独立清单开关")
        try checkEqual(old.moduleOrder.filter { $0 == "delivery" }.count, 1)
        try checkEqual(actions("compress", mixed).last?.urls, [urls[2]])
        let multipleParents = context([selected, similar.appendingPathComponent("other.jpg")])
        try checkEqual(actions("moveTo", multipleParents).compactMap(\.payload), [dir.path, similar.path])

        var store = MenuActionStore()
        var tags: [Int] = []
        for index in 0..<10 {
            store.beginMenu()
            tags.append(store.register(ActionInfo(kind: .copyName, payload: String(index), urls: urls)))
        }
        try check(store.take(tags[0]) == nil, "过期菜单不能命中新选区")
        try checkEqual(store.take(tags[8])?.payload, "8", "保留相邻菜单")
        try check(store.take(tags[8]) == nil, "相同操作只能执行一次")
        try checkEqual(store.take(tags[9])?.urls, urls)
    }

    // MARK: - 图片 / PDF 生成辅助

    static func makeNoiseImage(width: Int, height: Int, opaque: Bool = false) -> CGImage {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        var state: UInt64 = 0x1234_5678_9ABC_DEF0
        for index in 0..<(width * height) {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            pixels[index * 4] = UInt8((state >> 33) & 0xFF)
            pixels[index * 4 + 1] = UInt8((state >> 41) & 0xFF)
            pixels[index * 4 + 2] = UInt8((state >> 49) & 0xFF)
            pixels[index * 4 + 3] = 255
        }
        let bitmapInfo = opaque
            ? CGImageAlphaInfo.noneSkipLast.rawValue
            : CGImageAlphaInfo.premultipliedLast.rawValue
        let context = CGContext(data: &pixels, width: width, height: height,
                                bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: colorSpace, bitmapInfo: bitmapInfo)!
        return context.makeImage()!
    }

    static func makeAlphaImage() -> CGImage {
        let width = 100, height = 100
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for y in 30..<70 {
            for x in 30..<70 {
                let index = (y * width + x) * 4
                pixels[index] = 255
                pixels[index + 1] = 0
                pixels[index + 2] = 0
                pixels[index + 3] = 255
            }
        }
        let context = CGContext(data: &pixels, width: width, height: height,
                                bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: colorSpace,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        return context.makeImage()!
    }

    static func writeImage(_ image: CGImage, to url: URL, type: UTType,
                           quality: Double? = nil, orientation: Int? = nil) throws {
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL, type.identifier as CFString, 1, nil) else {
            throw TestError(message: "无法创建图片输出 \(url.lastPathComponent)")
        }
        var properties: [CFString: Any] = [:]
        if let quality { properties[kCGImageDestinationLossyCompressionQuality] = quality }
        if let orientation { properties[kCGImagePropertyOrientation] = orientation }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw TestError(message: "图片写出失败 \(url.lastPathComponent)")
        }
    }

    static func imageProperties(_ url: URL) -> [CFString: Any] {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return [:]
        }
        return properties
    }

    static func imagePixelSize(_ url: URL) -> (width: Int, height: Int) {
        let properties = imageProperties(url)
        return ((properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0,
                (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0)
    }

    static func imageOrientation(_ url: URL) -> Int? {
        (imageProperties(url)[kCGImagePropertyOrientation] as? NSNumber)?.intValue
    }

    static func imageICCData(_ url: URL) -> Data? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let colorSpace = image.colorSpace else { return nil }
        return colorSpace.copyICCData() as Data?
    }

    static func pixelRGBA(_ url: URL, x: Int, y: Int) -> (UInt8, UInt8, UInt8, UInt8) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return (0, 0, 0, 0) }
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(data: &pixels, width: image.width, height: image.height,
                                      bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                      space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return (0, 0, 0, 0)
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let index = (y * image.width + x) * 4
        return (pixels[index], pixels[index + 1], pixels[index + 2], pixels[index + 3])
    }

    static func fileSize(_ url: URL) -> Int64 {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? NSNumber else { return 0 }
        return size.int64Value
    }

    static func makePDF(_ url: URL, pageWidths: [CGFloat]) throws {
        let document = PDFDocument()
        for (index, width) in pageWidths.enumerated() {
            let size = NSSize(width: width, height: width)
            let image = NSImage(size: size, flipped: false) { rect in
                NSColor(calibratedRed: CGFloat(index + 1) / CGFloat(pageWidths.count + 1),
                        green: 0.45, blue: 0.65, alpha: 1).setFill()
                rect.fill()
                return true
            }
            guard let page = PDFPage(image: image) else {
                throw TestError(message: "无法创建 PDF 页面")
            }
            document.insert(page, at: document.pageCount)
        }
        guard document.write(to: url) else {
            throw TestError(message: "无法写入 PDF \(url.lastPathComponent)")
        }
    }

    static func makeEncryptedPDF(_ url: URL) throws {
        var box = CGRect(x: 0, y: 0, width: 120, height: 120)
        let info: [CFString: Any] = [
            kCGPDFContextUserPassword: "secret",
            kCGPDFContextOwnerPassword: "owner",
            kCGPDFContextEncryptionKeyLength: 128,
        ]
        guard let context = CGContext(url as CFURL, mediaBox: &box, info as CFDictionary) else {
            throw TestError(message: "无法创建加密 PDF")
        }
        context.beginPDFPage(nil)
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(box)
        context.endPDFPage()
        context.closePDF()
    }

    static func pdfPageWidths(_ url: URL) -> [CGFloat] {
        guard let document = PDFDocument(url: url) else { return [] }
        return (0..<document.pageCount).compactMap {
            document.page(at: $0)?.bounds(for: .mediaBox).width
        }
    }
}
