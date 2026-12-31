import AppKit

/// 主程序侧的动作执行器：收到扩展发来的动作，执行，然后告诉用户结果。
/// 主程序未沙盒，可以直接访问文件系统、启动 App、修改访达偏好。
final class ActionServer: AppEngineProtocol {
    static let shared = ActionServer()

    var onOpenBatchRename: (([URL]) -> Void)?
    var onOpenSettings: ((String?) -> Void)?
    var onStateChanged: (() -> Void)?

    private struct RunningJob {
        let id: Int
        let title: String
        var progress: Double?
    }

    private let runningLock = NSLock()
    private var running: [RunningJob] = []
    private var nextID = 0
    private var whenIdle: (() -> Void)?

    private let configLock = NSLock()
    private var batchRenameObserver: NSObjectProtocol?

    var runningJobs: [RunningJobSnapshot] {
        runningLock.lock()
        defer { runningLock.unlock() }
        return running.map { RunningJobSnapshot(id: $0.id, title: $0.title, progress: $0.progress) }
    }

    var undoTitle: String? { UndoCenter.shared.currentTitle }
    private let cuts = CutState()
    private let selections = ActionSelections()
    var cutPaths: [String] { cuts.snapshot?.paths ?? [] }
    var cutSummary: CutSummary? { cuts.snapshot?.summary(for: nil) }

    deinit {
        if let batchRenameObserver {
            NotificationCenter.default.removeObserver(batchRenameObserver)
        }
    }

    // MARK: - AppEngineProtocol

    func performUndo(expectedID: String?, completion: ((Result<String, Problem>) -> Void)? = nil) {
        guard let expectedID, let recordID = UndoCenter.shared.recordID(forToken: expectedID) else {
            let problem = Problem(reason: L10n.text("没有可撤销的操作"))
            DispatchQueue.main.async {
                if let completion {
                    completion(.failure(problem))
                } else {
                    self.show(.attention, L10n.text("没有可撤销的操作"))
                }
            }
            return
        }
        let id = begin(L10n.text("正在撤销"), delayedNotice: false)
        work.async {
            let result = UndoCenter.shared.undo(expectedID: expectedID)
            DispatchQueue.main.async {
                defer { self.end(id) }
                if case .success = result {
                    DeliveryController.shared.didUndo(recordID)
                    SplitDeliveryController.shared.didUndo(recordID)
                }
                self.onStateChanged?()
                if let completion {
                    completion(result)
                } else {
                    switch result {
                    case .success(let message):
                        self.show(.success, message)
                    case .failure(let problem):
                        self.show(.failure, L10n.text("没能撤销"), problem.reason)
                    }
                }
            }
        }
    }

    func readFinderContext(generation: UInt64, completion: @escaping (QuickPanelContext) -> Void) {
        FinderContextReader.shared.read(timeoutMs: 150) { result in
            self.work.async {
                let undo = UndoCenter.shared.current
                var context = QuickPanelContext(
                    generation: generation, isLoading: false, timedOut: result.timedOut,
                    selection: result.selection, folder: result.folder, totalBytes: result.totalBytes,
                    config: ConfigStore.load(), cutPaths: [], undoTitle: undo?.title, undoID: undo?.id
                )
                context.readFailure = result.failure
                if !result.timedOut {
                    let folder = context.workingFolder
                    let id = UUID().uuidString
                    let selection = self.selections.capture(id: id, urls: result.selection, folder: folder)
                    context.selectionID = id
                    context.canDeleteForever = selection.canDeleteForever
                    let cut = self.cuts.snapshot
                    let summary = cut?.summary(for: folder?.path)
                    context.needsRecut = cut?.legacy == true
                    context.cutID = summary?.id
                    context.cutCount = summary?.count ?? 0
                    context.movableCutCount = summary?.movable
                }
                completion(context)
            }
        }
    }

    func inspectPDFs(_ urls: [URL], completion: @escaping ([PDFItemInfo]) -> Void) {
        MediaOps.inspectPDFs(urls, completion: completion)
    }

    func estimateImages(_ urls: [URL], preset: ImageProcessPreset, quality: Double,
                        completion: @escaping ([ImageEstimate]) -> Void) {
        MediaOps.estimateImages(urls, preset: preset, quality: quality, completion: completion)
    }

    func recordFolderUsage(_ path: String, kind: FolderUsageKind) {
        guard !path.isEmpty else { return }
        configLock.lock()
        defer { configLock.unlock() }
        var config = ConfigStore.load()
        guard config.folderItem(forPath: path) != nil else { return }
        var recent = config.lastChoices.recentFolderPaths.filter { $0 != path }
        recent.insert(path, at: 0)
        if recent.count > 8 { recent = Array(recent.prefix(8)) }
        config.lastChoices.recentFolderPaths = recent
        switch kind {
        case .move: config.lastChoices.moveFolderPath = path
        case .copy: config.lastChoices.copyFolderPath = path
        case .open: config.lastChoices.openFolderPath = path
        }
        do {
            try ConfigStore.save(config)
        } catch {
            AppLog.write(L10n.text("保存近期目录失败"), error: error)
        }
    }

    func recordLastPathFormat(_ format: PathCopyFormat) {
        configLock.lock()
        defer { configLock.unlock() }
        var config = ConfigStore.load()
        config.lastChoices.pathFormat = format
        do {
            try ConfigStore.save(config)
        } catch {
            AppLog.write(L10n.text("保存路径格式失败"), error: error)
        }
    }

    func recordLastImageChoice(preset: ImageProcessPreset, quality: Double) {
        configLock.lock()
        defer { configLock.unlock() }
        var config = ConfigStore.load()
        config.lastChoices.imagePreset = preset
        config.lastChoices.imageQuality = min(max(quality, 0.30), 1.0)
        do {
            try ConfigStore.save(config)
        } catch {
            AppLog.write(L10n.text("保存图片处理偏好失败"), error: error)
        }
    }

    func openBatchRename(urls: [URL]) { onOpenBatchRename?(urls) }
    func openSettings(pane: String?) { onOpenSettings?(pane) }

    /// 可能费时间的事放到后台，互不排队：拷大文件时，右键别的功能照常可用
    private let work = DispatchQueue(label: "com.zxl.superrightclick.work",
                                     qos: .userInitiated, attributes: .concurrent)

    func start() {
        refreshMenuFolders()
        // 预热签名要求、扫描旧扩展无需阻塞菜单栏启动。每次连接仍由 isOurExtension 验证。
        work.async {
            PeerCheck.prepare()
            PeerCheck.retireStaleExtension()
        }
        let port = LocalChannel.startServer(accepts: PeerCheck.isOurExtension) { [weak self] in
            self?.respond(to: $0)
        }
        if let port {
            AppLog.write(L10n.text("超右已启动，端口 %@", port))
        } else {
            let range = LocalChannel.portRange
            AppLog.write(L10n.text("端口 %@–%@ 都被占用，右键菜单连不上主程序", range.lowerBound, range.upperBound))
            HUD.shared.show(Notice(kind: .failure, title: L10n.text("右键菜单暂时用不了"),
                                   detail: L10n.text("超右要用的本机端口都被别的程序占着。重新启动电脑一般就能恢复")))
        }
        if batchRenameObserver == nil {
            batchRenameObserver = NotificationCenter.default.addObserver(
                forName: .srcBatchRenameExecute, object: nil, queue: .main
            ) { [weak self] notification in
                self?.handleBatchRenameExecute(notification)
            }
        }
    }

    // MARK: - 本地通道

    /// 目录由主程序在后台探测。沙盒扩展只使用菜单显示时的身份，执行前再核实。
    func refreshMenuFolders() {
        work.async {
            FolderProbe.shared.refresh(ConfigStore.load().folders.filter(\.isEnabled).map(\.path))
        }
    }

    /// 在通道的线程上执行，要尽快返回：用户正等着菜单弹出来
    func respond(to data: Data) -> Data? {
        guard let request = try? JSONDecoder().decode(ChannelRequest.self, from: data) else {
            AppLog.write(L10n.text("收到读不懂的请求，已忽略"))
            return nil
        }
        switch request.op {
        case .sync, .prepareSelection:
            var selection: ActionSelection?
            if let id = request.selectionID, let paths = request.paths {
                let urls = paths.map { URL(fileURLWithPath: $0, isDirectory: false) }
                let folder = request.folder.map { URL(fileURLWithPath: $0, isDirectory: true) }
                selection = selections.capture(id: id, urls: urls, folder: folder)
            }
            if request.op == .prepareSelection {
                return try? JSONEncoder().encode(ChannelResponse(op: .prepareSelection))
            }
            let undo = UndoCenter.shared.current
            let snapshot = ConfigStore.snapshot()
            let unchanged = snapshot.revision != nil && snapshot.revision == request.configRevision
            let paths = snapshot.config.folders.filter(\.isEnabled).map(\.path)
            let probe = FolderProbe.shared
            var status: [String: FolderProbe.Status] = [:]
            for path in paths { status[path] = probe.status(path) }
            probe.refresh(paths)
            return try? JSONEncoder().encode(ChannelResponse(
                op: .sync, config: unchanged ? nil : snapshot.config.finderConfig,
                configRevision: snapshot.revision, undoTitle: undo?.title, undoID: undo?.id,
                cutSummary: cuts.snapshot?.summary(for: request.folder),
                canDeleteForever: selection?.canDeleteForever, folderStatus: status))
        case .action:
            guard let kind = request.kind else { return nil }
            if isFirstTime(request.id) {
                let action = ActionInfo(kind: kind, payload: request.payload,
                                        urls: (request.paths ?? []).map { URL(fileURLWithPath: $0, isDirectory: false) },
                                        selectionID: request.selectionID, confirmedFolder: request.confirmedFolder)
                DispatchQueue.main.async { self.perform(action) }
            }
            return try? JSONEncoder().encode(ChannelResponse(
                op: .action, undoTitle: UndoCenter.shared.currentTitle))
        }
    }

    private let seenLock = NSLock()
    private var seen: [String] = []

    /// 扩展没等到回复会重发同一次点击；编号见过就不再执行，只回一声「收到」
    private func isFirstTime(_ id: String?) -> Bool {
        guard let id else { return true }
        seenLock.lock()
        defer { seenLock.unlock() }
        guard !seen.contains(id) else { return false }
        seen.append(id)
        if seen.count > 256 { seen.removeFirst(128) }
        return true
    }

    // MARK: - 动作分发

    func perform(_ action: ActionInfo) {
        let urls = action.urls
        switch action.kind {
        case .newFile: newFile(template: action.payload, in: urls.first)
        case .newFileNamed: newFileNamed(action.payload, in: urls.first)
        case .openIn: open(urls, inApp: action.payload)
        case .delivery where urls.isEmpty:
            DeliveryController.shared.open([], selected: nil)
        case .moveTo, .copyTo, .cut, .trash, .deleteForever, .delivery, .toggleHiddenItem:
            guard let batch = selections.lookup(action.selectionID) else {
                return show(.attention, L10n.text("超右已就绪，请重新打开右键菜单或快捷面板"))
            }
            if let failure = batch.failure {
                show(.failure, L10n.text("无法核实「%@」", failure.url.lastPathComponent), failure.problem.reason)
                if failure.problem.isPrivacyBlock { Dialogs.showPrivacyGuide(for: failure.url) }
                return
            }
            guard !urls.isEmpty, batch.matches(urls) else {
                return show(.failure, L10n.text("无法核实选区，请在访达中重新选择"))
            }
            switch action.kind {
            case .delivery: DeliveryController.shared.open(urls, selected: batch.files)
            case .toggleHiddenItem: toggleHiddenItems(batch.files)
            case .cut: saveCut(batch.files)
            case .trash: trash(batch.files)
            case .deleteForever: confirmDelete(urls, selection: batch.files)
            default:
                guard let path = action.payload, let confirmed = action.confirmedFolder else {
                    return show(.attention, L10n.text("请重新打开右键菜单或快捷面板后再试"))
                }
                let copying = action.kind == .copyTo
                transfer(batch.files, to: URL(fileURLWithPath: path, isDirectory: true),
                         copying ? .copy : .move, copying ? L10n.text("复制") : L10n.text("移动"),
                         confirmedFolder: confirmed)
            }
        case .pasteHere: paste(into: urls.first, id: action.payload, selection: selections.lookup(action.selectionID))
        case .cancelCut:
            guard let id = action.payload else { return show(.attention, L10n.text("请重新打开菜单后再试")) }
            saveCut([], replacing: id)
        case .copyPath: copyText(urls.map(\.path), L10n.text("路径"))
        case .copyPathFormatted: copyPathFormatted(urls, payload: action.payload)
        case .copyName: copyText(urls.map(\.lastPathComponent), L10n.text("文件名"))
        case .toggleHidden: toggleHiddenFiles()
        case .openFolder: openFolder(action.payload)
        case .compress: compress(urls)
        case .extract: extract(urls)
        case .copyFile: copyFiles(urls)
        case .fileInfo: showInfo(urls)
        case .batchRename: openBatchRename(urls: urls)
        case .convertImages: convertImages(urls, payload: action.payload)
        case .mergePDFs: mergePDFs(urls)
        case .undo: performUndo(expectedID: action.payload, completion: nil)
        }
    }

    private func show(_ kind: Notice.Kind, _ title: String, _ detail: String? = nil) {
        show(Notice(kind: kind, title: title, detail: detail))
    }

    private func show(_ notice: Notice) {
        HUD.shared.show(notice)
    }

    /// 给可撤销的成功/部分成功提示挂上「撤销」按钮与回调。
    private func undoable(_ notice: Notice, id: String?) -> Notice {
        guard let id else { return notice }
        var notice = notice
        notice.undoLabel = L10n.text("撤销")
        notice.onUndo = { [weak self] completion in
            self?.performUndo(expectedID: id, completion: completion)
        }
        return notice
    }

    // MARK: - 后台任务

    /// 在后台做完再回主线程报告结果；超过一秒还没做完，就先告诉用户正在做
    private func inBackground<T>(_ title: String, _ body: @escaping () -> T, then report: @escaping (T) -> Void) {
        let id = begin(title)
        work.async {
            // 拷大文件的时候别让电脑自己睡着
            let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: title)
            let result = body()
            ProcessInfo.processInfo.endActivity(activity)
            DispatchQueue.main.async {
                report(result)
                self.end(id)
            }
        }
    }

    /// 带进度回调的后台任务：实时更新 runningJobs 与 HUD 进度条。
    func inBackgroundWithProgress<T>(_ title: String,
                                     onProgress: ((Double) -> Void)? = nil,
                                     _ body: @escaping (@escaping (Double) -> Void) -> T,
                                     then report: @escaping (T) -> Void) {
        let id = begin(title, delayedNotice: false)
        work.async {
            let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: title)
            var lastUpdate: TimeInterval = 0
            let result = body { progress in
                let now = ProcessInfo.processInfo.systemUptime
                guard progress >= 1 || now - lastUpdate >= 0.08 else { return }
                lastUpdate = now
                DispatchQueue.main.async {
                    self.updateProgress(id, progress)
                    onProgress?(progress)
                    HUD.shared.show(Notice(kind: .working, title: title + "…",
                                           detail: "\(Int((progress * 100).rounded()))%",
                                           progress: progress, jobID: id))
                }
            }
            ProcessInfo.processInfo.endActivity(activity)
            DispatchQueue.main.async {
                report(result)
                self.end(id)
            }
        }
    }

    private func begin(_ title: String, delayedNotice: Bool = true) -> Int {
        runningLock.lock()
        nextID += 1
        let id = nextID
        running.append(RunningJob(id: id, title: title, progress: nil))
        runningLock.unlock()
        onStateChanged?()
        if delayedNotice {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self else { return }
                self.runningLock.lock()
                let stillRunning = self.running.contains(where: { $0.id == id })
                self.runningLock.unlock()
                if stillRunning { self.show(Notice(kind: .working, title: title + "…", jobID: id)) }
            }
        }
        return id
    }

    private func updateProgress(_ id: Int, _ progress: Double) {
        runningLock.lock()
        if let index = running.firstIndex(where: { $0.id == id }) {
            running[index].progress = min(max(progress, 0), 1)
        }
        runningLock.unlock()
        onStateChanged?()
    }

    private func end(_ id: Int) {
        HUD.shared.finishJob(id)
        runningLock.lock()
        running.removeAll { $0.id == id }
        let empty = running.isEmpty
        runningLock.unlock()
        onStateChanged?()
        if empty, let whenIdle {
            self.whenIdle = nil
            whenIdle()
        }
    }

    /// 等手头的事都做完再调用 body。没有要等的返回 false，也不会调用
    func waitUntilIdle(_ body: @escaping () -> Void) -> Bool {
        runningLock.lock()
        let titles = running.map(\.title)
        let empty = running.isEmpty
        runningLock.unlock()
        guard !empty else { return false }
        whenIdle = body
        show(.working, L10n.text("正在收尾，做完就退出"), titles.joined(separator: "\n"))
        return true
    }

    // MARK: - 新建文件

    private func newFile(template id: String?, in folder: URL?) {
        let config = ConfigStore.load()
        guard let folder, let template = config.templates.first(where: { $0.id == id && $0.isEnabled }) else {
            return show(.failure, L10n.text("没能新建文件"), L10n.text("设置里已经没有这个类型了"))
        }
        inBackground(L10n.text("正在新建文件")) {
            let contents = template.kind == .builtin
                ? TemplateContent.data(for: template.builtinKey) ?? Data()
                : Data((template.initialContent ?? "").utf8)
            return Result { try FileOps.createFile(template.baseName, template.ext, contents: contents, in: folder) }
        } then: { result in
            switch result {
            case .success(let output):
                self.afterCreating(output, config)
            case .failure(let error):
                let problem = Problem(error)
                self.show(.failure, L10n.text("没能新建文件"), problem.reason)
                if problem.isPrivacyBlock { Dialogs.showPrivacyGuide(for: folder) }
            }
        }
    }

    private func newFileNamed(_ name: String?, in folder: URL?) {
        guard let folder else {
            return show(.failure, L10n.text("没能新建文件"), L10n.text("找不到目标文件夹"))
        }
        guard let rawName = name else {
            return show(.failure, L10n.text("没能新建文件"), L10n.text("文件名不能为空"))
        }
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != ".", trimmed != ".." else {
            return show(.failure, L10n.text("没能新建文件"), L10n.text("文件名不能为空"))
        }
        if trimmed.rangeOfCharacter(from: CharacterSet(charactersIn: "/:\u{0}")) != nil {
            return show(.failure, L10n.text("没能新建文件"), L10n.text("文件名不能包含 / 或 :"))
        }

        let config = ConfigStore.load()
        let ext = FileOps.splitFileName(trimmed).ext.lowercased()
        let matchesTemplate: (TemplateItem) -> Bool = {
            $0.ext.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) == ext
        }
        let template = config.templates.first(where: { $0.isEnabled && matchesTemplate($0) })
        let contents: Data
        if let template {
            if template.kind == .builtin {
                contents = TemplateContent.data(for: template.builtinKey) ?? Data()
            } else {
                contents = Data((template.initialContent ?? "").utf8)
            }
        } else {
            contents = Data()
        }

        inBackground(L10n.text("正在新建文件")) {
            Result { try FileOps.createFileNamed(trimmed, contents: contents, in: folder) }
        } then: { result in
            switch result {
            case .success(let output):
                let url = output.url
                let undoID = self.recordNewFile(output)
                FinderBridge.revealIfFinderActive([url])
                let detail = template == nil ? nil : L10n.text("已按模板写入初始内容")
                let notice = Notice(kind: .success,
                                    title: L10n.text("已新建「%@」", url.lastPathComponent),
                                    detail: detail)
                self.show(self.undoable(notice, id: undoID))
            case .failure(let error):
                let problem = Problem(error)
                self.show(.failure, L10n.text("没能新建文件"), problem.reason)
                if problem.isPrivacyBlock { Dialogs.showPrivacyGuide(for: folder) }
            }
        }
    }

    private func recordNewFile(_ output: FileOps.Output) -> String? {
        guard let product = output.undoItem else { return nil }
        let id = UndoCenter.shared.record(.products(
            kind: .newFile, title: L10n.text("新建「%@」", output.url.lastPathComponent), items: [product]))
        onStateChanged?()
        return id
    }

    private func afterCreating(_ output: FileOps.Output, _ config: AppConfig) {
        let url = output.url
        let undoID = recordNewFile(output)
        let created = L10n.text("已新建「%@」", url.lastPathComponent)
        if config.autoRenameNewFile {
            RenameBridge.begin(url, expected: output.snapshot?.root.identity) { outcome in
                if case .stopped(let reason) = outcome {
                    let notice = Notice(kind: .attention, title: created, detail: reason)
                    self.show(self.undoable(notice, id: undoID))
                }
            }
        } else if config.autoOpenNewFile, NSWorkspace.shared.open(url) {
            return
        } else {
            let notice = Notice(kind: .success, title: created)
            show(undoable(notice, id: undoID))
        }
    }

    // MARK: - 用 App 打开

    private func open(_ urls: [URL], inApp id: String?) {
        guard let app = ConfigStore.load().openInApps.first(where: { $0.id == id }) else {
            return show(.failure, L10n.text("没能打开"), L10n.text("设置里已经没有这个 App 了"))
        }
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleID) else {
            return show(.failure, L10n.text("没能打开"), L10n.text("这台电脑上没有安装 %@", app.name))
        }
        // 所有 App 都是把路径直接交给它：已经开着的终端会新开标签页，不会再启动一份
        NSWorkspace.shared.open(urls, withApplicationAt: appURL, configuration: .init()) { _, error in
            guard let error else { return }
            DispatchQueue.main.async { self.show(.failure, L10n.text("没能用 %@ 打开", app.name), Problem(error).reason) }
        }
    }

    private func openFolder(_ path: String?) {
        guard let path else { return }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        guard !NSWorkspace.shared.open(url) else {
            recordFolderUsage(path, kind: .open)
            return
        }
        show(.failure, L10n.text("没能打开「%@」", url.lastPathComponent),
             FileOps.Item(url) == .missing ? L10n.text("这个文件夹已经不在了") : L10n.text("访达没有响应"))
    }

    // MARK: - 移动 / 复制 / 剪切 / 粘贴

    private var transferWindows: [UUID: TransferWindow] = [:]

    private func transfer(_ files: [FileSelection], to folder: URL, _ mode: FileOps.Mode, _ verb: String,
                          cutID: String? = nil, expectedFolder: FileIdentity? = nil,
                          confirmedFolder: FolderProbe.Status.Identity? = nil,
                          then finish: @escaping (TransferReport?) -> Void = { _ in }) {
        inBackground(L10n.text("正在核对搬运目标")) {
            TransferPlan.build(files, to: folder, mode: mode, expectedFolder: expectedFolder,
                               confirmedFolder: confirmedFolder)
        } then: { [self] plan in
            guard plan.needsPreview else {
                self.executeTransfer(plan, selected: IndexSet(plan.rows.indices), verb: verb, cutID: cutID, finish: finish)
                return
            }
            let id = UUID()
            let window = TransferWindow(plan: plan, verb: verb) { [weak self] selection in
                guard let self, self.transferWindows.removeValue(forKey: id) != nil else { return }
                guard let selection, !selection.isEmpty else { return finish(nil) }
                self.executeTransfer(plan, selected: selection, verb: verb, cutID: cutID, finish: finish)
            }
            self.transferWindows[id] = window
            window.show()
        }
    }

    private func executeTransfer(_ plan: TransferPlan, selected: IndexSet, verb: String, cutID: String?,
                                 finish: @escaping (TransferReport?) -> Void) {
        let folder = plan.folder
        let mode = plan.mode
        inBackground(L10n.text("正在%@到「%@」", verb, folder.lastPathComponent)) {
            var report = TransferReport(verb: verb, folder: folder)
            // 预览期间可能从另一个菜单开始了新一轮剪切。旧预览只能操作它领取的批次。
            if let cutID, !self.cuts.isCurrentClaim(cutID) {
                let reason = Problem(reason: L10n.text("剪切内容已变化，请重新打开菜单或快捷面板"))
                report.failed = plan.rows.map { ($0.file.sourceURL, reason) }
                return report
            }
            for (index, row) in plan.rows.enumerated() {
                let file = row.file
                let source = file.sourceURL
                if row.alreadyThere {
                    report.alreadyThere.append(source)
                    continue
                }
                if let issue = row.issue {
                    report.failed.append((source, issue))
                    continue
                }
                guard selected.contains(index), row.canExecute else {
                    report.skipped.append(source)
                    continue
                }
                guard let target = plan.target, let destination = row.destination else {
                    report.failed.append((source, Problem(reason: L10n.text("目标文件夹已变化，请重新选择"))))
                    continue
                }
                let parent = FileIdentity.capture(source.deletingLastPathComponent())
                func remember(_ url: URL, _ identity: FileIdentity, _ snapshot: FileSnapshot?) {
                    if mode == .copy {
                        if let item = FileOps.Output(url: url, snapshot: snapshot).undoItem {
                            report.copies.append(item)
                        }
                    } else {
                        report.transfers.append(.init(source: source, destination: url, identity: identity,
                                                       parentIdentity: parent))
                    }
                }
                switch FileOps.transfer(source, into: folder, mode: mode, expected: file.identity,
                                        expectedFolder: target, plannedDestination: destination, onCommit: remember) {
                case .done(let url):
                    report.done.append(source)
                    if url.lastPathComponent != source.lastPathComponent { report.renamed.append(url) }
                case .alreadyThere:
                    report.alreadyThere.append(source)
                case .failed(let problem):
                    // 跨卷移动和目录复制必须走快照核验流程，不能在权限失败后绕过它重试。
                    if problem.isPrivacyBlock, cutID == nil, !plan.needsPreview, !problem.isPartialMove,
                       mode == .move ? file.identity.volume == target.volume : !file.identity.isDirectory,
                       FileIdentity.capture(source)?.sameFile(as: file.identity) == true,
                       FileIdentity.capture(folder)?.sameFile(as: target) == true {
                        let fallback = FinderBridge.transferDetailed(source, into: folder, mode: mode)
                        if let placed = fallback.destination {
                            report.done.append(source)
                            let destination = URL(fileURLWithPath: placed.path)
                            let snapshot = mode == .copy ? try? FileSnapshot(destination, expected: placed.identity) : nil
                            remember(destination, placed.identity, snapshot)
                            if destination.lastPathComponent != source.lastPathComponent {
                                report.renamed.append(destination)
                            }
                        } else if let fallbackProblem = fallback.problem {
                            report.failed.append((source, fallbackProblem))
                        } else {
                            // 访达已经办成，只是没找回实际落盘名；不阻塞成功提示，只是这一项无法撤销。
                            report.done.append(source)
                        }
                    } else {
                        report.failed.append((source, problem))
                    }
                }
            }
            return report
        } then: { report in
            finish(report)
            let undoID = self.recordTransferUndo(report, mode: mode)
            self.show(self.undoable(report.notice, id: undoID))
            if cutID == nil, !report.done.isEmpty {
                self.recordFolderUsage(folder.path, kind: mode == .copy ? .copy : .move)
            }
            if let blocked = report.failed.first(where: { $0.problem.isPrivacyBlock }) {
                Dialogs.showPrivacyGuide(for: blocked.source)
            }
        }
    }

    private func recordTransferUndo(_ report: TransferReport, mode: FileOps.Mode) -> String? {
        let transaction: UndoCenter.Transaction
        if mode == .move {
            guard !report.transfers.isEmpty else { return nil }
            transaction = .transfer(verb: report.verb, folder: report.folder, items: report.transfers)
        } else {
            let items = report.copies
            guard !items.isEmpty else { return nil }
            let place = L10n.text("「%@」", report.folder.lastPathComponent)
            let title = items.count == 1
                ? L10n.text("复制「%@」到%@", items[0].url.lastPathComponent, place)
                : L10n.text("复制 %@ 项到%@", items.count, place)
            transaction = .products(kind: .copy, title: title, items: items)
        }
        let id = UndoCenter.shared.record(transaction)
        onStateChanged?()
        return id
    }

    private func saveCut(_ files: [FileSelection], replacing expectedID: String? = nil) {
        let job = begin(L10n.text("正在更新剪切记录"))
        cuts.save(files, replacing: expectedID) { result in
            defer { self.end(job) }
            switch result {
            case .success:
                if files.isEmpty {
                    self.show(.success, L10n.text("已取消剪切"))
                } else {
                    let title = files.count == 1
                        ? L10n.text("已剪切「%@」", (files[0].path as NSString).lastPathComponent)
                        : L10n.text("已剪切 %@ 项", files.count)
                    self.show(.success, title, L10n.text("到目标文件夹里右键，选「粘贴到此处」"))
                }
            case .failure(let error):
                self.show(.failure, L10n.text("没能更新剪切记录"), Problem(error).reason)
            }
        }
    }

    private func paste(into folder: URL?, id: String?, selection: ActionSelection?) {
        guard let id, let folder, let target = selection?.folder,
              target.path.utf8.elementsEqual(folder.path.utf8), target.identity.isDirectory else {
            return show(.attention, L10n.text("请重新打开右键菜单或快捷面板后再试"))
        }
        let job = begin(L10n.text("正在核对剪切记录"))
        cuts.claim(id) { result in
            defer { self.end(job) }
            switch result {
            case .failure(let problem):
                self.show(.attention, problem.reason)
            case .success(let board):
                self.transfer(board.files, to: folder, .move, L10n.text("粘贴"),
                              cutID: id, expectedFolder: target.identity) { report in
                    guard let report else { return self.cuts.release(id) }
                    var retry = Set(report.failed.filter { $0.problem.canRetryTransfer }.map(\.source.path))
                    retry.formUnion(report.skipped.map(\.path))
                    let writeJob = self.begin(L10n.text("正在更新剪切记录"))
                    self.cuts.finish(board, retry: retry) { outcome in
                        self.end(writeJob)
                        if case .failure(let error) = outcome {
                            self.show(.failure, L10n.text("没能更新剪切记录"), Problem(error).reason)
                        }
                    }
                }
            }
        }
    }

    // MARK: - 压缩 / 解压

    private func compress(_ sources: [URL]) {
        guard !sources.isEmpty else { return }
        inBackground(L10n.text("正在压缩")) {
            Result { try Archive.compress(sources) }
        } then: { result in
            switch result {
            case .success(let zip):
                var undoID: String?
                if let product = zip.undoItem {
                    undoID = UndoCenter.shared.record(.products(
                        kind: .compress,
                        title: L10n.text("压缩为「%@」", zip.url.lastPathComponent),
                        items: [product]))
                    self.onStateChanged?()
                }
                let notice = Notice(kind: .success,
                                    title: L10n.text("已压缩为「%@」", zip.url.lastPathComponent))
                self.show(self.undoable(notice, id: undoID))
            case .failure(let error):
                self.show(.failure, L10n.text("没能压缩"), Problem(error).reason)
            }
        }
    }

    private func extract(_ zips: [URL]) {
        guard !zips.isEmpty else { return }
        inBackground(L10n.text("正在解压")) {
            zips.map { zip in (zip, Result { try Archive.extract(zip) }) }
        } then: { (results: [(URL, Result<FileOps.Output, Error>)]) in
            let done = results.compactMap { try? $0.1.get() }
            let failed: [Notice.Failure] = results.compactMap { zip, result in
                if case .failure(let error) = result { return (zip.lastPathComponent, Problem(error)) }
                return nil
            }
            var undoID: String?
            if !done.isEmpty {
                let items = done.compactMap(\.undoItem)
                if !items.isEmpty {
                    let firstSuccess = results.first { (try? $0.1.get()) != nil }?.0
                    let title = done.count == 1
                        ? L10n.text("解压「%@」", firstSuccess?.lastPathComponent ?? L10n.text("压缩包"))
                        : L10n.text("解压 %@ 个压缩包", done.count)
                    undoID = UndoCenter.shared.record(.products(kind: .extract, title: title, items: items))
                    self.onStateChanged?()
                }
            }
            if !failed.isEmpty {
                var notice = Notice.failure(L10n.text("解压"), done: done.count, failed)
                notice = self.undoable(notice, id: undoID)
                self.show(notice)
            } else {
                let title = done.count == 1
                    ? L10n.text("已解压到「%@」", done[0].url.lastPathComponent)
                    : L10n.text("已解压 %@ 个压缩包", done.count)
                let notice = Notice(kind: .success, title: title)
                self.show(self.undoable(notice, id: undoID))
            }
        }
    }

    // MARK: - 删除

    private func trash(_ files: [FileSelection]) {
        inBackground(L10n.text("正在移到废纸篓")) {
            var trashed: [UndoCenter.TrashItem] = []
            var failed: [(source: URL, problem: Problem)] = []
            let sources = files.map(\.sourceURL)
            guard !BatchRenamePlan.hasOverlappingSelection(sources) else {
                failed = sources.map { ($0, Problem.overlappingFiles) }
                return (trashed, failed)
            }
            for file in files {
                let source = URL(fileURLWithPath: file.path, isDirectory: file.identity.isDirectory)
                do {
                    let parent = FileIdentity.capture(source.deletingLastPathComponent())
                    let result = try FileOps.trash(source, expected: file.identity)
                    if let trashedURL = result.trashed {
                        trashed.append(.init(source: source, trashedURL: trashedURL,
                                             identity: result.identity, parentIdentity: parent))
                    } else {
                        failed.append((source, Problem(reason: L10n.text("已经移到废纸篓，但系统没有返回落点，无法撤销"))))
                    }
                } catch {
                    failed.append((source, Problem(error)))
                }
            }
            return (trashed, failed)
        } then: { (trashed, failed) in
            var undoID: String?
            if !trashed.isEmpty {
                undoID = UndoCenter.shared.record(.trash(items: trashed))
                self.onStateChanged?()
            }
            if failed.isEmpty {
                let title = trashed.count == 1 ? L10n.text("已移到废纸篓") : L10n.text("已把 %@ 项移到废纸篓", trashed.count)
                var notice = Notice(kind: .success, title: title)
                notice = self.undoable(notice, id: undoID)
                self.show(notice)
            } else {
                var notice = Notice.failure(L10n.text("移到废纸篓"), done: trashed.count,
                                            failed.map { ($0.source.lastPathComponent, $0.problem) })
                notice = self.undoable(notice, id: undoID)
                self.show(notice)
                if let blocked = failed.first(where: { $0.problem.isPrivacyBlock }) {
                    Dialogs.showPrivacyGuide(for: blocked.source)
                }
            }
        }
    }

    private func confirmDelete(_ urls: [URL], selection: [FileSelection]) {
        guard selection.allSatisfy({ $0.identity.canDeleteForever }) else {
            return show(.failure, L10n.text("无法彻底删除"), Problem.cannotDeleteForever.reason)
        }
        Dialogs.confirmDelete(urls) { self.deleteForever(selection) }
    }

    private func deleteForever(_ selection: [FileSelection]) {
        inBackground(L10n.text("正在彻底删除")) {
            selection.compactMap { item -> Notice.Failure? in
                let url = URL(fileURLWithPath: item.path)
                do {
                    try FileOps.removeForever(url, expected: item.identity)
                    return nil
                } catch {
                    return (url.lastPathComponent, Problem(error))
                }
            }
        } then: { failed in
            if failed.isEmpty {
                self.show(.success, selection.count == 1 ? L10n.text("已彻底删除") : L10n.text("已彻底删除 %@ 项", selection.count))
            } else {
                self.show(.failure(L10n.text("彻底删除"), done: selection.count - failed.count, failed))
            }
        }
    }

    // MARK: - 小工具

    private func copyText(_ lines: [String], _ what: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.setString(lines.joined(separator: "\n"), forType: .string) else {
            return show(.failure, L10n.text("无法写入剪贴板"))
        }
        show(.success, lines.count == 1 ? L10n.text("已复制%@", what) : L10n.text("已复制 %@ 个%@", lines.count, what),
             lines.count == 1 ? lines[0] : nil)
    }

    private func copyPathFormatted(_ urls: [URL], payload: String?) {
        guard !urls.isEmpty else { return }
        let format = PathCopyFormat(rawValue: payload ?? "") ?? .shell
        let lines = urls.map { format.format($0) }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.setString(lines.joined(separator: "\n"), forType: .string) else {
            return show(.failure, L10n.text("无法写入剪贴板"))
        }
        recordLastPathFormat(format)
        let title = lines.count == 1
            ? L10n.text("已复制路径（%@）", format.shortLabel)
            : L10n.text("已复制 %@ 个路径（%@）", lines.count, format.shortLabel)
        let detail = lines.count == 1 ? lines[0] : L10n.text("%@，共 %@ 条", format.title, lines.count)
        show(.success, title, detail)
    }

    private func copyFiles(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.writeObjects(urls.map { $0 as NSURL }) else {
            return show(.failure, L10n.text("无法写入剪贴板"))
        }
        show(.success, L10n.text("已复制 %@ 项，按 ⌘V 粘贴", urls.count))
    }

    private func showInfo(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        inBackground(L10n.text("正在统计")) {
            FileOps.summarize(urls)
        } then: { summary in
            let size = ByteCountFormatter.string(fromByteCount: summary.bytes, countStyle: .file)
            let what = urls.count == 1 ? L10n.text("「%@」", urls[0].lastPathComponent) : L10n.text("选中的 %@ 项", urls.count)
            let inside = summary.folders == 0 ? nil : L10n.text("%@ 个文件，%@ 个文件夹", summary.files, summary.folders)
            self.show(Notice(kind: .info, title: L10n.text("%@共 %@", what, size),
                             detail: inside, seconds: 6, isQueryResult: true))
        }
    }

    private func toggleHiddenItems(_ files: [FileSelection]) {
        inBackground(L10n.text("正在更改隐藏状态")) {
            var hidden = 0, visible = 0
            var failed: [Notice.Failure] = []
            for file in files {
                let url = file.sourceURL
                do {
                    guard try FileIdentity.read(url).sameFile(as: file.identity) else {
                        throw Problem(reason: L10n.text("文件和选中时不一样了，请重新选择"))
                    }
                    if try FileOps.toggleHidden(url) { hidden += 1 } else { visible += 1 }
                } catch {
                    failed.append((url.lastPathComponent, Problem(error)))
                }
            }
            return (hidden, visible, failed)
        } then: { hidden, visible, failed in
            guard failed.isEmpty else {
                return self.show(.failure(L10n.text("更改"), done: hidden + visible, failed))
            }
            let parts = [hidden > 0 ? L10n.text("已隐藏 %@ 项", hidden) : nil,
                         visible > 0 ? L10n.text("已取消隐藏 %@ 项", visible) : nil]
            self.show(.success, parts.compactMap { $0 }.joined(separator: L10n.text("，")),
                      hidden > 0 ? L10n.text("想再看到：小工具 → 切换显示隐藏文件") : nil)
        }
    }

    private func toggleHiddenFiles() {
        // 访达只在启动时读这项偏好，快捷键也不会改它。一起改掉，下次启动后才还是现在的样子
        let finder = "com.apple.finder" as CFString, key = "AppleShowAllFiles" as CFString
        CFPreferencesAppSynchronize(finder)
        let shown = CFPreferencesGetAppBooleanValue(key, finder, nil)
        CFPreferencesSetAppValue(key, !shown as CFBoolean, finder)
        CFPreferencesAppSynchronize(finder)

        // 右键菜单完全收起之前，按键会被它吃掉
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            let period: CGKeyCode = 47
            if FinderBridge.press(period, [.maskCommand, .maskShift], onlyIfActive: false) {
                // 用户自己也可能按过 ⇧⌘. ，这时偏好和眼前的不一致，所以不说现在是显示还是隐藏
                return self.show(.success, L10n.text("已切换显示隐藏文件"), L10n.text("在访达里按 ⇧⌘. 也可以"))
            }
            // 没有辅助功能权限，按不了键，只能重启访达让它重新读偏好
            self.work.async { _ = Shell.run("/usr/bin/killall", ["Finder"]) }
            self.show(.success, shown ? L10n.text("隐藏文件不再显示") : L10n.text("已显示隐藏文件"),
                      L10n.text("访达重启了一次。允许「辅助功能」后就不用重启"))
        }
    }

    // MARK: - 图片与 PDF

    private func convertImages(_ urls: [URL], payload: String?) {
        let request = ImageConvertRequest.decode(payload: payload) ?? ImageConvertRequest(preset: .jpg)
        let images = MediaFileClassifier.images(in: urls)
        guard !images.isEmpty else {
            return show(.attention, L10n.text("请先选中图片"), L10n.text("支持 JPG、PNG、HEIC、WebP、TIFF、BMP、GIF"))
        }
        recordLastImageChoice(preset: request.preset, quality: request.quality)
        let title = request.preset == .compressStandard || request.preset == .compressSmall
            ? L10n.text("正在压缩图片") : L10n.text("正在转换图片")
        inBackgroundWithProgress(title) { progress in
            MediaOps.convertImages(images, request: request) { completed, total in
                progress(total > 0 ? Double(completed) / Double(total) : 1)
            }
        } then: { result in
            self.handleImageConversionResult(result, request: request)
        }
    }

    private func handleImageConversionResult(_ result: ImageConversionResult,
                                             request: ImageConvertRequest) {
        let products = result.products
        let failed = result.failed
        let skipped = result.skipped
        var reasons = skipped.prefix(2).map { L10n.text("「%@」：%@", $0.source.lastPathComponent, $0.reason) }
        if skipped.count > reasons.count {
            reasons.append(L10n.text("另跳过 %@ 项", skipped.count - reasons.count))
        }
        let skipDetail = reasons.isEmpty ? nil : reasons.joined(separator: "\n")
        let undoID = result.undoID
        if !products.isEmpty { onStateChanged?() }

        if failed.isEmpty {
            if products.isEmpty {
                if skipped.isEmpty {
                    show(.attention, L10n.text("没有处理任何图片"))
                } else {
                    show(.attention, L10n.text("已跳过 %@ 张图片", skipped.count), skipDetail)
                }
                return
            }
            let title: String
            switch request.preset {
            case .jpg: title = L10n.text("已转换 %@ 张图片为 JPG", products.count)
            case .png: title = L10n.text("已转换 %@ 张图片为 PNG", products.count)
            case .heic: title = L10n.text("已转换 %@ 张图片为 HEIC", products.count)
            case .compressStandard: title = L10n.text("已压缩 %@ 张图片", products.count)
            case .compressSmall: title = L10n.text("已压缩 %@ 张图片", products.count)
            }
            let notice = Notice(kind: skipped.isEmpty ? .success : .attention, title: title, detail: skipDetail)
            show(undoable(notice, id: undoID))
            return
        }

        let verb = request.preset == .compressStandard || request.preset == .compressSmall ? L10n.text("压缩") : L10n.text("转换")
        var notice = Notice.failure(verb, done: products.count,
                                    failed.map { ($0.source.lastPathComponent, $0.problem) })
        notice = undoable(notice, id: undoID)
        if let skipDetail {
            notice.detail = [notice.detail, skipDetail].compactMap { $0 }.joined(separator: "\n")
        }
        show(notice)
    }

    func exportDelivery(_ state: DeliveryViewState, plan: DeliveryPlan, into folder: URL,
                        cancellation: DeliveryCancellation, onProgress: @escaping (Double) -> Void,
                        completion: @escaping (DeliveryReview, Result<DeliveryReceipt, Problem>) -> Void) {
        inBackgroundWithProgress(L10n.text("正在核对并导出交付清单"), onProgress: onProgress) { progress in
            var review = state.review
            do {
                let parent = try FileIdentity.read(folder)
                review = DeliveryInspector.inspect(review.items, previous: state.receipt?.review)
                let output = try plan.export(review, into: folder, parent: parent,
                                             cancellation: cancellation, progress: progress)
                let receipt = review.receipt(for: output, undo: .shared)
                return (review, Result<DeliveryReceipt, Problem>.success(receipt))
            } catch {
                if !cancellation.isCancelled {
                    review = DeliveryInspector.inspect(review.items, previous: state.receipt?.review)
                }
                return (review, .failure(Problem(error)))
            }
        } then: { review, result in
            completion(review, result)
            if case .success(let receipt) = result {
                let notice = Notice(kind: .success, title: L10n.text("已导出「%@」", receipt.url.lastPathComponent))
                self.show(self.undoable(notice, id: receipt.undoID))
            }
        }
    }

    private func mergePDFs(_ urls: [URL]) {
        let pdfs = MediaFileClassifier.pdfs(in: urls)
        guard pdfs.count >= 2 else {
            return show(.attention, L10n.text("至少要选两份 PDF 才能合并"))
        }
        inBackgroundWithProgress(L10n.text("正在合并 PDF")) { progress in
            MediaOps.mergePDFs(pdfs) { completed, total in
                progress(total > 0 ? Double(completed) / Double(total) : 1)
            }
        } then: { result in
            switch result {
            case .success(let merged):
                self.onStateChanged?()
                let notice = Notice(
                    kind: .success,
                    title: L10n.text("已合并 %@ 份 PDF", pdfs.count),
                    detail: L10n.text("共 %@ 页，原文件保留", merged.pageCount))
                self.show(self.undoable(notice, id: merged.undoID))
            case .failure(let problem):
                self.show(.failure, L10n.text("没能合并 PDF"), problem.reason)
                if problem.isPrivacyBlock { Dialogs.showPrivacyGuide(for: pdfs[0]) }
            }
        }
    }

    // MARK: - 批量改名通知闭环

    private func handleBatchRenameExecute(_ notification: Notification) {
        guard let data = notification.userInfo?["data"] as? Data,
              let request = try? JSONDecoder().decode(BatchRenameExecuteRequest.self, from: data) else {
            AppLog.write(L10n.text("批量改名请求读不懂，已忽略"))
            return
        }
        let jobID = begin(L10n.text("正在批量改名"))
        work.async {
            defer { DispatchQueue.main.async { self.end(jobID) } }
            let plan = request.makePlan()
            guard plan.canExecute else {
                let failed: [BatchRenameFinishPayload.FailedItem]
                if plan.changedCount == 0 {
                    failed = [.init(fileName: plan.items.first?.originalName ?? L10n.text("未选择文件"),
                                    reason: L10n.text("没有需要改名的文件"))]
                } else {
                    failed = plan.changedItems.map { item in
                        .init(fileName: item.originalName,
                              reason: item.conflict?.message ?? L10n.text("同批里有冲突，未执行"),
                              sourcePath: item.sourceURL.path)
                    }
                }
                self.postBatchRenameFinish(requestID: request.requestID, succeededCount: 0,
                                           failedItems: failed, privacyBlockedPath: nil,
                                           permissionDeniedFolder: nil)
                DispatchQueue.main.async {
                    self.show(.failure, L10n.text("没能批量改名"), failed.first?.reason ?? L10n.text("没有需要改名的文件"))
                }
                return
            }

            var lastProgress = ProcessInfo.processInfo.systemUptime
            let result = FileOps.executeBatchRename(plan, selection: request.files) { completed, total in
                let now = ProcessInfo.processInfo.systemUptime
                guard completed == total || now - lastProgress >= 0.08 else { return }
                lastProgress = now
                self.postBatchRenameProgress(requestID: request.requestID,
                                             completed: completed, total: total)
            }
            let failedItems = result.failed.map {
                BatchRenameFinishPayload.FailedItem(fileName: $0.source.lastPathComponent,
                                                    reason: $0.problem.reason, sourcePath: $0.source.path)
            }
            let effectiveFailedItems = failedItems.isEmpty && result.succeeded.isEmpty
                ? [BatchRenameFinishPayload.FailedItem(fileName: "", reason: L10n.text("没有需要改名的文件"))]
                : failedItems
            let privacyPath = result.privacyBlockedPath
            let permissionFolder = result.permissionDeniedFolder

            DispatchQueue.main.async {
                var undoID: String?
                if !result.succeeded.isEmpty {
                    let items = result.succeeded.map {
                        UndoCenter.RenameItem(oldURL: $0.source, newURL: $0.destination,
                                              identity: $0.identity, requestID: request.requestID)
                    }
                    undoID = UndoCenter.shared.record(.batchRename(items: items))
                    self.onStateChanged?()
                }
                self.postBatchRenameFinish(requestID: request.requestID,
                                           succeededCount: result.succeeded.count,
                                           failedItems: effectiveFailedItems,
                                           privacyBlockedPath: privacyPath,
                                           permissionDeniedFolder: permissionFolder,
                                           completed: result.succeeded.map { ($0.source.path, $0.destination.path) })
                if effectiveFailedItems.isEmpty {
                    let title = result.succeeded.count == 1
                        ? L10n.text("已改名「%@」", result.succeeded[0].destination.lastPathComponent)
                        : L10n.text("已改名 %@ 项", result.succeeded.count)
                    self.show(self.undoable(Notice(kind: .success, title: title), id: undoID))
                } else {
                    let failures = result.failed.map { ($0.source.lastPathComponent, $0.problem) }
                    var notice: Notice
                    if failures.isEmpty {
                        notice = Notice(kind: .failure, title: L10n.text("没能批量改名"),
                                        detail: effectiveFailedItems.first?.reason)
                    } else {
                        notice = Notice.failure(L10n.text("改名"), done: result.succeeded.count, failures)
                    }
                    notice = self.undoable(notice, id: undoID)
                    self.show(notice)
                    if let privacyPath {
                        Dialogs.showPrivacyGuide(for: URL(fileURLWithPath: privacyPath))
                    }
                }
            }
        }
    }

    private func postBatchRenameProgress(requestID: String, completed: Int, total: Int) {
        let payload = BatchRenameProgressPayload(requestID: requestID, completed: completed, total: total)
        guard let data = try? JSONEncoder().encode(payload) else { return }
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .srcBatchRenameProgress, object: nil,
                                            userInfo: ["data": data])
        }
    }

    private func postBatchRenameFinish(requestID: String, succeededCount: Int,
                                       failedItems: [BatchRenameFinishPayload.FailedItem],
                                       privacyBlockedPath: String?, permissionDeniedFolder: String?,
                                       completed: [(String, String)] = []) {
        let payload = BatchRenameFinishPayload(requestID: requestID, succeededCount: succeededCount,
                                               failedItems: failedItems,
                                               privacyBlockedPath: privacyBlockedPath,
                                               permissionDeniedFolder: permissionDeniedFolder)
        guard let data = try? JSONEncoder().encode(payload) else { return }
        let post = {
            NotificationCenter.default.post(name: .srcBatchRenameFinish, object: nil,
                                            userInfo: ["data": data,
                                                       "completedPaths": completed.map { $0.0 },
                                                       "completedDestinations": Dictionary(completed, uniquingKeysWith: { first, _ in first })])
        }
        if Thread.isMainThread { post() } else { DispatchQueue.main.async(execute: post) }
    }
}
