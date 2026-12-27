import Foundation

extension TestCore {
    static func testActionState() throws {
        let dir = try makeDir("action-state")
        let files = ["a.txt", "b.txt"].map { dir.appendingPathComponent($0) }
        for file in files { try write(file, file.lastPathComponent) }
        let store = ActionSelections()
        let original = store.capture(id: "a", urls: files, folder: dir)
        try check(original.canDeleteForever, "普通文件可以彻底删除")
        let missing = dir.appendingPathComponent("missing")
        let partial = store.capture(id: "partial", urls: files + [missing], folder: dir)
        try check(partial.failure?.url == missing && !partial.matches(files) && !partial.canDeleteForever,
                  "任何一项身份缺失时不执行部分操作")
        try check(original.matches(files) && !original.matches(Array(files.reversed())), "选区顺序")
        try FileManager.default.moveItem(at: files[1], to: dir.appendingPathComponent("moved"))
        try write(files[1], "replacement")
        let replay = store.capture(id: "a", urls: files, folder: dir)
        try checkEqual(replay.files, original.files, "重复消息不能更换原始身份")
        try check(store.lookup("old") == nil, "过期选区")
        let target = dir.appendingPathComponent("target", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        let expected = try FileIdentity.read(target)
        let observed = FolderProbe.Status.Identity(volume: expected.volume, inode: expected.inode,
                                                   birthSec: Int(expected.birthSec), birthNsec: Int(expected.birthNsec))
        let sync = ChannelResponse(op: .sync, folderStatus: [target.path: .init(identity: observed)])
        let response = try JSONDecoder().decode(ChannelResponse.self, from: JSONEncoder().encode(sync))
        let request = ChannelRequest(op: .action, kind: .copyTo, payload: target.path,
                                     selectionID: "a", confirmedFolder: response.folderStatus?[target.path]?.identity)
        let decoded = try JSONDecoder().decode(ChannelRequest.self, from: JSONEncoder().encode(request))
        try check(decoded.confirmedFolder?.matches(expected) == true, "扩展保留已显示的目录身份")
        try FileManager.default.moveItem(at: target, to: dir.appendingPathComponent("original"))
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        for mode in [FileOps.Mode.copy, .move] {
            guard case .failed = FileOps.transfer(files[0], into: target, mode: mode, expectedFolder: expected) else {
                throw Problem(reason: "误用被替换的目标目录")
            }
        }
        try check(try !observed.matches(FileIdentity.read(target)), "目录重建后拒绝旧动作")
        try check(try FileManager.default.contentsOfDirectory(atPath: target.path).isEmpty, "替代目录应为空")
        let large = CutIndex(id: "large", paths: (0..<20000).map { "/source/\($0)" })
        try checkEqual(large.summary(for: "/source").movable, 0)
        try checkEqual(large.summary(for: "/source/5/child").movable, 19999)
        let summary = large.summary(for: "/source-2")
        try checkEqual(summary.movable, 20000)
        let envelope = ChannelResponse(op: .sync, cutSummary: summary)
        let encoded = try JSONEncoder().encode(envelope)
        try check(encoded.count < 256, "剪切状态仅传数量与身份")
        let config = ConfigStore.makeDefault()
        let linked = dir.appendingPathComponent("linked")
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: target)
        try check(FolderItem(id: "link", name: "link", path: linked.path).isMissing, "目标目录探测也拒绝链接")
        var panel = QuickPanelContext(generation: 1, isLoading: false, timedOut: false, selection: [],
                                      folder: dir, totalBytes: nil, config: config, cutPaths: [], undoTitle: nil)
        panel.cutID = "legacy"
        panel.cutCount = 1
        panel.movableCutCount = 0
        panel.needsRecut = true
        try checkEqual(panel.pasteState, .needsRecut, "旧记录仍能取消，但不能直接粘贴")
        let context = MenuContext(scene: .background, config: config, cut: summary, folder: dir)
        let menu = MenuCatalog.entries(for: "cutPaste", in: context).compactMap(\.action)
        try checkEqual(menu.map(\.kind), [.pasteHere, .cancelCut])
        try check(menu.allSatisfy { $0.payload == "large" }, "粘贴与取消均绑定剪切批次")
        let folders = MenuContext(scene: .items, config: config, selection: [dir])
        let delete = MenuCatalog.entries(for: "delete", in: folders).compactMap(\.action)
        try checkEqual(delete.map(\.kind), [.trash], "目录只提供可恢复删除")
        try exerciseCutState(original.files)
    }

    private static func exerciseCutState(_ files: [FileSelection]) throws {
        var board: ConfigStore.CutBoard?
        let state = CutState(read: { board }, paths: { [] }, write: { files in
            board = files.isEmpty ? nil : ConfigStore.CutBoard(id: UUID(), files: files)
            return board
        })
        func save(_ files: [FileSelection], replacing id: String? = nil) throws {
            var result: Result<Void, Error>?
            state.save(files, replacing: id) { result = $0 }
            try check(waitForMain(timeout: 3) { result != nil }, "写剪切板超时")
            try result?.get()
        }
        func claim(_ id: String) throws -> ConfigStore.CutBoard? {
            var result: Result<ConfigStore.CutBoard, Problem>?
            state.claim(id) { result = $0 }
            try check(waitForMain(timeout: 3) { result != nil }, "核对剪切板超时")
            return try? result?.get()
        }
        func finish(_ active: ConfigStore.CutBoard, retry: Set<String>) throws {
            var result: Result<Void, Error>?
            state.finish(active, retry: retry) { result = $0 }
            try check(waitForMain(timeout: 3) { result != nil }, "粘贴完成超时")
            try result?.get()
        }
        try save(files)
        let first = try unwrap(state.snapshot?.id, "首个批次")
        let parent = try unwrap(FileSelection(files[0].sourceURL.deletingLastPathComponent()), "父目录")
        for overlap in [[parent, files[0]], [files[0], parent]] {
            do {
                try save(overlap)
                throw TestError(message: "剪切接受了父子重叠选区")
            } catch is Problem {}
            try checkEqual(state.snapshot?.id, first, "无效选区不覆盖原剪切记录")
        }
        _ = try unwrap(try claim(first), "打开粘贴预览")
        try check(state.isCurrentClaim(first), "预览期间持有批次")
        state.release(first)
        try check(!state.isCurrentClaim(first) && state.snapshot?.id == first, "取消预览保留剪切记录和编号")
        let active = try unwrap(try claim(first), "取得剪切批次")
        try check(try claim(first) == nil, "并发粘贴只能领取一次")
        try save([files[0]])
        try check(!state.isCurrentClaim(first), "新剪切使旧的粘贴预览失效")
        let second = try unwrap(state.snapshot?.id, "第二批次")
        try finish(active, retry: [])
        try checkEqual(state.snapshot?.id, second, "旧批次完成保留新剪切")
        try check(try claim(first) == nil, "旧菜单拒绝粘贴")
        do {
            try save([], replacing: first)
            throw TestError(message: "旧菜单误取消新批次")
        } catch is Problem {}
        let current = try unwrap(try claim(second), "新批次")
        try finish(current, retry: [files[0].path])
        let third = try unwrap(state.snapshot?.id, "重试批次")
        try check(third != second && state.snapshot?.paths == [files[0].path], "重试重新编号")
        try save([], replacing: third)
        try check(state.snapshot == nil, "取消成功")
    }
}
