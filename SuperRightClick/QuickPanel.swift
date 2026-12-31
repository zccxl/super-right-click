import AppKit
import QuartzCore
import QuickLookThumbnailing
import UniformTypeIdentifiers

// MARK: - 快捷面板总控制器（纯 AppKit + QuartzCore，零 SwiftUI，空闲 0 CPU）

final class QuickPanelController {
    static let shared = QuickPanelController()

    private(set) var isVisible = false
    private var panel: QuickPrismPanel?
    private var generation: UInt64 = 0
    private var readAttempt: UInt64 = 0
    /// 读取访达并核对选区的最长等待，之后显示重试
    private static let readLimit: TimeInterval = 8
    private var openedAt: TimeInterval = 0

    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?
    private var workspaceObserver: NSObjectProtocol?

    func toggleFromHotKey() {
        let now = ProcessInfo.processInfo.systemUptime
        if isVisible {
            // 防 ⌥R 按住重复触发或 250ms 内误关
            if now - openedAt < 0.25 { return }
            dismiss()
        } else {
            HotKeyCenter.shared.markTriggered()
            show(anchorNearCursor: true)
        }
    }

    func showFromMenuBar() {
        show(anchorNearCursor: true)
    }

    func show(anchorNearCursor: Bool = true) {
        StatusBarController.shared.dismissPopover()
        dismiss()

        generation &+= 1
        let gen = generation
        openedAt = ProcessInfo.processInfo.systemUptime
        isVisible = true

        let config = ConfigStore.load()
        let undo = UndoCenter.shared.current
        let initial = QuickPanelContext.loading(
            generation: gen,
            config: config,
            cutPaths: [],
            undoTitle: undo?.title, undoID: undo?.id
        )

        let window = QuickPrismPanel(
            context: initial,
            openedAt: openedAt,
            onDismiss: { [weak self] in self?.dismiss() },
            onRetryContext: { [weak self] in self?.requestFinderContext(generation: gen) }
        )
        panel = window
        window.positionAndShow(nearCursor: anchorNearCursor)
        installDismissMonitors()

        // 先显示面板并挂接键盘监听，再异步读取访达选中项
        requestFinderContext(generation: gen)
    }

    private func requestFinderContext(generation gen: UInt64) {
        readAttempt &+= 1
        let attempt = readAttempt
        // 每次读取只认最先到的结果；关闭面板或重试之后，之前的结果作废
        let deliver: (QuickPanelContext?) -> Void = { [weak self] ctx in
            guard let self, self.isVisible, self.generation == gen, self.readAttempt == attempt else { return }
            self.readAttempt &+= 1
            if let ctx { self.panel?.applyContext(ctx) } else { self.panel?.readDidTimeOut() }
        }
        ActionServer.shared.readFinderContext(generation: gen) { ctx in
            DispatchQueue.main.async { deliver(ctx) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.readLimit) { deliver(nil) }
    }

    func dismiss() {
        removeDismissMonitors()
        isVisible = false
        guard let window = panel else { return }
        panel = nil
        FinderContextReader.shared.cancel()
        window.teardown()
        window.orderOut(nil)
    }

    private func installDismissMonitors() {
        removeDismissMonitors()
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.dismiss()
        }
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, let panel = self.panel else { return event }
            if event.window !== panel {
                self.dismiss()
            }
            return event
        }
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self, self.isVisible else { return }
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            // 只要切到访达与超右之外的其他 App 就立刻收起面板
            if let bid = app?.bundleIdentifier,
               bid != "com.apple.finder",
               bid != Bundle.main.bundleIdentifier {
                self.dismiss()
            }
        }
    }

    private func removeDismissMonitors() {
        if let globalMouseMonitor { NSEvent.removeMonitor(globalMouseMonitor); self.globalMouseMonitor = nil }
        if let localMouseMonitor { NSEvent.removeMonitor(localMouseMonitor); self.localMouseMonitor = nil }
        if let workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver)
            self.workspaceObserver = nil
        }
    }
}

// MARK: - 快捷面板主窗口（不让访达失活，立即接收全部物理按键）

/// 面板只展示汇总数据，切换预设和重绘时无需再遍历所有图片。
private struct ImagePreview {
    let totalBytes: Int64
    let originalBytes: Int64
    let firstOut: String
    let allNames: String

    init(_ estimates: [ImageEstimate]) {
        totalBytes = estimates.reduce(0) { $0 + $1.estimatedBytes }
        originalBytes = estimates.reduce(0) { $0 + $1.originalBytes }
        firstOut = estimates.first?.outputName ?? ""
        allNames = estimates.map(\.outputName).joined(separator: L10n.text("、"))
    }
}

private final class QuickPrismPanel: NSPanel {
    enum Mode: Equatable {
        case root
        case search
        case newFile
        case pathCopy
        case folderList(QuickKey) // .s / .c / .g
        case imageProcess
        case pdfMerge
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    private let onDismiss: () -> Void
    private let onRetryContext: () -> Void
    private let openedAt: TimeInterval

    private var context: QuickPanelContext
    private var mode: Mode = .root
    private var highlightedKey: QuickKey = .q
    private var missedMessage: String?
    private var isClosed = false

    // 等待访达
    private var pendingPreview: PendingPreview?
    private var isReadSlow = false
    private var slowHint: DispatchWorkItem?
    private weak var headerSubtitle: NSTextField?
    private weak var headerSize: NSTextField?
    private var sizeTask: Task<Void, Never>?

    // 目录：槽位在面板打开期间固定，后台查询结果只改变可用状态，不会让数字键换目标
    private var folderSlots: [FolderSlot]
    private var shownFolders: [String: FolderProbe.Status] = [:]
    private var confirming: UUID?
    private var needsFolderRedraw = false
    private var editorApp: OpenInApp?
    private var terminalApp: OpenInApp?

    // 二级视图状态
    private var searchQuery: String = ""
    private var focusedListIndex: Int = 0
    private var listRows: [PanelListRow] = []
    private weak var listHint: NSTextField?
    private var defaultListHint = ""
    private var selectedImagePreset: ImageProcessPreset = .jpg
    /// 这次打开面板后用滑块调过的档位
    private var imageQualities: [ImageProcessPreset: Double] = [:]
    private var imageEstimates: [ImageProcessPreset: ImagePreview] = [:]
    private var estimateTask: Task<Void, Never>?
    private var imageRows: [ImageProcessPreset: ChoiceRowView] = [:]
    private weak var imageQualitySlider: NSSlider?
    private weak var imageRunButton: PrismButton?
    private weak var imageQualityLabel: NSTextField?
    private weak var imageSizeLabel: NSTextField?
    private weak var imageDeltaLabel: NSTextField?
    private weak var imageNamesLabel: NSTextField?
    private var pdfItems: [PDFItemInfo] = []
    private var pdfCheck: UUID?
    private weak var pdfList: PDFListView?
    private weak var pdfListHeight: NSLayoutConstraint?
    private weak var pdfMetaLabel: NSTextField?
    private weak var pdfNameLabel: NSTextField?
    private weak var pdfMergeButton: PrismButton?
    private var newFileBaseName: String = L10n.text("新建Markdown")
    private var newFileSuffix: String = "md"

    // 视图与图层
    private var panelWidth: CGFloat = L10n.isChinese ? 476 : 536
    private let shadowMargin: CGFloat = 28
    private let shadowHost = PrismShadowHost(margin: 28, cornerRadius: 24)
    private let glass = PrismGlassView(cornerRadius: 24)
    private let edgeRefraction = EdgeRefractionLayer()
    private let pointerGlow = CAGradientLayer()
    private let lightPathView = LightPathOverlay()
    private let bodyHost = NSView()

    // 根视图动态引用（用于原地刷新光路与键帽高亮，不重建整棵树）
    private var keyButtons: [QuickKey: KeyCapView] = [:]
    private var gridContainer: NSView?
    private var keyHintLabel: NSTextField?
    private var thumbFanView: ThumbnailFanView?
    private var newFileField: IMEAwareTextField?
    private var newFileHintLabel: NSTextField?
    private var newFileCreateBtn: PrismButton?
    private var nameCheck: DispatchWorkItem?
    private var nameToken: UUID?
    private static let nameQueue = DispatchQueue(label: "com.zxl.superrightclick.name-preview", qos: .userInitiated)
    private var mouseTracker: NSTrackingArea?
    private var activeThumbRequests: [QLThumbnailGenerator.Request] = []
    private var thumbnails: [URL: (image: NSImage, isIcon: Bool)] = [:]
    private var showHiddenCached: Bool = QuickPrismPanel.readShowHiddenPref()

    init(context: QuickPanelContext,
         openedAt: TimeInterval,
         onDismiss: @escaping () -> Void,
         onRetryContext: @escaping () -> Void) {
        self.context = context
        self.openedAt = openedAt
        self.onDismiss = onDismiss
        self.onRetryContext = onRetryContext
        self.highlightedKey = context.recommendedKey
        self.selectedImagePreset = context.config.lastChoices.imagePreset
        self.folderSlots = context.config.quickPanelFolderSlots()
        self.editorApp = context.config.primaryApp(category: "editor")
        self.terminalApp = context.config.primaryApp(category: "terminal")

        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        if let visible = screen?.visibleFrame, visible.width <= 700 {
            self.panelWidth = 444
        }

        super.init(contentRect: NSRect(x: 0, y: 0, width: panelWidth + 56, height: 496),
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)

        level = .popUpMenu
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        acceptsMouseMovedEvents = true

        glass.accentHue = NSColor(srgbRed: 76 / 255, green: 216 / 255, blue: 255 / 255, alpha: 1)
        glass.translatesAutoresizingMaskIntoConstraints = false
        shadowHost.addSubview(glass)
        contentView = shadowHost

        // 鼠标跟随近边高光
        pointerGlow.type = .radial
        pointerGlow.startPoint = CGPoint(x: 0.08, y: 0.92)
        pointerGlow.endPoint = CGPoint(x: 0.45, y: 0.55)
        pointerGlow.colors = [
            NSColor(srgbRed: 111 / 255, green: 238 / 255, blue: 255 / 255, alpha: 0.24).cgColor,
            NSColor.clear.cgColor,
        ]
        glass.contentContainer.layer?.addSublayer(pointerGlow)

        // 顶部棱镜入射分光层
        edgeRefraction.translatesAutoresizingMaskIntoConstraints = false
        glass.contentContainer.addSubview(edgeRefraction)

        // 主内容宿主
        bodyHost.wantsLayer = true
        bodyHost.translatesAutoresizingMaskIntoConstraints = false
        glass.contentContainer.addSubview(bodyHost)

        // 导引光路覆盖层（不拦截鼠标）
        lightPathView.translatesAutoresizingMaskIntoConstraints = false
        glass.contentContainer.addSubview(lightPathView)

        let m = shadowMargin
        NSLayoutConstraint.activate([
            glass.widthAnchor.constraint(equalToConstant: panelWidth),
            glass.topAnchor.constraint(equalTo: shadowHost.topAnchor, constant: m),
            glass.bottomAnchor.constraint(equalTo: shadowHost.bottomAnchor, constant: -m),
            glass.leadingAnchor.constraint(equalTo: shadowHost.leadingAnchor, constant: m),
            glass.trailingAnchor.constraint(equalTo: shadowHost.trailingAnchor, constant: -m),

            edgeRefraction.topAnchor.constraint(equalTo: glass.contentContainer.topAnchor),
            edgeRefraction.leadingAnchor.constraint(equalTo: glass.contentContainer.leadingAnchor),
            edgeRefraction.trailingAnchor.constraint(equalTo: glass.contentContainer.trailingAnchor),
            edgeRefraction.heightAnchor.constraint(equalToConstant: 96),

            bodyHost.topAnchor.constraint(equalTo: glass.contentContainer.topAnchor),
            bodyHost.bottomAnchor.constraint(equalTo: glass.contentContainer.bottomAnchor),
            bodyHost.leadingAnchor.constraint(equalTo: glass.contentContainer.leadingAnchor),
            bodyHost.trailingAnchor.constraint(equalTo: glass.contentContainer.trailingAnchor),

            lightPathView.topAnchor.constraint(equalTo: glass.contentContainer.topAnchor),
            lightPathView.bottomAnchor.constraint(equalTo: glass.contentContainer.bottomAnchor),
            lightPathView.leadingAnchor.constraint(equalTo: glass.contentContainer.leadingAnchor),
            lightPathView.trailingAnchor.constraint(equalTo: glass.contentContainer.trailingAnchor),
        ])

        setAccessibilityRole(.popover)
        setAccessibilityLabel(L10n.text("超右快捷面板"))

        if context.isLoading { beginWaiting() }
        checkFolders()
        rebuildUI()
        installPointerTracking()
    }

    func teardown() {
        isClosed = true
        confirming = nil
        slowHint?.cancel()
        sizeTask?.cancel()
        nameCheck?.cancel()
        stopImagePreview()
        cancelThumbnails()
        if let mouseTracker {
            glass.removeTrackingArea(mouseTracker)
            self.mouseTracker = nil
        }
        keyButtons.removeAll()
        listRows.removeAll()
        gridContainer = nil
        thumbFanView = nil
        newFileField = nil
    }

    func positionAndShow(nearCursor: Bool) {
        shadowHost.layoutSubtreeIfNeeded()
        let size = shadowHost.fittingSize
        let cardSize = NSSize(width: panelWidth, height: max(280, size.height - shadowMargin * 2))

        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        let visible = (screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)).insetBy(dx: 12, dy: 12)

        var cardX: CGFloat
        var cardY: CGFloat
        if nearCursor {
            // 鼠标尖在面板左外侧 12pt、距上沿约 25pt
            cardX = mouse.x + 12
            if cardX + cardSize.width > visible.maxX {
                cardX = mouse.x - 12 - cardSize.width
            }
            cardY = mouse.y + 25 - cardSize.height
        } else {
            cardX = visible.midX - cardSize.width / 2
            cardY = visible.midY - cardSize.height / 2
        }
        cardX = max(visible.minX, min(cardX, visible.maxX - cardSize.width))
        cardY = max(visible.minY, min(cardY, visible.maxY - cardSize.height))

        let fullFrame = NSRect(x: cardX - shadowMargin, y: cardY - shadowMargin,
                               width: cardSize.width + shadowMargin * 2,
                               height: cardSize.height + shadowMargin * 2)

        // 选区回填或快速按键会改变面板高度，避免入场动画覆盖新布局。
        setFrame(fullFrame, display: true)
        alphaValue = 0
        makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = PrismStyle.reduceMotion ? 0.10 : 0.155
            animator().alphaValue = 1
        }
        DispatchQueue.main.async { [weak self] in
            self?.updateLightPath()
        }
    }

    private func resizeKeepingTop() {
        shadowHost.layoutSubtreeIfNeeded()
        let size = shadowHost.fittingSize
        let cardHeight = max(240, size.height - shadowMargin * 2)
        let currentCard = frame.insetBy(dx: shadowMargin, dy: shadowMargin)
        let screen = self.screen ?? NSScreen.main
        let visible = (screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)).insetBy(dx: 12, dy: 12)

        var newY = currentCard.maxY - cardHeight
        newY = max(visible.minY, min(newY, visible.maxY - cardHeight))
        let newCard = NSRect(x: currentCard.minX, y: newY, width: panelWidth, height: cardHeight)
        setFrame(newCard.insetBy(dx: -shadowMargin, dy: -shadowMargin), display: true)
        updatePointerGlowFrame()
        updateLightPath()
    }

    // MARK: - 等待访达与上下文回填

    private func beginWaiting() {
        pendingPreview = nil
        isReadSlow = false
        slowHint?.cancel()
        let hint = DispatchWorkItem { [weak self] in
            guard let self, self.context.isLoading else { return }
            self.isReadSlow = true
            self.headerSubtitle?.stringValue = self.waitingText
        }
        slowHint = hint
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: hint)
    }

    private var waitingText: String {
        switch pendingPreview {
        case .key(let key): return L10n.text("已记下 %@，读取完成后打开", key.rawValue)
        case .search: return L10n.text("已记下搜索，读取完成后打开")
        case .delivery: return L10n.text("已记下 J，读取完成后打开交付清单")
        case nil: return isReadSlow ? L10n.text("访达响应较慢，仍在等待，按 Esc 取消") : L10n.text("可以先按要打开的功能键")
        }
    }

    private var readFailureText: String {
        switch context.readFailure {
        case .timedOut: return L10n.text("访达没有及时回应，按 R 重试")
        case .unreadable: return L10n.text("访达没有给出可用的结果，按 R 重试")
        case .permissionDenied, nil: return L10n.text("请检查访达自动化权限，按 R 重试")
        }
    }

    /// 等待期间只记最后一个打开预览的键。移动、删除、粘贴等要等看到选中项以后再按。
    private func remember(_ preview: PendingPreview) {
        pendingPreview = preview
        missedMessage = nil
        headerSubtitle?.stringValue = waitingText
        keyHintLabel?.stringValue = waitingText
        keyHintLabel?.textColor = PrismStyle.muted(dark: PrismStyle.isDark(glass.effectiveAppearance))
        announce(waitingText)
    }

    private func handleKeyWhileWaiting(_ keyCode: UInt16) {
        if case .search(let query)? = pendingPreview {
            if keyCode == 51 { remember(.search(String(query.dropLast()))) }
            else if keyCode == 49 { remember(.search(query + " ")) }
            else if let letter = Self.asciiCharFrom(keyCode: keyCode) { remember(.search(query + String(letter))) }
            return
        }
        if keyCode == 49 {
            remember(.search(""))
        } else if keyCode == 38 {
            remember(.delivery)
        } else if let key = QuickKey.from(keyCode: keyCode) {
            executeKey(key, shift: false)
        } else if Self.digitFrom(keyCode: keyCode) != nil || keyCode == 36 || keyCode == 76 {
            indicateUnavailable(key: nil, reason: L10n.text("读取完成后再按一次"))
        }
    }

    func readDidTimeOut() {
        var failed = context
        failed.isLoading = false
        failed.timedOut = true
        failed.readFailure = .timedOut
        applyContext(failed)
    }

    func applyContext(_ ctx: QuickPanelContext) {
        guard !isClosed else { return }
        slowHint?.cancel()
        let old = context.config
        context = ctx
        let config = ctx.config
        if config.folders != old.folders || config.lastChoices.recentFolderPaths != old.lastChoices.recentFolderPaths {
            folderSlots = config.quickPanelFolderSlots()
            checkFolders()
        }
        if config.openInApps != old.openInApps || config.primaryEditorID != old.primaryEditorID
            || config.primaryTerminalID != old.primaryTerminalID {
            editorApp = config.primaryApp(category: "editor")
            terminalApp = config.primaryApp(category: "terminal")
        }
        selectedImagePreset = config.lastChoices.imagePreset
        imageQualities.removeAll()
        highlightedKey = ctx.recommendedKey
        missedMessage = nil
        let pending = pendingPreview
        pendingPreview = nil

        if mode == .root { rebuildUI() }
        guard !ctx.timedOut else { return }
        loadSelectionSize()
        switch pending {
        case .key(let key):
            executeKey(key, shift: false)
        case .search(let query):
            searchQuery = query
            enterMode(.search)
        case .delivery:
            openDelivery()
        case nil:
            break
        }
    }

    /// 选区先显示，大小在后台逐项算完再补上
    private func loadSelectionSize() {
        sizeTask?.cancel()
        guard context.totalBytes == nil, !context.isBlank else { return }
        let urls = context.selection
        sizeTask = Task { @MainActor [weak self] in
            let work = Task.detached(priority: .userInitiated) { FinderContextReader.totalBytes(of: urls) }
            let bytes = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled, let self, !self.isClosed, let bytes else { return }
            self.context.totalBytes = bytes
            self.showSelectionSize()
            if self.mode == .imageProcess { self.updateImageLabels() }
        }
    }

    private func showSelectionSize() {
        let bytes = context.totalBytes ?? 0
        headerSize?.stringValue = "· \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))"
        headerSize?.isHidden = bytes <= 0
    }

    // MARK: - 目录可用状态与执行前核实

    private func checkFolders() {
        // 最近用过但暂时没排进数字带的目录也要查，磁盘重新接上后下次打开才会回来
        let paths = Set(context.config.folders.filter(\.isEnabled).map(\.path)
            + folderSlots.compactMap { $0.folder?.path } + context.config.lastChoices.recentFolderPaths)
        for path in paths where shownFolders[path] == nil {
            shownFolders[path] = FolderProbe.shared.status(path)
        }
        FolderProbe.shared.refresh(Array(paths)) { [weak self] path, status in
            guard let self, !self.isClosed else { return }
            let wasMissing = self.shownFolders[path]?.isMissing == true
            self.shownFolders[path] = status
            if wasMissing != status.isMissing { self.redrawFolders() }
        }
    }

    private func isMissing(_ folder: FolderItem) -> Bool {
        shownFolders[folder.path]?.isMissing == true
    }

    /// 几个目录往往前后脚查完，合并成一次重绘
    private func redrawFolders() {
        guard !needsFolderRedraw else { return }
        needsFolderRedraw = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.needsFolderRedraw = false
            guard !self.isClosed else { return }
            switch self.mode {
            case .root, .folderList: self.rebuildUI()
            default: break
            }
        }
    }

    /// 动手前在后台再查一次。目标不在了，或同一路径已经换成另一个文件夹，就留在面板里，不执行。
    private func confirmFolder(_ folder: FolderItem, then run: @escaping () -> Void) {
        guard confirming == nil else { return }
        let token = UUID()
        confirming = token
        let shown = shownFolders[folder.path]
        let finish: (FolderProbe.Status?) -> Void = { [weak self] status in
            guard let self, !self.isClosed, self.confirming == token else { return }
            self.confirming = nil
            if let status { self.shownFolders[folder.path] = status }
            let problem: String
            if status == nil {
                problem = L10n.text("「%@」没有响应，请稍后再试", folder.name)
            } else if status?.isMissing == true {
                problem = L10n.text("「%@」未连接，请接入磁盘后再试", folder.name)
            } else if let shown, shown != status {
                problem = shown.isMissing ? L10n.text("「%@」已可用，再按一次确认", folder.name)
                    : L10n.text("「%@」已换成另一个文件夹，再按一次确认", folder.name)
            } else {
                return run()
            }
            self.missedMessage = problem
            self.rebuildUI()
            self.announce(problem)
        }
        FolderProbe.shared.refresh([folder.path]) { _, status in finish(status) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, self.confirming == token else { return }
            self.showHint(L10n.text("正在确认「%@」…", folder.name), warn: false)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { finish(nil) }
    }

    // MARK: - 鼠标跟随高光

    private func installPointerTracking() {
        let area = NSTrackingArea(rect: glass.bounds,
                                  options: [.mouseMoved, .activeAlways, .inVisibleRect],
                                  owner: self)
        glass.addTrackingArea(area)
        mouseTracker = area
        updatePointerGlowFrame()
    }

    private func updatePointerGlowFrame() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pointerGlow.frame = glass.contentContainer.bounds
        pointerGlow.isHidden = PrismStyle.reduceTransparency
        CATransaction.commit()
    }

    override func mouseMoved(with event: NSEvent) {
        guard !PrismStyle.reduceTransparency else { return }
        let pt = glass.contentContainer.convert(event.locationInWindow, from: nil)
        let b = glass.contentContainer.bounds
        guard b.width > 1 && b.height > 1 else { return }
        let nx = min(max(pt.x / b.width, 0), 1)
        let ny = min(max(pt.y / b.height, 0), 1)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pointerGlow.startPoint = CGPoint(x: nx, y: ny)
        pointerGlow.endPoint = CGPoint(x: min(1, nx + 0.36), y: max(0, ny - 0.34))
        CATransaction.commit()
    }

    // MARK: - 视图重建路由

    private func rebuildUI() {
        cancelThumbnails()
        for sub in bodyHost.subviews { sub.removeFromSuperview() }
        keyButtons.removeAll()
        gridContainer = nil
        keyHintLabel = nil
        thumbFanView = nil
        newFileField = nil
        newFileHintLabel = nil
        newFileCreateBtn = nil
        listRows.removeAll()

        let dark = PrismStyle.isDark(glass.effectiveAppearance)
        edgeRefraction.isSubView = (mode != .root)
        edgeRefraction.isHidden = PrismStyle.reduceTransparency
        lightPathView.isHidden = (mode != .root)

        let rootView: NSView
        switch mode {
        case .root:
            rootView = buildRootView(dark: dark)
        case .search:
            rootView = buildSearchView(dark: dark)
        case .newFile:
            rootView = buildNewFileView(dark: dark)
        case .pathCopy:
            rootView = buildPathCopyView(dark: dark)
        case .folderList(let key):
            rootView = buildFolderListView(key: key, dark: dark)
        case .imageProcess:
            rootView = buildImageProcessView(dark: dark)
        case .pdfMerge:
            rootView = buildPDFMergeView(dark: dark)
        }

        rootView.translatesAutoresizingMaskIntoConstraints = false
        bodyHost.addSubview(rootView)
        let sidePad: CGFloat = panelWidth <= 450 ? 12 : 14
        NSLayoutConstraint.activate([
            rootView.topAnchor.constraint(equalTo: bodyHost.topAnchor),
            rootView.bottomAnchor.constraint(equalTo: bodyHost.bottomAnchor, constant: -12),
            rootView.leadingAnchor.constraint(equalTo: bodyHost.leadingAnchor, constant: sidePad),
            rootView.trailingAnchor.constraint(equalTo: bodyHost.trailingAnchor, constant: -sidePad),
        ])

        resizeKeepingTop()
        if let first = listRows.first, first.enclosingScrollView != nil {
            shadowHost.layoutSubtreeIfNeeded()
            // 连同列表边框一起露出来
            let focusedRow = listRows.indices.contains(focusedListIndex) ? listRows[focusedListIndex] : first
            focusedRow.scrollToVisible(focusedRow.bounds.insetBy(dx: 0, dy: -6))
        }
        if mode == .pdfMerge {
            shadowHost.layoutSubtreeIfNeeded()
            pdfList?.showFocused()
        }
        if mode == .root { loadThumbnailsAsync() }

        if mode == .newFile, let field = newFileField {
            makeFirstResponder(field)
            field.selectStemOnly()
        } else {
            makeFirstResponder(self)
        }
    }

    // MARK: - S1 根面板

    private func buildRootView(dark: Bool) -> NSView {
        let container = NSStackView()
        container.orientation = .vertical
        container.alignment = .leading
        container.spacing = 0
        let contentW = panelWidth - (panelWidth <= 450 ? 24 : 28)

        // 1. 顶部上下文头（76pt）
        let header = buildHeaderView(dark: dark, width: contentW)
        container.addArrangedSubview(header)

        // 2. 1-5 目录数字带说明行（24pt）+ 5 格目录带（58pt）
        let modeHint = buildModeHintRow(dark: dark, width: contentW)
        container.addArrangedSubview(modeHint)

        let numStrip = buildFolderNumberStrip(dark: dark, width: contentW)
        container.addArrangedSubview(numStrip)
        container.setCustomSpacing(11, after: numStrip)

        // 3. 3×5 左手 15 键网格
        let grid = buildKeyGrid(dark: dark, width: contentW)
        gridContainer = grid
        container.addArrangedSubview(grid)
        container.setCustomSpacing(11, after: grid)

        if hasDeliveryFiles || DeliveryController.shared.summary != nil {
            let title = hasDeliveryFiles ? L10n.text("加入交付清单") : L10n.text("打开交付清单…")
            let button = PrismButton(title: "J   " + title, target: self, action: #selector(openDelivery))
            let detail = NSTextField(labelWithString: DeliveryController.shared.panelSummary ?? L10n.text("PDF 与图片可混排"))
            detail.font = .systemFont(ofSize: 11.5, weight: .medium)
            detail.textColor = PrismStyle.muted(dark: dark)
            detail.lineBreakMode = .byTruncatingMiddle
            detail.alignment = .right
            detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let row = NSStackView(views: [button, detail])
            row.spacing = 10
            row.widthAnchor.constraint(equalToConstant: contentW).isActive = true
            container.addArrangedSubview(row)
            container.setCustomSpacing(8, after: row)
        }

        // 4. 底部状态栏（1pt 分隔线 + 31pt）
        let footer = buildRootFooter(dark: dark, width: contentW)
        container.addArrangedSubview(footer)

        return container
    }

    private func buildHeaderView(dark: Bool, width: CGFloat) -> NSView {
        let header = NSView()
        header.translatesAutoresizingMaskIntoConstraints = false
        header.widthAnchor.constraint(equalToConstant: width).isActive = true
        header.heightAnchor.constraint(equalToConstant: 76).isActive = true

        let fan = ThumbnailFanView(urls: Array(context.selection.prefix(3)))
        fan.translatesAutoresizingMaskIntoConstraints = false
        thumbFanView = fan

        let titleText: String
        let subtitleText: String

        if context.isLoading {
            titleText = L10n.text("正在读取访达选中项…")
            subtitleText = waitingText
        } else if context.timedOut {
            titleText = L10n.text("未能读取访达选中项")
            subtitleText = readFailureText
        } else if context.isBlank {
            titleText = context.workingFolder?.lastPathComponent ?? L10n.text("桌面")
            subtitleText = L10n.text("在此处新建，或打开常用目录")
        } else {
            let count = context.selection.count
            if isAllImages {
                titleText = L10n.text("已选 %@ 张图片", count)
            } else if isAllPDFs {
                titleText = L10n.text("已选 %@ 份 PDF", count)
            } else if isAllZips {
                titleText = L10n.text("已选 %@ 个压缩包", count)
            } else {
                titleText = L10n.text("已选 %@ 项", count)
            }
            subtitleText = context.workingFolder?.lastPathComponent ?? L10n.text("访达")
        }

        let titleLabel = NSTextField(labelWithString: titleText)
        titleLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        titleLabel.textColor = PrismStyle.ink(dark: dark)
        titleLabel.lineBreakMode = .byTruncatingMiddle
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let titleRow = NSStackView(views: [titleLabel])
        titleRow.orientation = .horizontal
        titleRow.alignment = .firstBaseline
        titleRow.spacing = 6
        if !context.isBlank {
            let sz = NSTextField(labelWithString: "")
            sz.font = .systemFont(ofSize: 12, weight: .regular)
            sz.textColor = PrismStyle.muted(dark: dark)
            sz.setContentHuggingPriority(.required, for: .horizontal)
            titleRow.addArrangedSubview(sz)
            headerSize = sz
            showSelectionSize()
        }

        let subRow = NSStackView()
        subRow.orientation = .horizontal
        subRow.alignment = .centerY
        subRow.spacing = 5
        if !context.isBlank && !context.isLoading && !context.timedOut {
            let fIcon = NSImageView(image: MenuIconFactory.prismIcon("folder", size: 13, isDark: dark))
            fIcon.translatesAutoresizingMaskIntoConstraints = false
            fIcon.widthAnchor.constraint(equalToConstant: 13).isActive = true
            fIcon.heightAnchor.constraint(equalToConstant: 13).isActive = true
            subRow.addArrangedSubview(fIcon)
        }
        let subLabel = NSTextField(labelWithString: subtitleText)
        subLabel.font = .systemFont(ofSize: 12)
        subLabel.textColor = context.timedOut ? PrismStyle.warn(dark: dark) : PrismStyle.muted(dark: dark)
        subLabel.lineBreakMode = .byTruncatingMiddle
        subLabel.toolTip = subtitleText
        headerSubtitle = subLabel
        subRow.addArrangedSubview(subLabel)

        let textCol = NSStackView(views: [titleRow, subRow])
        textCol.orientation = .vertical
        textCol.alignment = .leading
        textCol.spacing = 3
        textCol.translatesAutoresizingMaskIntoConstraints = false

        let searchBtn = SearchPillButton(dark: dark) { [weak self] in
            self?.handlePhysicalKey(keyCode: 49, shift: false, option: false, command: false)
        }
        searchBtn.translatesAutoresizingMaskIntoConstraints = false

        header.addSubview(fan)
        header.addSubview(textCol)
        header.addSubview(searchBtn)

        NSLayoutConstraint.activate([
            fan.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 4),
            fan.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            fan.widthAnchor.constraint(equalToConstant: 67),
            fan.heightAnchor.constraint(equalToConstant: 44),

            searchBtn.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -2),
            searchBtn.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            searchBtn.heightAnchor.constraint(equalToConstant: 32),

            textCol.leadingAnchor.constraint(equalTo: fan.trailingAnchor, constant: 12),
            textCol.trailingAnchor.constraint(lessThanOrEqualTo: searchBtn.leadingAnchor, constant: -8),
            textCol.centerYAnchor.constraint(equalTo: header.centerYAnchor),
        ])
        return header
    }

    private func buildModeHintRow(dark: Bool, width: CGFloat) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.widthAnchor.constraint(equalToConstant: width).isActive = true
        row.heightAnchor.constraint(equalToConstant: 24).isActive = true

        let left = NSTextField(labelWithString: context.isBlank ? L10n.text("打开目录 →") : L10n.text("移动到 →"))
        left.font = .systemFont(ofSize: 12, weight: .semibold)
        left.textColor = PrismStyle.ink(dark: dark)
        left.translatesAutoresizingMaskIntoConstraints = false

        let right = NSTextField(labelWithString: L10n.text("1、2 最近使用 · 3–5 固定"))
        right.font = .systemFont(ofSize: 11)
        right.textColor = PrismStyle.dim(dark: dark)
        right.translatesAutoresizingMaskIntoConstraints = false

        row.addSubview(left)
        row.addSubview(right)
        NSLayoutConstraint.activate([
            left.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 3),
            left.centerYAnchor.constraint(equalTo: row.centerYAnchor, constant: -2),
            right.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -3),
            right.centerYAnchor.constraint(equalTo: row.centerYAnchor, constant: -2),
        ])
        return row
    }

    private func buildFolderNumberStrip(dark: Bool, width: CGFloat) -> NSView {
        let strip = NSView()
        strip.wantsLayer = true
        strip.layer?.cornerRadius = 14
        strip.layer?.cornerCurve = .continuous
        strip.layer?.backgroundColor = PrismStyle.shade(dark: dark).cgColor
        strip.layer?.borderColor = PrismStyle.line(dark: dark).cgColor
        strip.layer?.borderWidth = 1
        strip.translatesAutoresizingMaskIntoConstraints = false
        strip.widthAnchor.constraint(equalToConstant: width).isActive = true
        strip.heightAnchor.constraint(equalToConstant: 56).isActive = true

        let slots = folderSlots
        // 第一格稍宽（约 +25%），方便长目录名完整可读
        let weights: [CGFloat] = [1.28, 0.88, 1.0, 1.0, 0.84]
        let totalWeight = weights.reduce(0, +)
        let innerW = width - 8
        var cursorX: CGFloat = 4

        for (idx, slot) in slots.enumerated() {
            let slotW = (innerW * weights[idx] / totalWeight).rounded()
            let cell = FolderSlotView(slot: slot, isMissing: slot.folder.map(isMissing) ?? false, dark: dark) { [weak self] in
                self?.triggerFolderSlot(idx)
            }
            cell.frame = NSRect(x: cursorX, y: 4, width: slotW, height: 48)
            strip.addSubview(cell)

            if idx > 0 {
                let sep = NSView(frame: NSRect(x: cursorX, y: 12.5, width: 1, height: 31))
                sep.wantsLayer = true
                sep.layer?.backgroundColor = PrismStyle.line(dark: dark).cgColor
                strip.addSubview(sep)
            }
            cursorX += slotW
        }
        return strip
    }

    private func buildKeyGrid(dark: Bool, width: CGFloat) -> NSView {
        let gap: CGFloat = panelWidth <= 450 ? 6 : 7
        let keyH: CGFloat = panelWidth <= 450 ? 66 : 68
        let keyW = ((width - gap * 4) / 5.0).rounded(.down)
        let gridH = keyH * 3 + gap * 2

        let grid = NSView()
        grid.wantsLayer = true
        grid.translatesAutoresizingMaskIntoConstraints = false
        grid.widthAnchor.constraint(equalToConstant: width).isActive = true
        grid.heightAnchor.constraint(equalToConstant: gridH).isActive = true

        for (rIdx, row) in QuickKey.rows.enumerated() {
            for (cIdx, key) in row.enumerated() {
                let x = CGFloat(cIdx) * (keyW + gap)
                // AppKit 坐标自下而上，第 0 排在最顶部
                let y = CGFloat(2 - rIdx) * (keyH + gap)
                let iconID = iconID(for: key)
                let title = shortTitle(for: key)
                let doubleTapNote = doubleTapBadge(for: key)
                let reason = unavailableReason(for: key)
                let isEnabled = (reason == nil)
                let isActive = isEnabled && (highlightedKey == key)

                let cap = KeyCapView(
                    key: key,
                    iconID: iconID,
                    title: title,
                    doubleTapNote: doubleTapNote,
                    enabled: isEnabled,
                    active: isActive,
                    dark: dark,
                    onHover: { [weak self] in self?.focusKey(key) },
                    onTap: { [weak self] in self?.executeKey(key, shift: NSEvent.modifierFlags.contains(.shift)) }
                )
                cap.frame = NSRect(x: x, y: y, width: keyW, height: keyH)
                cap.setAccessibilityLabel(L10n.text("%@，%@", key.rawValue, title) + (doubleTapNote.map { L10n.text("，%@", $0) } ?? "") + (reason.map { L10n.text("，不可用：%@", $0) } ?? ""))
                grid.addSubview(cap)
                keyButtons[key] = cap
            }
        }
        return grid
    }

    private func buildRootFooter(dark: Bool, width: CGFloat) -> NSView {
        let wrap = NSView()
        wrap.translatesAutoresizingMaskIntoConstraints = false
        wrap.widthAnchor.constraint(equalToConstant: width).isActive = true
        wrap.heightAnchor.constraint(equalToConstant: 32).isActive = true

        let divider = NSView()
        divider.wantsLayer = true
        divider.layer?.backgroundColor = PrismStyle.line(dark: dark).cgColor
        divider.translatesAutoresizingMaskIntoConstraints = false
        wrap.addSubview(divider)

        let undoBtn = FooterUndoButton(
            text: context.undoTitle.map { L10n.text("撤销%@", $0) } ?? L10n.text("没有可撤销的操作"),
            enabled: context.undoTitle != nil,
            dark: dark
        ) { [weak self] in
            self?.executeKey(.z, shift: false)
        }
        undoBtn.translatesAutoresizingMaskIntoConstraints = false
        wrap.addSubview(undoBtn)

        let hint = NSTextField(labelWithString: footerHintText(for: highlightedKey))
        hint.font = .systemFont(ofSize: 11.5, weight: .medium)
        hint.alignment = .right
        hint.textColor = (missedMessage != nil || unavailableReason(for: highlightedKey) != nil)
            ? PrismStyle.warn(dark: dark)
            : PrismStyle.muted(dark: dark)
        hint.lineBreakMode = .byTruncatingTail
        hint.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        hint.translatesAutoresizingMaskIntoConstraints = false
        keyHintLabel = hint
        wrap.addSubview(hint)

        NSLayoutConstraint.activate([
            divider.topAnchor.constraint(equalTo: wrap.topAnchor),
            divider.leadingAnchor.constraint(equalTo: wrap.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: wrap.trailingAnchor),
            divider.heightAnchor.constraint(equalToConstant: 1),

            undoBtn.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: 2),
            undoBtn.centerYAnchor.constraint(equalTo: wrap.centerYAnchor, constant: 4),
            undoBtn.trailingAnchor.constraint(lessThanOrEqualTo: hint.leadingAnchor, constant: -10),

            hint.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -2),
            hint.centerYAnchor.constraint(equalTo: wrap.centerYAnchor, constant: 4),
        ])
        return wrap
    }

    // MARK: - 光路更新（棱镜从左侧入射拐入当前高亮键底边中心）

    private func focusKey(_ key: QuickKey) {
        guard mode == .root else { return }
        if highlightedKey == key && missedMessage == nil { return }
        missedMessage = nil
        highlightedKey = key
        let dark = PrismStyle.isDark(glass.effectiveAppearance)
        for (k, btn) in keyButtons {
            let enabled = unavailableReason(for: k) == nil
            btn.setActive(enabled && k == key)
        }
        if let hint = keyHintLabel {
            hint.stringValue = footerHintText(for: key)
            hint.textColor = unavailableReason(for: key) != nil
                ? PrismStyle.warn(dark: dark)
                : PrismStyle.muted(dark: dark)
        }
        updateLightPath()
    }

    private func updateLightPath() {
        guard mode == .root,
              let activeBtn = keyButtons[highlightedKey],
              unavailableReason(for: highlightedKey) == nil,
              let grid = gridContainer else {
            lightPathView.clear()
            return
        }
        let btnRectInOverlay = lightPathView.convert(activeBtn.bounds, from: activeBtn)
        let gridRectInOverlay = lightPathView.convert(grid.bounds, from: grid)
        let dark = PrismStyle.isDark(glass.effectiveAppearance)
        let tone = MenuIconFactory.primaryTone(for: iconID(for: highlightedKey))
        let tint = tone.color(dark: dark)

        glass.accentHue = tone.rayColor
        lightPathView.update(
            panelHeight: lightPathView.bounds.height,
            gridMinX: gridRectInOverlay.minX,
            targetRect: btnRectInOverlay,
            tint: tint,
            dark: dark
        )
    }

    // MARK: - 动作元数据与连按副标签

    private func iconID(for key: QuickKey) -> String {
        switch key {
        case .q: return "path"
        case .w: return "new"
        case .e: return "cursor"
        case .r: return "rename"
        case .t: return "term"
        case .a: return isAllZips ? "unzip" : "zip"
        case .s: return "move"
        case .d: return "trash"
        case .f: return isPDFMode ? "pdf" : "photo"
        case .g: return "dirs"
        case .z: return "undo"
        case .x: return "cut"
        case .c: return "copyto"
        case .v: return "paste"
        case .b: return "eye"
        }
    }

    private func shortTitle(for key: QuickKey) -> String {
        switch key {
        case .q: return L10n.text("复制路径")
        case .w: return L10n.text("新建文件")
        case .e: return editorApp?.name ?? L10n.text("编辑器")
        case .r: return L10n.text("批量改名")
        case .t: return terminalApp?.name ?? L10n.text("终端")
        case .a: return isAllZips ? L10n.text("解压") : L10n.text("压缩")
        case .s: return L10n.text("移动到…")
        case .d: return L10n.text("移到废纸篓")
        case .f: return isPDFMode ? L10n.text("合并 PDF") : L10n.text("图片和 PDF")
        case .g: return L10n.text("常用目录")
        case .z: return L10n.text("撤销上一步")
        case .x: return L10n.text("剪切")
        case .c: return L10n.text("复制到…")
        case .v: return L10n.text("粘贴到此处")
        case .b: return showHiddenCached ? L10n.text("隐藏隐形项") : L10n.text("显示隐藏文件")
        }
    }

    /// 融合用户拍板的实用亮点：在支持连按的 5 颗键（Q/S/C/G/F）的键帽上克制展示连按结果
    private func doubleTapBadge(for key: QuickKey) -> String? {
        let last = context.config.lastChoices
        switch key {
        case .q:
            let short: String = switch last.pathFormat {
            case .shell: L10n.isChinese ? L10n.text("终端") : "Shell"
            case .tilde: L10n.text("~简写")
            case .markdown: "MD"
            case .absolute: L10n.text("完整")
            }
            return L10n.text("连按→%@", short)
        case .f:
            if isPDFMode { return L10n.text("回车合并") }
            let short: String = switch last.imagePreset {
            case .jpg: "JPG"
            case .png: "PNG"
            case .heic: "HEIC"
            case .compressStandard: L10n.text("压缩")
            case .compressSmall: L10n.text("小图")
            }
            return L10n.text("连按→%@", short)
        case .s:
            return doubleTapFolder(for: .s).map { L10n.text("连按→%@", abbreviate($0.name)) }
        case .c:
            return doubleTapFolder(for: .c).map { L10n.text("连按→%@", abbreviate($0.name)) }
        case .g:
            return doubleTapFolder(for: .g).map { L10n.text("连按→%@", abbreviate($0.name)) }
        default:
            return nil
        }
    }

    private func abbreviate(_ name: String) -> String {
        let limit = L10n.isChinese ? 4 : 9
        if name.count <= limit { return name }
        return String(name.prefix(limit - 1)) + "…"
    }

    private func lastFolderPath(for key: QuickKey) -> String? {
        switch key {
        case .s: return context.config.lastChoices.moveFolderPath
        case .c: return context.config.lastChoices.copyFolderPath
        case .g: return context.config.lastChoices.openFolderPath
        default: return nil
        }
    }

    /// 连按 S / C / G 的目标，只会是上次用过的那个目录。不可用时返回 nil，不拿别的目录顶替。
    private func doubleTapFolder(for key: QuickKey) -> FolderItem? {
        context.config.folderItem(forPath: lastFolderPath(for: key)).flatMap { isMissing($0) ? nil : $0 }
    }

    private var isAllImages: Bool {
        context.selectionKind == .images
    }

    private var isAllPDFs: Bool {
        context.selectionKind == .pdfs
    }

    private var canMergePDFs: Bool { context.pdfs.count >= 2 }

    /// 选区里有图片时先进图片处理，那里也能转去合并 PDF
    private var isPDFMode: Bool { context.images.isEmpty && canMergePDFs }

    private var isAllZips: Bool {
        context.selectionKind == .zips
    }

    private func unavailableReason(for key: QuickKey) -> String? {
        if !key.worksWithoutSelection {
            if context.isLoading { return nil }
            if context.timedOut { return key == .r ? nil : readFailureText }
        }
        switch key {
        case .f:
            if context.images.isEmpty, !canMergePDFs {
                return context.pdfs.isEmpty ? L10n.text("先选中图片或 PDF") : L10n.text("至少选中 2 份 PDF 才能合并")
            }
        case .z:
            if context.undoTitle == nil { return L10n.text("没有可撤销的操作") }
        case .v:
            switch context.pasteState {
            case .nothingCut: return L10n.text("先剪切要粘贴的文件")
            case .needsRecut: return L10n.text("旧的剪切记录无法核实，请重新剪切")
            case .alreadyHere: return L10n.text("文件已在这里，换个文件夹粘贴")
            case .ready: break
            }
        case .e:
            if editorApp == nil { return L10n.text("没有可用的编辑器，可在设置里开启") }
        case .t:
            if terminalApp == nil { return L10n.text("没有可用的终端，可在设置里开启") }
        case .r, .a, .s, .d, .x, .c:
            if context.isBlank { return L10n.text("先在访达里选中文件") }
        case .q, .w, .g, .b:
            break
        }
        return nil
    }

    /// 混选时说明这次只处理哪一部分
    private func scopeText(_ included: Int, isPDF: Bool) -> String {
        let rest = context.selection.count - included
        if rest == 0 {
            return isPDF ? L10n.text("按顺序合成 1 份，原文件保留")
                : L10n.text("%@ 张图片，保存在同一文件夹，保留原图", included)
        }
        return isPDF ? L10n.text("只合并 %@ 份 PDF，其余 %@ 项不处理", included, rest)
            : L10n.text("只处理 %@ 张图片，其余 %@ 项不处理", included, rest)
    }

    private func footerHintText(for key: QuickKey) -> String {
        if let missedMessage { return missedMessage }
        if let reason = unavailableReason(for: key) { return reason }
        let last = context.config.lastChoices
        switch key {
        case .q:
            return L10n.text("连按 Q 两次复制%@", last.pathFormat.title)
        case .f:
            if context.images.count + context.pdfs.count > 0, !isAllImages, !isAllPDFs {
                return scopeText(isPDFMode ? context.pdfs.count : context.images.count, isPDF: isPDFMode)
            }
            if isPDFMode { return L10n.text("先排好顺序，再按回车合并") }
            return L10n.text("连按 F 两次%@", last.imagePreset.shortLabel)
        case .s:
            if let f = doubleTapFolder(for: .s) { return L10n.text("连按 S 两次移到「%@」", f.name) }
        case .c:
            if let f = doubleTapFolder(for: .c) { return L10n.text("连按 C 两次复制到「%@」", f.name) }
        case .g:
            if let f = doubleTapFolder(for: .g) { return L10n.text("连按 G 两次打开「%@」", f.name) }
        case .d:
            if context.canDeleteForever { return L10n.text("⇧D 彻底删除…") }
        case .v:
            if case .ready(let count) = context.pasteState { return L10n.text("待粘贴 %@ 项", count) }
        default:
            break
        }
        return L10n.text("Esc 收起")
    }

    // MARK: - 根面板执行逻辑

    private func executeKey(_ key: QuickKey, shift: Bool) {
        guard confirming == nil else { return }
        if context.isLoading, !key.worksWithoutSelection {
            if key.opensPreview {
                remember(.key(key))
            } else {
                indicateUnavailable(key: key, reason: L10n.text("读取完成后再按一次"))
            }
            return
        }
        // 超时状态下按 R 重试读取访达上下文
        if context.timedOut && key == .r {
            context.isLoading = true
            context.timedOut = false
            context.readFailure = nil
            beginWaiting()
            rebuildUI()
            onRetryContext()
            return
        }
        if let reason = unavailableReason(for: key) {
            indicateUnavailable(key: key, reason: reason)
            return
        }
        if key == .d, shift, !context.canDeleteForever {
            indicateUnavailable(key: key, reason: Problem.cannotDeleteForever.reason)
            return
        }

        switch key {
        case .q:
            enterMode(.pathCopy)
        case .w:
            prepareNewFileDefaults()
            enterMode(.newFile)
        case .e:
            guard let app = editorApp else { return }
            let urls = context.isBlank ? [context.workingFolder].compactMap { $0 } : context.selection
            onDismiss()
            ActionServer.shared.perform(ActionInfo(kind: .openIn, payload: app.id, urls: urls))
        case .r:
            let urls = context.selection
            onDismiss()
            ActionServer.shared.openBatchRename(urls: urls)
        case .t:
            guard let app = terminalApp,
                  let folder = context.workingFolder else { return }
            onDismiss()
            ActionServer.shared.perform(ActionInfo(kind: .openIn, payload: app.id, urls: [folder]))
        case .a:
            let urls = context.selection
            let kind: ActionKind = isAllZips ? .extract : .compress
            onDismiss()
            ActionServer.shared.perform(ActionInfo(kind: kind, urls: urls))
        case .s, .c, .g:
            enterMode(.folderList(key))
        case .d:
            let urls = context.selection
            onDismiss()
            ActionServer.shared.perform(ActionInfo(kind: shift ? .deleteForever : .trash, urls: urls,
                                                   selectionID: context.selectionID))
        case .f:
            if isPDFMode {
                openPDFMerge()
            } else {
                prepareImageProcess()
                enterMode(.imageProcess)
            }
        case .z:
            onDismiss()
            ActionServer.shared.performUndo(expectedID: context.undoID) { result in
                DispatchQueue.main.async {
                    switch result {
                    case .success(let msg): HUD.shared.show(Notice(kind: .success, title: msg))
                    case .failure(let prob): HUD.shared.show(Notice(kind: .failure, title: L10n.text("没能撤销"), detail: prob.reason))
                    }
                }
            }
        case .x:
            let urls = context.selection
            onDismiss()
            ActionServer.shared.perform(ActionInfo(kind: .cut, urls: urls, selectionID: context.selectionID))
        case .v:
            guard let folder = context.workingFolder else { return }
            onDismiss()
            ActionServer.shared.perform(ActionInfo(kind: .pasteHere, payload: context.cutID, urls: [folder],
                                                   selectionID: context.selectionID))
        case .b:
            showHiddenCached.toggle()
            onDismiss()
            ActionServer.shared.perform(ActionInfo(kind: .toggleHidden))
        }
    }

    private func triggerFolderSlot(_ index: Int) {
        guard confirming == nil, folderSlots.indices.contains(index) else { return }
        guard !context.isLoading, !context.timedOut else {
            indicateUnavailable(key: nil, reason: context.isLoading ? L10n.text("读取完成后再按一次") : readFailureText)
            return
        }
        guard let folder = folderSlots[index].folder else {
            onDismiss()
            ActionServer.shared.openSettings(pane: "folders")
            return
        }
        run(context.isBlank ? .openFolder : .moveTo, in: folder)
    }

    private func run(_ kind: ActionKind, in folder: FolderItem) {
        confirmFolder(folder) { [weak self] in
            guard let self else { return }
            let opens = kind == .openFolder
            let action = ActionInfo(kind: kind, payload: folder.path, urls: opens ? [] : self.context.selection,
                                    selectionID: opens ? nil : self.context.selectionID,
                                    confirmedFolder: self.shownFolders[folder.path]?.identity)
            self.onDismiss()
            ActionServer.shared.perform(action)
        }
    }

    private func indicateUnavailable(key: QuickKey?, reason: String) {
        missedMessage = reason
        showHint(reason, warn: true)
        if let key, let cap = keyButtons[key] {
            cap.shake()
        }
        announce(reason)
    }

    private func showHint(_ text: String, warn: Bool) {
        let dark = PrismStyle.isDark(glass.effectiveAppearance)
        let label = mode == .root ? keyHintLabel : listHint
        label?.stringValue = text
        label?.textColor = warn ? PrismStyle.warn(dark: dark) : PrismStyle.muted(dark: dark)
    }

    private func announce(_ text: String) {
        NSAccessibility.post(element: self, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    private func enterMode(_ next: Mode) {
        if mode == .imageProcess && next != .imageProcess {
            stopImagePreview()
        }
        mode = next
        missedMessage = nil
        confirming = nil
        switch next {
        case .pathCopy:
            let idx = PathCopyFormat.allCases.firstIndex(of: context.config.lastChoices.pathFormat) ?? 0
            focusedListIndex = idx
        case .folderList(let key):
            let lastPath = lastFolderPath(for: key)
            let index = context.config.orderedFoldersForQuickAccess(includeMissing: true)
                .firstIndex(where: { $0.path == lastPath })
            // 上次的目录已停用或移除时不预选别的，免得按 S 再按回车就换了目标
            focusedListIndex = index ?? (lastPath == nil ? 0 : -1)
        case .imageProcess:
            focusedListIndex = ImageProcessPreset.allCases.firstIndex(of: selectedImagePreset) ?? 0
        case .pdfMerge, .search, .newFile, .root:
            focusedListIndex = 0
        }
        rebuildUI()
    }

    // MARK: - 内联视图 1：W 原位新建（唯一带 NSTextField 的内层，支持中文输入法）

    private func prepareNewFileDefaults() {
        // 模板全部停用时仍可新建空白文件
        let first = context.config.newFileChoices.first ?? ("txt", L10n.text("未命名"))
        newFileSuffix = first.ext
        newFileBaseName = first.baseName
    }

    private func buildNewFileView(dark: Bool) -> NSView {
        let w = panelWidth - (panelWidth <= 450 ? 24 : 28)
        let col = NSStackView()
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = 10

        col.addArrangedSubview(buildSubHeader(title: L10n.text("新建文件"),
                                              detail: context.workingFolder?.lastPathComponent ?? L10n.text("当前文件夹"),
                                              iconID: "new", dark: dark, width: w))

        let card = NSView()
        card.wantsLayer = true
        card.layer?.cornerRadius = 15
        card.layer?.cornerCurve = .continuous
        card.layer?.backgroundColor = PrismStyle.shade(dark: dark).cgColor
        card.layer?.borderColor = PrismStyle.line(dark: dark).cgColor
        card.layer?.borderWidth = 1
        card.translatesAutoresizingMaskIntoConstraints = false
        card.widthAnchor.constraint(equalToConstant: w).isActive = true

        let label = NSTextField(labelWithString: L10n.text("文件名"))
        label.font = .systemFont(ofSize: 12)
        label.textColor = PrismStyle.muted(dark: dark)

        let field = IMEAwareTextField(string: newFileBaseName)
        field.font = .systemFont(ofSize: 14)
        field.textColor = PrismStyle.ink(dark: dark)
        field.backgroundColor = PrismStyle.field(dark: dark)
        field.isBordered = false
        field.isBezeled = false
        field.focusRingType = .none
        field.wantsLayer = true
        field.layer?.cornerRadius = 8
        field.layer?.borderWidth = 1
        field.layer?.borderColor = PrismStyle.focus(dark: dark).cgColor
        field.translatesAutoresizingMaskIntoConstraints = false
        field.heightAnchor.constraint(equalToConstant: 34).isActive = true
        field.onTextChange = { [weak self] text in
            self?.handleNewFileNameChanged(text)
        }
        field.onReturn = { [weak self] in
            self?.submitNewFile()
        }
        field.onEscape = { [weak self] in
            self?.enterMode(.root)
        }
        field.onTab = { [weak self] in
            self?.cycleNewFileSuffix()
        }
        newFileField = field

        // 模板后缀分段条
        let segWrap = NSView()
        segWrap.wantsLayer = true
        segWrap.layer?.cornerRadius = 10
        segWrap.layer?.backgroundColor = PrismStyle.shade(dark: dark).cgColor
        segWrap.layer?.borderColor = PrismStyle.line(dark: dark).cgColor
        segWrap.layer?.borderWidth = 1

        // 每行 6 个，模板再多也都能直接点到
        let choices = context.config.newFileChoices
        let perRow = 6
        let segRows = NSStackView()
        segRows.orientation = .vertical
        segRows.spacing = 3
        segRows.translatesAutoresizingMaskIntoConstraints = false
        for start in stride(from: 0, to: choices.count, by: perRow) {
            let segRow = NSStackView()
            segRow.orientation = .horizontal
            segRow.distribution = .fillEqually
            segRow.spacing = 3
            for tpl in choices[start..<min(start + perRow, choices.count)] {
                let title = tpl.ext.isEmpty ? L10n.text("无后缀") : ".\(tpl.ext)"
                segRow.addArrangedSubview(SegmentChipButton(title: title, active: tpl.ext == newFileSuffix, dark: dark) { [weak self] in
                    guard let self else { return }
                    self.newFileSuffix = tpl.ext
                    let raw = self.newFileField?.stringValue ?? self.newFileBaseName
                    let stem = self.stripKnownSuffix(raw)
                    self.newFileBaseName = stem.isEmpty ? tpl.baseName : stem
                    self.rebuildUI()
                })
            }
            while choices.count > perRow, segRow.arrangedSubviews.count < perRow { segRow.addArrangedSubview(NSView()) }
            segRows.addArrangedSubview(segRow)
            segRow.widthAnchor.constraint(equalTo: segRows.widthAnchor).isActive = true
            segRow.heightAnchor.constraint(equalToConstant: 26).isActive = true
        }
        if choices.isEmpty {
            let blank = NSTextField(labelWithString: L10n.text("没有启用的模板，将新建空白文件"))
            blank.font = .systemFont(ofSize: 12)
            blank.textColor = PrismStyle.muted(dark: dark)
            blank.heightAnchor.constraint(equalToConstant: 26).isActive = true
            segRows.addArrangedSubview(blank)
        }
        segWrap.addSubview(segRows)
        segWrap.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            segRows.topAnchor.constraint(equalTo: segWrap.topAnchor, constant: 3),
            segRows.bottomAnchor.constraint(equalTo: segWrap.bottomAnchor, constant: -3),
            segRows.leadingAnchor.constraint(equalTo: segWrap.leadingAnchor, constant: 3),
            segRows.trailingAnchor.constraint(equalTo: segWrap.trailingAnchor, constant: -3),
        ])

        let cardStack = NSStackView(views: [label, field, segWrap])
        cardStack.orientation = .vertical
        cardStack.alignment = .leading
        cardStack.spacing = 10
        cardStack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(cardStack)
        NSLayoutConstraint.activate([
            field.widthAnchor.constraint(equalTo: cardStack.widthAnchor),
            segWrap.widthAnchor.constraint(equalTo: cardStack.widthAnchor),
            cardStack.topAnchor.constraint(equalTo: card.topAnchor, constant: 14),
            cardStack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -14),
            cardStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            cardStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),
        ])
        col.addArrangedSubview(card)

        // 底栏：实时重名预览 + 创建按钮
        let foot = NSView()
        foot.translatesAutoresizingMaskIntoConstraints = false
        foot.widthAnchor.constraint(equalToConstant: w).isActive = true
        foot.heightAnchor.constraint(equalToConstant: 34).isActive = true

        let info = evaluateNewFileOutput(raw: newFileBaseName)
        let hint = NSTextField(labelWithString: info.hint)
        if info.isValid { checkNewFileName(info.finalName) }
        hint.font = .systemFont(ofSize: 12)
        hint.textColor = info.isValid ? PrismStyle.muted(dark: dark) : PrismStyle.warn(dark: dark)
        hint.lineBreakMode = .byTruncatingMiddle
        hint.translatesAutoresizingMaskIntoConstraints = false
        newFileHintLabel = hint

        let btn = PrismButton(title: L10n.text("新建文件 ↩"), style: .primary, target: self, action: #selector(createFileButtonTapped))
        btn.isEnabled = info.isValid
        btn.updateAppearance()
        btn.translatesAutoresizingMaskIntoConstraints = false
        newFileCreateBtn = btn

        foot.addSubview(hint)
        foot.addSubview(btn)
        NSLayoutConstraint.activate([
            btn.trailingAnchor.constraint(equalTo: foot.trailingAnchor),
            btn.centerYAnchor.constraint(equalTo: foot.centerYAnchor),
            btn.heightAnchor.constraint(equalToConstant: 30),

            hint.leadingAnchor.constraint(equalTo: foot.leadingAnchor, constant: 4),
            hint.trailingAnchor.constraint(lessThanOrEqualTo: btn.leadingAnchor, constant: -10),
            hint.centerYAnchor.constraint(equalTo: foot.centerYAnchor),
        ])
        col.addArrangedSubview(foot)
        return col
    }

    private func handleNewFileNameChanged(_ text: String) {
        newFileBaseName = text
        let typedExt = (text as NSString).pathExtension.lowercased()
        let known = context.config.newFileChoices.map(\.ext)
        if !typedExt.isEmpty && known.contains(typedExt) && typedExt != newFileSuffix {
            newFileSuffix = typedExt
        }
        let info = evaluateNewFileOutput(raw: text)
        let dark = PrismStyle.isDark(glass.effectiveAppearance)
        newFileHintLabel?.stringValue = info.hint
        newFileHintLabel?.textColor = info.isValid ? PrismStyle.muted(dark: dark) : PrismStyle.warn(dark: dark)
        newFileCreateBtn?.isEnabled = info.isValid
        newFileCreateBtn?.updateAppearance()
        if info.isValid { checkNewFileName(info.finalName) } else { nameToken = nil }
    }

    /// 重名检查要访问目标文件夹，放到后台，查完再更新提示
    private func checkNewFileName(_ name: String) {
        previewFreeName(name, in: context.workingFolder) { [weak self] free in
            guard let self, self.mode == .newFile, free != name else { return }
            self.newFileHintLabel?.stringValue = L10n.text("已重名，将新建 %@", free)
        }
    }

    /// 用真正写入时的命名规则预览。连续输入时只查最后一次。
    private func previewFreeName(_ name: String, in folder: URL?, show: @escaping (String) -> Void) {
        nameCheck?.cancel()
        guard let folder else { return }
        let token = UUID()
        nameToken = token
        let split = FileOps.splitFileName(name)
        let check = DispatchWorkItem { [weak self] in
            let free = FileOps.nextFreeName(split.base, split.ext, in: folder)
            DispatchQueue.main.async {
                guard let self, !self.isClosed, self.nameToken == token else { return }
                show(free)
            }
        }
        nameCheck = check
        Self.nameQueue.async(execute: check)
    }

    private func cycleNewFileSuffix() {
        let list = context.config.newFileChoices
        guard let idx = list.firstIndex(where: { $0.ext == newFileSuffix }) else { return }
        let next = list[(idx + 1) % list.count]
        newFileSuffix = next.ext
        let raw = newFileField?.stringValue ?? newFileBaseName
        let stem = stripKnownSuffix(raw)
        if list.contains(where: { $0.baseName == stem }) {
            newFileBaseName = next.baseName
        } else {
            newFileBaseName = stem
        }
        rebuildUI()
    }

    private func stripKnownSuffix(_ name: String) -> String {
        let ext = (name as NSString).pathExtension.lowercased()
        let known = context.config.newFileChoices.map(\.ext)
        if !ext.isEmpty && known.contains(ext) {
            return String(name.dropLast(ext.count + 1))
        }
        return name
    }

    private func evaluateNewFileOutput(raw: String) -> (isValid: Bool, finalName: String, hint: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return (false, "", L10n.text("输入文件名"))
        }
        if trimmed == "." || trimmed == ".." || trimmed.contains("/") || trimmed.contains(":") {
            return (false, "", L10n.text("文件名不能包含 / 或 :"))
        }
        let hasExt = newFileSuffix.isEmpty || !FileOps.splitFileName(trimmed).ext.isEmpty
        let name = hasExt ? trimmed : "\(trimmed).\(newFileSuffix)"
        return (true, name, L10n.text("将新建 %@", name))
    }

    @objc private func createFileButtonTapped() {
        submitNewFile()
    }

    private func submitNewFile() {
        let raw = newFileField?.stringValue ?? newFileBaseName
        let info = evaluateNewFileOutput(raw: raw)
        guard info.isValid, let folder = context.workingFolder else {
            newFileField?.shake()
            return
        }
        onDismiss()
        ActionServer.shared.perform(ActionInfo(kind: .newFileNamed, payload: info.finalName, urls: [folder]))
    }

    // MARK: - 内联视图 2：Q 复制路径

    private func buildPathCopyView(dark: Bool) -> NSView {
        let w = panelWidth - (panelWidth <= 450 ? 24 : 28)
        let col = NSStackView()
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = 10

        let detail = context.isBlank ? L10n.text("当前文件夹") : L10n.text("已选 %@ 项", context.selection.count)
        col.addArrangedSubview(buildSubHeader(title: L10n.text("复制路径"), detail: detail, iconID: "path", dark: dark, width: w))

        let sample = context.selection.first ?? context.workingFolder ?? FileManager.default.homeDirectoryForCurrentUser
        let lastFmt = context.config.lastChoices.pathFormat

        let rows = PathCopyFormat.allCases.enumerated().map { idx, fmt in
            let preview = fmt.format(sample)
            let badge = fmt == lastFmt ? L10n.text("上次 Q") : nil
            return ChoiceRowView(
                number: idx + 1,
                title: fmt.title,
                detail: preview,
                trailingText: badge,
                trailingWarn: false,
                focused: idx == focusedListIndex,
                disabled: false,
                dark: dark
            ) { [weak self] in
                self?.executePathCopy(fmt)
            }
        }
        col.addArrangedSubview(wrapListStack(rows, width: w, dark: dark))
        col.addArrangedSubview(buildSubFooter(left: L10n.text("再按一次 Q，和上次一样"), right: L10n.text("↑↓ 选择 · ↩ 确定"), dark: dark, width: w))
        return col
    }

    private func executePathCopy(_ format: PathCopyFormat) {
        let targets = context.isBlank ? [context.workingFolder].compactMap { $0 } : context.selection
        guard !targets.isEmpty else { return }
        ActionServer.shared.recordLastPathFormat(format)
        onDismiss()
        ActionServer.shared.perform(ActionInfo(kind: .copyPathFormatted, payload: format.rawValue, urls: targets))
    }

    // MARK: - 内联视图 3：S / C / G 目录选择列表

    private func buildFolderListView(key: QuickKey, dark: Bool) -> NSView {
        let w = panelWidth - (panelWidth <= 450 ? 24 : 28)
        let col = NSStackView()
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = 10

        let title: String = key == .s ? L10n.text("移动到") : key == .c ? L10n.text("复制到") : L10n.text("打开常用目录")
        let detail = key == .g ? L10n.text("选择要打开的文件夹") : L10n.text("已选 %@ 项", context.selection.count)
        col.addArrangedSubview(buildSubHeader(title: title, detail: detail, iconID: iconID(for: key), dark: dark, width: w))

        let folders = context.config.orderedFoldersForQuickAccess(includeMissing: true)
        let lastPath = lastFolderPath(for: key)

        if folders.isEmpty {
            col.addArrangedSubview(buildEmptyBox(title: L10n.text("还没有常用目录"), subtitle: L10n.text("前往「设置 → 常用目录」添加文件夹"), dark: dark, width: w))
        } else {
            let rows = folders.enumerated().map { idx, folder in
                let isMissing = isMissing(folder)
                let trailing = isMissing ? L10n.text("未连接") : (folder.path == lastPath ? L10n.text("上次 %@", key.rawValue) : nil)
                let shortPath = folder.path.replacingOccurrences(of: FileManager.default.homeDirectoryForCurrentUser.path, with: "~")
                return ChoiceRowView(
                    number: idx < 9 ? idx + 1 : nil,
                    title: folder.name,
                    detail: shortPath,
                    trailingText: trailing,
                    trailingWarn: isMissing,
                    focused: idx == focusedListIndex,
                    disabled: isMissing,
                    dark: dark
                ) { [weak self] in
                    self?.executeFolderAction(key: key, folder: folder)
                }
            }
            col.addArrangedSubview(scrollingList(rows, visible: 9, width: w, dark: dark))
        }

        let canRepeat = doubleTapFolder(for: key) != nil
        let right = folders.count > 9 ? L10n.text("共 %@ 个 · ↑↓ 选择 · ↩ 确定", folders.count) : L10n.text("↑↓ 选择 · ↩ 确定")
        col.addArrangedSubview(buildSubFooter(left: canRepeat ? L10n.text("再按一次 %@，和上次一样", key.rawValue) : L10n.text("选择一个目录"),
                                              right: right, dark: dark, width: w))
        return col
    }

    /// 连按时只用上次的目录。用不了就说明原因并留在列表里，让用户自己选。
    private func repeatFolderAction(key: QuickKey) {
        let reason: String
        switch context.config.rememberedFolder(forPath: lastFolderPath(for: key)) {
        case .ready(let folder): return executeFolderAction(key: key, folder: folder)
        case .unused: reason = L10n.text("还没有上次的目录，请先选一个")
        case .disabled(let folder): reason = L10n.text("「%@」已停用，请另选一个", folder.name)
        case .removed: reason = L10n.text("上次的目录已不在列表里，请另选一个")
        }
        indicateUnavailable(key: nil, reason: reason)
    }

    private func executeFolderAction(key: QuickKey, folder: FolderItem) {
        run(key == .s ? .moveTo : key == .c ? .copyTo : .openFolder, in: folder)
    }

    // MARK: - 内联视图 4：F 图片处理（含实时体积估算与质量滑块）

    private func stopImagePreview() {
        estimateTask?.cancel()
        estimateTask = nil
        imageRows.removeAll()
        imageEstimates.removeAll()
        if mode == .imageProcess { MediaOps.releaseThumbnails() }
    }

    private func prepareImageProcess() {
        selectedImagePreset = context.config.lastChoices.imagePreset
        imageQualities.removeAll()
        imageEstimates.removeAll()
        refreshImageEstimates()
    }

    /// 每个档位各用各的质量：这次调过的用滑块的值，否则和右键菜单一致
    private func quality(for preset: ImageProcessPreset) -> Double {
        imageQualities[preset] ?? context.config.lastChoices.quality(for: preset)
    }

    /// 只补算还没有结果的档位，先算选中的那个
    private func refreshImageEstimates(debounce: Bool = false) {
        estimateTask?.cancel()
        let images = context.images
        guard !images.isEmpty else { return }
        let presets = [selectedImagePreset] + ImageProcessPreset.allCases.filter { $0 != selectedImagePreset }
        let wanted = presets.filter { imageEstimates[$0] == nil }.map { ($0, quality(for: $0)) }
        estimateTask = Task { @MainActor [weak self] in
            if debounce { try? await Task.sleep(nanoseconds: 130_000_000) }
            for (preset, quality) in wanted {
                guard !Task.isCancelled else { return }
                let work = Task.detached(priority: .userInitiated) {
                    MediaOps.estimates(images, presets: [preset], quality: quality)[preset].map(ImagePreview.init)
                }
                let value = await withTaskCancellationHandler {
                    await work.value
                } onCancel: {
                    work.cancel()
                }
                guard !Task.isCancelled, let self, self.mode == .imageProcess else { return }
                self.imageEstimates[preset] = value
                self.updateImageLabels()
            }
        }
    }

    private func updateImageLabels() {
        for (preset, row) in imageRows {
            row.updateEstimate(detail: fallbackImageEstimate(for: preset).firstOut, trailing: imageRowTag(preset))
        }
        updateImageSummary()
    }

    private func updateImageSummary() {
        let estimate = fallbackImageEstimate(for: selectedImagePreset)
        let before = ByteCountFormatter.string(fromByteCount: estimate.originalBytes, countStyle: .file)
        let after = ByteCountFormatter.string(fromByteCount: estimate.totalBytes, countStyle: .file)
        let difference = estimate.originalBytes - estimate.totalBytes
        let delta = ByteCountFormatter.string(fromByteCount: abs(difference), countStyle: .file)
        let dark = PrismStyle.isDark(glass.effectiveAppearance)
        imageSizeLabel?.stringValue = L10n.text("%@ → 约 %@", before, after)
        imageDeltaLabel?.stringValue = difference >= 0 ? L10n.text("省下 %@", delta) : L10n.text("增加 %@", delta)
        imageDeltaLabel?.textColor = difference >= 0 ? PrismStyle.green(dark: dark) : PrismStyle.muted(dark: dark)
        imageNamesLabel?.stringValue = imageEstimateNames(estimate.allNames)
    }

    private func updateImageControls() {
        let preset = selectedImagePreset
        let percent = quality(for: preset) * 100
        imageQualitySlider?.doubleValue = percent
        imageQualitySlider?.isEnabled = preset.supportsQuality
        imageQualityLabel?.stringValue = preset.supportsQuality ? "\(Int(percent.rounded()))%" : L10n.text("无损")
        imageRunButton?.title = preset == .compressStandard || preset == .compressSmall
            ? L10n.text("压缩图片 ↩") : "\(preset.shortLabel) ↩"
        imageRunButton?.updateAppearance()
        updateImageSummary()
    }

    private func imageEstimateNames(_ names: String) -> String {
        context.images.count > MediaOps.imageSampleLimit ? L10n.text("抽样估算 · %@", names) : names
    }

    private func imageRowTag(_ preset: ImageProcessPreset) -> String {
        let bytes = fallbackImageEstimate(for: preset).totalBytes
        let size = bytes > 0 ? L10n.text("约 %@", ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
            : L10n.text("估算中…")
        return preset == context.config.lastChoices.imagePreset ? L10n.text("上次 F") + " · " + size : size
    }

    private func fallbackImageEstimate(for preset: ImageProcessPreset) -> (totalBytes: Int64, originalBytes: Int64, firstOut: String, allNames: String) {
        // 选区总大小含有不处理的文件，混选时不能拿来估算
        let origBytes = isAllImages ? context.totalBytes ?? 0 : 0
        let imageQuality = quality(for: preset)
        if let preview = imageEstimates[preset], preview.totalBytes > 0 {
            return (preview.totalBytes, max(preview.originalBytes, origBytes), preview.firstOut, preview.allNames)
        }
        let ratio: Double = switch preset {
        case .jpg: 0.42 * (imageQuality / 0.85)
        case .png: 1.55
        case .heic: 0.34 * (imageQuality / 0.85)
        case .compressStandard: 0.56 * (imageQuality / 0.85)
        case .compressSmall: 0.30 * (imageQuality / 0.85)
        }
        let est = Int64(Double(origBytes) * max(0.12, ratio))
        let names = context.images.prefix(3).map { url -> String in
            let base = url.deletingPathExtension().lastPathComponent
            if let ext = preset.targetExtension { return "\(base).\(ext)" }
            return url.lastPathComponent
        }
        return (est, origBytes, names.first ?? "", names.joined(separator: L10n.text("、")))
    }

    private func buildImageProcessView(dark: Bool) -> NSView {
        let w = panelWidth - (panelWidth <= 450 ? 24 : 28)
        let col = NSStackView()
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = 10

        col.addArrangedSubview(buildSubHeader(
            title: L10n.text("图片处理"),
            detail: scopeText(context.images.count, isPDF: false),
            iconID: "photo",
            dark: dark,
            width: w
        ))

        let lastPreset = context.config.lastChoices.imagePreset
        var rows = ImageProcessPreset.allCases.enumerated().map { idx, preset in
            let row = ChoiceRowView(
                number: idx + 1,
                title: preset.title,
                detail: fallbackImageEstimate(for: preset).firstOut,
                trailingText: imageRowTag(preset),
                trailingWarn: false,
                checked: preset == selectedImagePreset,
                focused: idx == focusedListIndex,
                disabled: false,
                dark: dark
            ) { [weak self] in
                self?.focusListRow(at: idx)
            }
            imageRows[preset] = row
            return row
        }
        if canMergePDFs {
            rows.append(ChoiceRowView(
                number: rows.count + 1,
                title: L10n.text("合并 PDF"),
                detail: scopeText(context.pdfs.count, isPDF: true),
                trailingText: nil,
                trailingWarn: false,
                focused: focusedListIndex == rows.count,
                disabled: false,
                dark: dark
            ) { [weak self] in self?.openPDFMerge() })
        }
        col.addArrangedSubview(wrapListStack(rows, width: w, dark: dark))

        // 预估卡片 + 质量滑块 + 执行按钮
        let previewCard = NSView()
        previewCard.wantsLayer = true
        previewCard.layer?.cornerRadius = 13
        previewCard.layer?.cornerCurve = .continuous
        previewCard.layer?.backgroundColor = PrismStyle.shade(dark: dark).cgColor
        previewCard.layer?.borderColor = PrismStyle.line(dark: dark).cgColor
        previewCard.layer?.borderWidth = 1
        previewCard.translatesAutoresizingMaskIntoConstraints = false
        previewCard.widthAnchor.constraint(equalToConstant: w).isActive = true

        let sizeSummary = NSTextField(labelWithString: "")
        sizeSummary.font = PrismStyle.roundedFont(size: 15.5, weight: .semibold)
        sizeSummary.textColor = PrismStyle.ink(dark: dark)

        let deltaLabel = NSTextField(labelWithString: "")
        deltaLabel.font = .systemFont(ofSize: 12, weight: .medium)
        deltaLabel.setContentHuggingPriority(.required, for: .horizontal)

        let topRow = NSStackView(views: [sizeSummary, NSView(), deltaLabel])
        topRow.orientation = .horizontal
        topRow.alignment = .centerY

        let namesLabel = NSTextField(labelWithString: "")
        namesLabel.font = .systemFont(ofSize: 11)
        namesLabel.textColor = PrismStyle.dim(dark: dark)
        namesLabel.lineBreakMode = .byTruncatingTail

        let sep = NSView()
        sep.wantsLayer = true
        sep.layer?.backgroundColor = PrismStyle.line(dark: dark).cgColor
        sep.translatesAutoresizingMaskIntoConstraints = false
        sep.heightAnchor.constraint(equalToConstant: 1).isActive = true

        let qLabel = NSTextField(labelWithString: L10n.text("质量"))
        qLabel.font = .systemFont(ofSize: 12)
        qLabel.textColor = PrismStyle.muted(dark: dark)

        let slider = NSSlider(value: 100, minValue: 30, maxValue: 100,
                              target: self, action: #selector(qualitySliderChanged(_:)))
        slider.controlSize = .small
        slider.translatesAutoresizingMaskIntoConstraints = false
        slider.widthAnchor.constraint(equalToConstant: 110).isActive = true

        let qVal = NSTextField(labelWithString: "")
        qVal.font = PrismStyle.roundedFont(size: 12, weight: .medium)
        qVal.textColor = PrismStyle.muted(dark: dark)
        qVal.setContentHuggingPriority(.required, for: .horizontal)

        let runBtn = PrismButton(title: "", style: .primary, target: self, action: #selector(runImageConvertTapped))
        imageQualitySlider = slider
        imageRunButton = runBtn
        imageQualityLabel = qVal
        imageSizeLabel = sizeSummary
        imageDeltaLabel = deltaLabel
        imageNamesLabel = namesLabel

        updateImageControls()

        let bottomRow = NSStackView(views: [qLabel, slider, qVal, NSView(), runBtn])
        bottomRow.orientation = .horizontal
        bottomRow.alignment = .centerY
        bottomRow.spacing = 8

        let cardStack = NSStackView(views: [topRow, namesLabel, sep, bottomRow])
        cardStack.orientation = .vertical
        cardStack.alignment = .leading
        cardStack.spacing = 7
        cardStack.translatesAutoresizingMaskIntoConstraints = false
        previewCard.addSubview(cardStack)
        NSLayoutConstraint.activate([
            topRow.widthAnchor.constraint(equalTo: cardStack.widthAnchor),
            namesLabel.widthAnchor.constraint(equalTo: cardStack.widthAnchor),
            sep.widthAnchor.constraint(equalTo: cardStack.widthAnchor),
            bottomRow.widthAnchor.constraint(equalTo: cardStack.widthAnchor),
            cardStack.topAnchor.constraint(equalTo: previewCard.topAnchor, constant: 12),
            cardStack.bottomAnchor.constraint(equalTo: previewCard.bottomAnchor, constant: -12),
            cardStack.leadingAnchor.constraint(equalTo: previewCard.leadingAnchor, constant: 14),
            cardStack.trailingAnchor.constraint(equalTo: previewCard.trailingAnchor, constant: -14),
        ])
        col.addArrangedSubview(previewCard)

        col.addArrangedSubview(buildSubFooter(
            left: canMergePDFs ? L10n.text("数字键 1–5 直接处理，6 合并 PDF") : L10n.text("数字键 1–5 直接处理"),
            right: L10n.text("F 沿用上次的 %@", lastPreset.shortLabel),
            dark: dark,
            width: w
        ))
        return col
    }

    @objc private func qualitySliderChanged(_ sender: NSSlider) {
        let value = max(0.30, min(1.0, sender.doubleValue / 100.0))
        imageQualities[selectedImagePreset] = value
        imageEstimates[selectedImagePreset] = nil
        imageQualityLabel?.stringValue = "\(Int((value * 100).rounded()))%"
        imageSizeLabel?.stringValue = L10n.text("正在更新估算…")
        imageDeltaLabel?.stringValue = ""
        refreshImageEstimates(debounce: true)
    }

    @objc private func runImageConvertTapped() {
        executeImageProcess(preset: selectedImagePreset)
    }

    private func executeImageProcess(preset: ImageProcessPreset) {
        let images = context.images
        guard !images.isEmpty else { return }
        let req = ImageConvertRequest(preset: preset, quality: quality(for: preset))
        onDismiss()
        ActionServer.shared.perform(ActionInfo(kind: .convertImages, payload: req.encodedPayload(), urls: images))
    }

    // MARK: - 内联视图 5：F 合并 PDF（支持拖拽与 ⌥↑↓ 换序）

    private func openPDFMerge() {
        let urls = context.pdfs
        pdfItems = urls.map { PDFItemInfo(url: $0, pageCount: 0, fileSize: 0, isLocked: false, isChecking: true) }
        let token = UUID()
        pdfCheck = token
        enterMode(.pdfMerge)
        ActionServer.shared.inspectPDFs(urls) { [weak self] infos in
            DispatchQueue.main.async {
                guard let self, !self.isClosed, self.pdfCheck == token else { return }
                self.pdfCheckDidFinish(infos)
            }
        }
    }

    private func pdfCheckDidFinish(_ infos: [PDFItemInfo]) {
        let byURL = Dictionary(infos.map { ($0.url, $0) }, uniquingKeysWith: { first, _ in first })
        for index in pdfItems.indices {
            if let info = byURL[pdfItems[index].url] { pdfItems[index] = info }
            pdfItems[index].isChecking = false
        }
        guard mode == .pdfMerge else { return }
        pdfList?.refresh(pdfItems)
        updatePDFCard()
    }

    private func buildPDFMergeView(dark: Bool) -> NSView {
        let w = panelWidth - (panelWidth <= 450 ? 24 : 28)
        let col = NSStackView()
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = 10

        col.addArrangedSubview(buildSubHeader(title: L10n.text("合并为一份 PDF"),
                                              detail: scopeText(context.pdfs.count, isPDF: true),
                                              iconID: "pdf", dark: dark, width: w))

        let list = PDFListView(items: pdfItems, focused: focusedListIndex, width: w, dark: dark)
        list.onSelect = { [weak self] index in self?.focusPDF(index) }
        list.onMove = { [weak self] from, to in self?.reorderPDF(from: from, to: to) }
        list.onRemove = { [weak self] index in self?.removePDF(at: index) }
        let scroll = scrollBox(list, height: pdfViewportHeight(list), width: w)
        pdfList = list
        pdfListHeight = scroll.constraints.first { $0.firstAttribute == .height }
        col.addArrangedSubview(scroll)
        col.addArrangedSubview(buildSubFooter(left: L10n.text("拖动或点箭头换序"), right: L10n.text("↑↓ 选择 · ⌥↑↓ 换序 · ⌫ 移出"), dark: dark, width: w))

        let card = NSView()
        card.wantsLayer = true
        card.layer?.cornerRadius = 13
        card.layer?.cornerCurve = .continuous
        card.layer?.backgroundColor = PrismStyle.shade(dark: dark).cgColor
        card.layer?.borderColor = PrismStyle.line(dark: dark).cgColor
        card.layer?.borderWidth = 1
        card.translatesAutoresizingMaskIntoConstraints = false
        card.widthAnchor.constraint(equalToConstant: w).isActive = true

        let meta = NSTextField(labelWithString: "")
        meta.font = .systemFont(ofSize: 12)
        meta.lineBreakMode = .byTruncatingTail
        meta.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let nameField = NSTextField(labelWithString: "")
        nameField.font = .systemFont(ofSize: 13.5, weight: .semibold)
        nameField.textColor = PrismStyle.ink(dark: dark)
        nameField.lineBreakMode = .byTruncatingMiddle
        nameField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let mergeBtn = PrismButton(title: L10n.text("合并 PDF ↩"), style: .primary, target: self, action: #selector(mergePDFsTapped))
        mergeBtn.setContentHuggingPriority(.required, for: .horizontal)

        nameField.setContentHuggingPriority(.init(1), for: .horizontal)

        let bottomRow = NSStackView(views: [nameField, mergeBtn])
        bottomRow.distribution = .fill
        bottomRow.orientation = .horizontal
        bottomRow.alignment = .centerY
        bottomRow.spacing = 10

        let stack = NSStackView(views: [meta, bottomRow])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            bottomRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            meta.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -12),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),
        ])
        col.addArrangedSubview(card)
        pdfMetaLabel = meta
        pdfNameLabel = nameField
        pdfMergeButton = mergeBtn
        updatePDFCard()
        updatePDFName()
        return col
    }

    private func updatePDFCard() {
        let state = PDFMergeState(pdfItems)
        let text: String
        var warn = true
        switch state {
        case .checking: text = L10n.text("正在检查 %@ 份 PDF…", pdfItems.count); warn = false
        case .tooFew: text = L10n.text("至少选中 2 份 PDF 才能合并")
        case .locked: text = L10n.text("含密码保护文件，请先在「预览」中解锁另存")
        case .unreadable(let count): text = L10n.text("%@ 份 PDF 打不开或没有页面，移出后再合并", count)
        case .ready(let pages): text = L10n.text("合并后 · 共 %@ 页", pages); warn = false
        }
        let dark = PrismStyle.isDark(glass.effectiveAppearance)
        pdfMetaLabel?.stringValue = text
        pdfMetaLabel?.textColor = warn ? PrismStyle.warn(dark: dark) : PrismStyle.muted(dark: dark)
        pdfMergeButton?.isEnabled = state.canMerge
        pdfMergeButton?.style = state.canMerge ? .primary : .neutral
    }

    /// 合并产物按第一份命名，第一份变了才需要重查
    private func updatePDFName() {
        guard let first = pdfItems.first?.url else { return }
        let stem = FileOps.splitFileName(first.lastPathComponent).base
        let name = L10n.text("%@-合并.pdf", stem)
        pdfNameLabel?.stringValue = name
        previewFreeName(name, in: first.deletingLastPathComponent()) { [weak self] free in
            self?.pdfNameLabel?.stringValue = free
        }
    }

    private func pdfViewportHeight(_ list: PDFListView) -> CGFloat {
        let visible = (screen ?? NSScreen.main)?.visibleFrame.height ?? 740
        return min(list.frame.height, max(PDFListView.rowHeight, visible - 280))
    }

    // 选中、换序和移出只更新相关的行，不重建面板

    private func focusPDF(_ index: Int) {
        guard pdfItems.indices.contains(index) else { return }
        focusedListIndex = index
        pdfList?.focus(index)
    }

    private func reorderPDF(from: Int, to: Int) {
        guard pdfItems.indices.contains(from), pdfItems.indices.contains(to), from != to else { return }
        pdfItems.insert(pdfItems.remove(at: from), at: to)
        focusedListIndex = to
        pdfList?.move(from: from, to: to)
        if min(from, to) == 0 { updatePDFName() }
    }

    private func removePDF(at index: Int) {
        guard pdfItems.indices.contains(index), pdfItems.count > 1 else { return NSSound.beep() }
        pdfItems.remove(at: index)
        focusedListIndex = min(index, pdfItems.count - 1)
        guard let pdfList else { return }
        pdfList.remove(at: index, focus: focusedListIndex)
        pdfListHeight?.constant = pdfViewportHeight(pdfList)
        updatePDFCard()
        if index == 0 { updatePDFName() }
        resizeKeepingTop()
        pdfList.showFocused()
    }

    @objc private func mergePDFsTapped() {
        guard PDFMergeState(pdfItems).canMerge else { return NSSound.beep() }
        let ordered = pdfItems.map(\.url)
        onDismiss()
        ActionServer.shared.perform(ActionInfo(kind: .mergePDFs, urls: ordered))
    }

    private var hasDeliveryFiles: Bool {
        !context.images.isEmpty || !context.pdfs.isEmpty
    }

    @objc private func openDelivery() {
        if context.isLoading { return remember(.delivery) }
        let urls = hasDeliveryFiles ? context.selection : []
        let action = ActionInfo(kind: .delivery, urls: urls, selectionID: context.selectionID)
        onDismiss()
        ActionServer.shared.perform(action)
    }

    // MARK: - 内联视图 6：空格自绘搜索（不用 NSTextField，零丢字、支持拼音首字母）

    private struct SearchEntry {
        let id: String
        let iconID: String
        let title: String
        let shortcut: String
        let keywords: String
        let disabledReason: String?
        let run: () -> Void
    }

    private func allSearchEntries() -> [SearchEntry] {
        var list: [SearchEntry] = []
        let keyKeywords: [QuickKey: String] = [
            .q: "lj fzlj fuzhilujing path copy 路径 复制路径",
            .w: "xj xjwj xinjianwenjian new file 新建 新建文件",
            .e: "bjq ybjqdk editor cursor vscode 打开 编辑器",
            .r: "gm plgm pilianggaiming rename batch 改名 批量改名",
            .t: "zd yzddk terminal ghostty iterm 打开 终端",
            .a: isAllZips ? "jy jieya unzip extract 解压 压缩包" : "ys yasuo zip compress 压缩",
            .s: "yd ydd yidongdao move 移动 移动到",
            .d: "fzl sc yddfzl trash delete 废纸篓 删除",
            .f: "tp hb ystp zh tphpdf tupian pdf image convert compress merge jpg png heic 图片 压缩 转换 合并",
            .g: "ml cyml dkcyml folder open 常用目录 打开目录",
            .z: "cx cxsyb chexiao undo 撤销 上一步",
            .x: "jq jianqie cut 剪切",
            .c: "fz fzd fuzhidao copyto 复制到",
            .v: "zt ztdcc zhantie paste 粘贴",
            .b: "yc xsycwj ycwj hidden toggle 隐藏 显示隐藏文件",
        ]

        for row in QuickKey.rows {
            for key in row {
                let display = key == .a ? (isAllZips ? L10n.text("解压到文件夹") : L10n.text("压缩为 ZIP")) : shortTitle(for: key)
                list.append(SearchEntry(
                    id: key.rawValue,
                    iconID: iconID(for: key),
                    title: display,
                    shortcut: key.rawValue,
                    keywords: (keyKeywords[key] ?? "") + " " + display,
                    disabledReason: unavailableReason(for: key),
                    run: { [weak self] in self?.executeKey(key, shift: false) }
                ))
            }
        }

        // 额外小工具与高危动作
        list.append(SearchEntry(
            id: "delivery", iconID: "delivery",
            title: hasDeliveryFiles ? L10n.text("加入交付清单") : L10n.text("打开交付清单…"),
            shortcut: "J",
            keywords: "j jfqd jrjfqd jiaofuqingdan jiarujiaofuqingdan checklist delivery packet 交付清单 加入交付清单 材料 pdf",
            disabledReason: nil, run: { [weak self] in self?.openDelivery() }
        ))
        let blankReason = context.isBlank ? L10n.text("先在访达里选中文件") : nil
        list.append(SearchEntry(
            id: "name", iconID: "name", title: L10n.text("复制文件名"), shortcut: "↩",
            keywords: "wjm fzwjm fuzhiwenjianming copy name 文件名 复制文件名",
            disabledReason: blankReason,
            run: { [weak self] in
                guard let self else { return }
                let urls = self.context.selection
                self.onDismiss()
                ActionServer.shared.perform(ActionInfo(kind: .copyName, urls: urls))
            }
        ))
        list.append(SearchEntry(
            id: "info", iconID: "info", title: L10n.text("选中项信息"), shortcut: "↩",
            keywords: "xx xzx xuanzhongxiangxinxi info size 信息 大小",
            disabledReason: blankReason,
            run: { [weak self] in
                guard let self else { return }
                let urls = self.context.selection
                self.onDismiss()
                ActionServer.shared.perform(ActionInfo(kind: .fileInfo, urls: urls))
            }
        ))
        list.append(SearchEntry(
            id: "hide", iconID: "hide", title: L10n.text("隐藏/取消隐藏选中项"), shortcut: "↩",
            keywords: "ycxzx yincang hide 隐藏 取消隐藏",
            disabledReason: blankReason,
            run: { [weak self] in
                guard let self else { return }
                let action = ActionInfo(kind: .toggleHiddenItem, urls: self.context.selection, selectionID: self.context.selectionID)
                self.onDismiss()
                ActionServer.shared.perform(action)
            }
        ))
        list.append(SearchEntry(
            id: "cancelcut", iconID: "cancelcut", title: L10n.text("取消剪切"), shortcut: "↩",
            keywords: "qxjq quxiaojianqie cancel cut 取消剪切",
            disabledReason: context.cutID == nil || context.cutCount == 0 ? L10n.text("还没有剪切文件") : nil,
            run: { [weak self] in
                guard let self else { return }
                let cutID = self.context.cutID
                self.onDismiss()
                ActionServer.shared.perform(ActionInfo(kind: .cancelCut, payload: cutID))
            }
        ))
        list.append(SearchEntry(
            id: "copy", iconID: "copy", title: L10n.text("复制文件"), shortcut: "↩",
            keywords: "fzwj fuzhiwenjian duplicate copy file 复制文件",
            disabledReason: blankReason,
            run: { [weak self] in
                guard let self else { return }
                let urls = self.context.selection
                self.onDismiss()
                ActionServer.shared.perform(ActionInfo(kind: .copyFile, urls: urls))
            }
        ))
        list.append(SearchEntry(
            id: "erase", iconID: "erase", title: L10n.text("彻底删除…"), shortcut: "⇧D",
            keywords: "cdsc sc chedishanchu erase delete permanently 彻底删除",
            disabledReason: blankReason ?? (context.canDeleteForever ? nil : Problem.cannotDeleteForever.reason),
            run: { [weak self] in self?.executeKey(.d, shift: true) }
        ))
        return list
    }

    private func filteredSearchEntries() -> [SearchEntry] {
        let token = searchQuery.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: " ", with: "")
        let all = allSearchEntries()
        if token.isEmpty {
            return all.sorted { ($0.disabledReason == nil ? 0 : 1) < ($1.disabledReason == nil ? 0 : 1) }
        }
        return all.compactMap { entry -> (entry: SearchEntry, score: Int)? in
            let words = entry.keywords.lowercased().split(separator: " ").map(String.init)
            var best = 999
            for (idx, word) in words.enumerated() {
                if word == token { best = min(best, idx == 0 ? 0 : 1) }
                else if word.hasPrefix(token) { best = min(best, idx == 0 ? 2 : 3) }
                else if word.contains(token) { best = min(best, 5) }
            }
            guard best < 999 else { return nil }
            let availPenalty = entry.disabledReason == nil ? 0 : 50
            return (entry, best + availPenalty)
        }
        .sorted { $0.score < $1.score }
        .map(\.entry)
    }

    private func buildSearchView(dark: Bool) -> NSView {
        let w = panelWidth - (panelWidth <= 450 ? 24 : 28)
        let col = NSStackView()
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = 10

        // 自绘搜索头（66pt）
        let head = NSView()
        head.translatesAutoresizingMaskIntoConstraints = false
        head.widthAnchor.constraint(equalToConstant: w).isActive = true
        head.heightAnchor.constraint(equalToConstant: 66).isActive = true

        let icon = NSImageView(image: NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: L10n.text("搜索")) ?? NSImage())
        icon.contentTintColor = PrismStyle.blue(dark: dark)
        icon.translatesAutoresizingMaskIntoConstraints = false

        let queryText = searchQuery.isEmpty ? L10n.text("搜索全部动作（支持拼音首字母，如 ys / gm / tp）") : searchQuery
        let queryLabel = NSTextField(labelWithString: queryText)
        queryLabel.font = .systemFont(ofSize: searchQuery.isEmpty ? 13.5 : 16, weight: searchQuery.isEmpty ? .regular : .medium)
        queryLabel.textColor = searchQuery.isEmpty ? PrismStyle.muted(dark: dark) : PrismStyle.ink(dark: dark)
        queryLabel.lineBreakMode = .byTruncatingHead
        queryLabel.translatesAutoresizingMaskIntoConstraints = false

        let caret = NSView()
        caret.wantsLayer = true
        caret.layer?.backgroundColor = PrismStyle.blue(dark: dark).cgColor
        caret.translatesAutoresizingMaskIntoConstraints = false

        let escBtn = KeyBadgeButton(text: "Esc", dark: dark) { [weak self] in self?.enterMode(.root) }
        escBtn.translatesAutoresizingMaskIntoConstraints = false

        head.addSubview(icon)
        head.addSubview(queryLabel)
        head.addSubview(caret)
        head.addSubview(escBtn)

        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: head.leadingAnchor, constant: 6),
            icon.centerYAnchor.constraint(equalTo: head.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 18),
            icon.heightAnchor.constraint(equalToConstant: 18),

            escBtn.trailingAnchor.constraint(equalTo: head.trailingAnchor, constant: -2),
            escBtn.centerYAnchor.constraint(equalTo: head.centerYAnchor),

            queryLabel.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 10),
            queryLabel.centerYAnchor.constraint(equalTo: head.centerYAnchor),
            queryLabel.trailingAnchor.constraint(lessThanOrEqualTo: escBtn.leadingAnchor, constant: -16),

            caret.leadingAnchor.constraint(equalTo: searchQuery.isEmpty ? queryLabel.leadingAnchor : queryLabel.trailingAnchor, constant: searchQuery.isEmpty ? -1 : 2),
            caret.centerYAnchor.constraint(equalTo: head.centerYAnchor),
            caret.widthAnchor.constraint(equalToConstant: 1.5),
            caret.heightAnchor.constraint(equalToConstant: 18),
        ])
        col.addArrangedSubview(head)

        let matches = filteredSearchEntries()
        if focusedListIndex >= matches.count { focusedListIndex = max(0, matches.count - 1) }

        if matches.isEmpty {
            col.addArrangedSubview(buildEmptyBox(title: L10n.text("没有匹配的动作"), subtitle: L10n.text("按退格键重输，或按 Esc 返回"), dark: dark, width: w))
        } else {
            let rows = matches.enumerated().map { idx, item in
                SearchResultRowView(
                    icon: MenuIconFactory.prismIcon(item.iconID, size: 18, dimmed: item.disabledReason != nil, isDark: dark),
                    title: item.title,
                    disabledReason: item.disabledReason,
                    shortcut: item.shortcut,
                    focused: idx == focusedListIndex,
                    dark: dark
                ) {
                    if item.disabledReason == nil { item.run() } else { NSSound.beep() }
                }
            }
            col.addArrangedSubview(scrollingList(rows, visible: 8, width: w, dark: dark))
        }

        col.addArrangedSubview(buildSubFooter(left: L10n.text("↑↓ 选择 · ↩ 执行"), right: L10n.text("%@ 个动作", matches.count), dark: dark, width: w))
        return col
    }

    // MARK: - 通用二级头/底/容器

    private func buildSubHeader(title: String, detail: String, iconID: String, dark: Bool, width: CGFloat) -> NSView {
        let head = NSView()
        head.translatesAutoresizingMaskIntoConstraints = false
        head.widthAnchor.constraint(equalToConstant: width).isActive = true
        head.heightAnchor.constraint(equalToConstant: 66).isActive = true

        let back = BackCircleButton(dark: dark) { [weak self] in self?.enterMode(.root) }
        back.translatesAutoresizingMaskIntoConstraints = false

        let icon = NSImageView(image: MenuIconFactory.prismIcon(iconID, size: 22, isDark: dark))
        icon.translatesAutoresizingMaskIntoConstraints = false

        let titleL = NSTextField(labelWithString: title)
        titleL.font = .systemFont(ofSize: 16, weight: .semibold)
        titleL.textColor = PrismStyle.ink(dark: dark)

        let subL = NSTextField(labelWithString: detail)
        subL.font = .systemFont(ofSize: 12)
        subL.textColor = PrismStyle.muted(dark: dark)
        subL.lineBreakMode = .byTruncatingMiddle

        let textCol = NSStackView(views: [titleL, subL])
        textCol.orientation = .vertical
        textCol.alignment = .leading
        textCol.spacing = 2
        textCol.translatesAutoresizingMaskIntoConstraints = false

        let esc = KeyBadgeButton(text: "Esc", dark: dark) { [weak self] in self?.enterMode(.root) }
        esc.translatesAutoresizingMaskIntoConstraints = false

        head.addSubview(back)
        head.addSubview(icon)
        head.addSubview(textCol)
        head.addSubview(esc)

        NSLayoutConstraint.activate([
            back.leadingAnchor.constraint(equalTo: head.leadingAnchor, constant: 2),
            back.centerYAnchor.constraint(equalTo: head.centerYAnchor),
            back.widthAnchor.constraint(equalToConstant: 28),
            back.heightAnchor.constraint(equalToConstant: 28),

            icon.leadingAnchor.constraint(equalTo: back.trailingAnchor, constant: 10),
            icon.centerYAnchor.constraint(equalTo: head.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 22),
            icon.heightAnchor.constraint(equalToConstant: 22),

            esc.trailingAnchor.constraint(equalTo: head.trailingAnchor, constant: -2),
            esc.centerYAnchor.constraint(equalTo: head.centerYAnchor),

            textCol.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 10),
            textCol.trailingAnchor.constraint(lessThanOrEqualTo: esc.leadingAnchor, constant: -10),
            textCol.centerYAnchor.constraint(equalTo: head.centerYAnchor),
        ])
        return head
    }

    private func wrapListStack(_ rows: [PanelListRow], width: CGFloat, dark: Bool) -> NSView {
        listRows = rows
        let box = NSView()
        box.wantsLayer = true
        box.layer?.cornerRadius = 15
        box.layer?.cornerCurve = .continuous
        box.layer?.backgroundColor = PrismStyle.shade(dark: dark).cgColor
        box.layer?.borderColor = PrismStyle.line(dark: dark).cgColor
        box.layer?.borderWidth = 1
        box.translatesAutoresizingMaskIntoConstraints = false
        box.widthAnchor.constraint(equalToConstant: width).isActive = true

        let stack = NSStackView(views: rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 3
        stack.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(stack)
        for r in rows { r.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: box.topAnchor, constant: 5),
            stack.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -5),
            stack.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 5),
            stack.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -5),
        ])
        return box
    }

    /// 超过 visible 行时改为滚动，选中的行会自动滚到可见处
    private func scrollingList(_ rows: [PanelListRow], visible: Int, width: CGFloat, dark: Bool) -> NSView {
        let list = wrapListStack(rows, width: width, dark: dark)
        guard rows.count > visible else { return list }
        let height = list.fittingSize.height
        list.translatesAutoresizingMaskIntoConstraints = true
        list.frame = NSRect(x: 0, y: 0, width: width, height: height)
        let screenHeight = (screen ?? NSScreen.main)?.visibleFrame.height ?? 740
        let rowHeight = (height - 7) / CGFloat(rows.count)
        return scrollBox(list, height: min(rowHeight * CGFloat(visible) + 7, screenHeight - 200), width: width)
    }

    private func scrollBox(_ list: NSView, height: CGFloat, width: CGFloat) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = list
        NSLayoutConstraint.activate([
            scroll.widthAnchor.constraint(equalToConstant: width),
            scroll.heightAnchor.constraint(equalToConstant: height),
        ])
        return scroll
    }

    private func buildEmptyBox(title: String, subtitle: String, dark: Bool, width: CGFloat) -> NSView {
        let box = NSView()
        box.wantsLayer = true
        box.layer?.cornerRadius = 15
        box.layer?.backgroundColor = PrismStyle.shade(dark: dark).cgColor
        box.layer?.borderColor = PrismStyle.line(dark: dark).cgColor
        box.layer?.borderWidth = 1
        box.translatesAutoresizingMaskIntoConstraints = false
        box.widthAnchor.constraint(equalToConstant: width).isActive = true

        let t = NSTextField(labelWithString: title)
        t.font = .systemFont(ofSize: 14, weight: .semibold)
        t.textColor = PrismStyle.ink(dark: dark)
        let s = NSTextField(labelWithString: subtitle)
        s.font = .systemFont(ofSize: 12)
        s.textColor = PrismStyle.muted(dark: dark)

        let stack = NSStackView(views: [t, s])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: box.topAnchor, constant: 28),
            stack.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -28),
            stack.centerXAnchor.constraint(equalTo: box.centerXAnchor),
        ])
        return box
    }

    private func buildSubFooter(left: String, right: String, dark: Bool, width: CGFloat) -> NSView {
        let foot = NSView()
        foot.translatesAutoresizingMaskIntoConstraints = false
        foot.widthAnchor.constraint(equalToConstant: width).isActive = true
        foot.heightAnchor.constraint(equalToConstant: 20).isActive = true

        let l = NSTextField(labelWithString: missedMessage ?? left)
        l.font = .systemFont(ofSize: 11.5)
        l.textColor = missedMessage == nil ? PrismStyle.muted(dark: dark) : PrismStyle.warn(dark: dark)
        l.lineBreakMode = .byTruncatingTail
        l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        listHint = l
        defaultListHint = left
        l.translatesAutoresizingMaskIntoConstraints = false

        let r = NSTextField(labelWithString: right)
        r.font = .systemFont(ofSize: 11.5)
        r.textColor = PrismStyle.muted(dark: dark)
        r.translatesAutoresizingMaskIntoConstraints = false

        foot.addSubview(l)
        foot.addSubview(r)
        NSLayoutConstraint.activate([
            l.leadingAnchor.constraint(equalTo: foot.leadingAnchor, constant: 4),
            l.centerYAnchor.constraint(equalTo: foot.centerYAnchor),
            l.trailingAnchor.constraint(lessThanOrEqualTo: r.leadingAnchor, constant: -10),
            r.trailingAnchor.constraint(equalTo: foot.trailingAnchor, constant: -4),
            r.centerYAnchor.constraint(equalTo: foot.centerYAnchor),
        ])
        return foot
    }

    // MARK: - 键盘路由（物理键码，不受中文输入法阻塞，支持上下文排队与连按）

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let keyCode = event.keyCode

        // 防止按住字母产生重复触发（仅允许方向键，以及搜索时的退格重复）
        if event.isARepeat && !([123, 124, 125, 126].contains(keyCode) || (keyCode == 51 && mode == .search)) {
            return
        }

        // Esc 先收内层，再收根面板
        if keyCode == 53 {
            if mode != .root {
                enterMode(.root)
            } else {
                onDismiss()
            }
            return
        }

        // W 模式由 IMEAwareTextField 接管
        if mode == .newFile {
            super.keyDown(with: event)
            return
        }

        // ⌘ 组合不拦截（⌘W 收面板）
        if flags.contains(.command) {
            if keyCode == 13 { onDismiss() }
            return
        }

        handlePhysicalKey(keyCode: keyCode,
                          shift: flags.contains(.shift),
                          option: flags.contains(.option),
                          command: flags.contains(.command))
    }

    private func handlePhysicalKey(keyCode: UInt16, shift: Bool, option: Bool, command: Bool) {
        guard confirming == nil else { return }
        if context.isLoading { return handleKeyWhileWaiting(keyCode) }
        if context.timedOut {
            if let key = QuickKey.from(keyCode: keyCode) { executeKey(key, shift: shift) }
            return
        }
        // 防 ⌥R 刚打开面板后 Option 松得稍晚紧接 R：视为批量改名 R，不误关面板
        if mode == .root && keyCode == 15 && (HotKeyCenter.shared.wasTriggeredRecently(within: 0.25) || ProcessInfo.processInfo.systemUptime - openedAt < 0.25) {
            executeKey(.r, shift: shift)
            return
        }

        // 自绘搜索模式：直接采集物理字母/数字/空格/退格，不弹输入法
        if mode == .search {
            switch keyCode {
            case 51: // Backspace
                if !searchQuery.isEmpty { searchQuery.removeLast(); focusedListIndex = 0; rebuildUI() }
            case 126: // Up
                moveListFocus(delta: -1, count: listRows.count)
            case 125: // Down
                moveListFocus(delta: 1, count: listRows.count)
            case 36, 76: // Return
                let list = filteredSearchEntries()
                if list.indices.contains(focusedListIndex) {
                    if list[focusedListIndex].disabledReason == nil { list[focusedListIndex].run() }
                    else { NSSound.beep() }
                }
            case 49: // Space
                searchQuery.append(" ")
                focusedListIndex = 0
                rebuildUI()
            default:
                if let ch = Self.asciiCharFrom(keyCode: keyCode) {
                    searchQuery.append(ch)
                    focusedListIndex = 0
                    rebuildUI()
                }
            }
            return
        }

        // 方向键与回车
        switch keyCode {
        case 123, 124, 125, 126: // Left / Right / Down / Up
            handleArrow(keyCode: keyCode, option: option)
            return
        case 36, 76: // Return
            handleReturnInCurrentMode()
            return
        case 51 where mode == .pdfMerge: // Backspace
            removePDF(at: focusedListIndex)
            return
        case 48: // Tab
            if mode == .root {
                let all = QuickKey.allCases
                let idx = all.firstIndex(of: highlightedKey) ?? 0
                focusKey(all[(idx + (shift ? -1 : 1) + all.count) % all.count])
            }
            return
        default:
            break
        }

        // 数字键 1–9
        if let digit = Self.digitFrom(keyCode: keyCode), digit >= 1 {
            handleDigit(digit)
            return
        }

        // 空格进入自绘搜索
        if keyCode == 49 && mode == .root {
            searchQuery = ""
            enterMode(.search)
            return
        }

        if keyCode == 38, mode == .root {
            openDelivery()
            return
        }
        // 15 键字母与连按（QQ / FF / SS / CC / GG）
        if let qk = QuickKey.from(keyCode: keyCode) {
            switch mode {
            case .root:
                executeKey(qk, shift: shift)
            case .pathCopy where qk == .q:
                executePathCopy(context.config.lastChoices.pathFormat)
            case .imageProcess where qk == .f:
                executeImageProcess(preset: context.config.lastChoices.imagePreset)
            case .folderList(let activeKey) where qk == activeKey:
                repeatFolderAction(key: activeKey)
            default:
                break
            }
        }
    }

    private func handleArrow(keyCode: UInt16, option: Bool) {
        switch mode {
        case .root:
            let all = QuickKey.allCases
            let idx = all.firstIndex(of: highlightedKey) ?? 0
            let delta: Int = switch keyCode {
            case 123: -1
            case 124: 1
            case 126: -5
            case 125: 5
            default: 0
            }
            focusKey(all[(idx + delta + all.count) % all.count])
        case .pathCopy, .folderList, .imageProcess:
            if keyCode == 126 || keyCode == 125 {
                moveListFocus(delta: keyCode == 125 ? 1 : -1, count: listRows.count)
            }
        case .pdfMerge:
            if keyCode == 126 || keyCode == 125 {
                let delta = keyCode == 125 ? 1 : -1
                if option {
                    reorderPDF(from: focusedListIndex, to: focusedListIndex + delta)
                } else if !pdfItems.isEmpty {
                    focusPDF((focusedListIndex + delta + pdfItems.count) % pdfItems.count)
                }
            }
        default:
            break
        }
    }

    private func moveListFocus(delta: Int, count: Int) {
        guard count > 0 else { return }
        // -1 表示还没有选中任何一行
        let next = focusedListIndex < 0 ? (delta > 0 ? 0 : count - 1) : (focusedListIndex + delta + count) % count
        focusListRow(at: next)
    }

    private func focusListRow(at index: Int) {
        guard listRows.indices.contains(index) else { return }
        if listRows.indices.contains(focusedListIndex) {
            listRows[focusedListIndex].focused = false
        }
        focusedListIndex = index
        let row = listRows[index]
        row.focused = true
        row.scrollToVisible(row.bounds.insetBy(dx: 0, dy: -6))
        if missedMessage != nil {
            missedMessage = nil
            showHint(defaultListHint, warn: false)
        }
        // 混选时末行只把焦点移到「合并 PDF」，保留已选图片档位。
        if mode == .imageProcess, ImageProcessPreset.allCases.indices.contains(index) {
            imageRows[selectedImagePreset]?.setChecked(false)
            selectedImagePreset = ImageProcessPreset.allCases[index]
            imageRows[selectedImagePreset]?.setChecked(true)
            updateImageControls()
        }
    }

    private func handleDigit(_ digit: Int) {
        let idx = digit - 1
        switch mode {
        case .root:
            if idx < 5 { triggerFolderSlot(idx) }
        case .pathCopy:
            let all = PathCopyFormat.allCases
            if all.indices.contains(idx) { executePathCopy(all[idx]) }
        case .folderList(let key):
            let folders = context.config.orderedFoldersForQuickAccess(includeMissing: true)
            if folders.indices.contains(idx) { executeFolderAction(key: key, folder: folders[idx]) }
        case .imageProcess:
            let all = ImageProcessPreset.allCases
            if all.indices.contains(idx) {
                executeImageProcess(preset: all[idx])
            } else if idx == all.count, canMergePDFs {
                openPDFMerge()
            }
        default:
            break
        }
    }

    private func handleReturnInCurrentMode() {
        switch mode {
        case .root:
            executeKey(highlightedKey, shift: false)
        case .pathCopy:
            let all = PathCopyFormat.allCases
            if all.indices.contains(focusedListIndex) { executePathCopy(all[focusedListIndex]) }
        case .folderList(let key):
            let folders = context.config.orderedFoldersForQuickAccess(includeMissing: true)
            if folders.indices.contains(focusedListIndex) {
                executeFolderAction(key: key, folder: folders[focusedListIndex])
            } else if !folders.isEmpty {
                repeatFolderAction(key: key)
            }
        case .imageProcess:
            if ImageProcessPreset.allCases.indices.contains(focusedListIndex) {
                executeImageProcess(preset: selectedImagePreset)
            } else {
                openPDFMerge()
            }
        case .pdfMerge:
            mergePDFsTapped()
        default:
            break
        }
    }

    // MARK: - QuickLook 缩略图异步加载（关闭即取消释放）

    /// 缩略图在面板打开期间保留，从二级界面返回时直接用
    private func loadThumbnailsAsync() {
        cancelThumbnails()
        guard !context.isLoading, !context.timedOut, let fan = thumbFanView else { return }
        let urls = context.isBlank ? [context.workingFolder].compactMap { $0 } : Array(context.selection.prefix(3))
        let scale = screen?.backingScaleFactor ?? 2.0

        for (idx, url) in urls.enumerated() {
            if let ready = thumbnails[url] {
                fan.setThumbnail(ready.image, isIcon: ready.isIcon, at: idx)
                continue
            }
            // 没有预览图的文件和文件夹会得到系统图标，同样在后台读取
            let req = QLThumbnailGenerator.Request(
                fileAt: url,
                size: CGSize(width: 48, height: 48),
                scale: scale,
                representationTypes: .all
            )
            activeThumbRequests.append(req)
            QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { [weak self, weak fan] rep, _ in
                guard let rep else { return }
                let image = rep.nsImage, isIcon = rep.type == .icon
                DispatchQueue.main.async {
                    guard let self, !self.isClosed else { return }
                    self.thumbnails[url] = (image, isIcon)
                    fan?.setThumbnail(image, isIcon: isIcon, at: idx)
                }
            }
        }
    }

    private func cancelThumbnails() {
        for req in activeThumbRequests {
            QLThumbnailGenerator.shared.cancel(req)
        }
        activeThumbRequests.removeAll()
    }

    // MARK: - 键码映射辅助

    private static func digitFrom(keyCode: UInt16) -> Int? {
        switch keyCode {
        case 18, 83: return 1
        case 19, 84: return 2
        case 20, 85: return 3
        case 21, 86: return 4
        case 23, 87: return 5
        case 22, 88: return 6
        case 26, 89: return 7
        case 28, 91: return 8
        case 25, 92: return 9
        default: return nil
        }
    }

    private static func asciiCharFrom(keyCode: UInt16) -> Character? {
        let map: [UInt16: Character] = [
            0: "a", 11: "b", 8: "c", 2: "d", 14: "e", 3: "f", 5: "g", 4: "h", 34: "i",
            38: "j", 40: "k", 37: "l", 46: "m", 45: "n", 31: "o", 35: "p", 12: "q", 15: "r",
            1: "s", 17: "t", 32: "u", 9: "v", 13: "w", 7: "x", 16: "y", 6: "z",
            18: "1", 19: "2", 20: "3", 21: "4", 23: "5", 22: "6", 26: "7", 28: "8", 25: "9", 29: "0",
        ]
        return map[keyCode]
    }

    private static func readShowHiddenPref() -> Bool {
        let val = CFPreferencesCopyAppValue("AppleShowAllFiles" as CFString, "com.apple.finder" as CFString)
        if let boolVal = val as? Bool { return boolVal }
        if let strVal = val as? String { return strVal.uppercased() == "YES" || strVal.lowercased() == "true" }
        return false
    }
}

// MARK: - 棱光顶部入射分光与导引光路图层

private final class EdgeRefractionLayer: NSView {
    var isSubView: Bool = false { didSet { needsDisplay = true } }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard !PrismStyle.reduceTransparency, let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        let scaleX = bounds.width / 476.0
        let scaleY = bounds.height / 96.0
        ctx.translateBy(x: 0, y: bounds.height)
        ctx.scaleBy(x: scaleX, y: -scaleY)
        if isSubView { ctx.setAlpha(0.45) }

        // 左上入射光晕
        let colors = [
            PrismStyle.hex(0xFFFFFF, alpha: 0.72).cgColor,
            PrismStyle.hex(0xBBFCFF, alpha: 0.45).cgColor,
            PrismStyle.hex(0x46EEFF, alpha: 0.16).cgColor,
            PrismStyle.hex(0x0095FF, alpha: 0.0).cgColor,
        ] as CFArray
        if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 0.2, 0.5, 1]) {
            ctx.saveGState()
            ctx.translateBy(x: 9, y: 27)
            ctx.scaleBy(x: 1.0, y: 39.0 / 84.0)
            ctx.drawRadialGradient(grad, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 84, options: [])
            ctx.restoreGState()
        }

        // 三道棱镜分光弧线
        let curves: [(String, NSColor, CGFloat, CGFloat)] = [
            ("M-7 28C81 38 95 131 503 -29", PrismStyle.hex(0x8DFFFF), 1.0, 0.65),
            ("M-7 28C66 28 108 125 509 -10", PrismStyle.hex(0xB1FAFF), 0.75, 0.30),
            ("M-7 28C73 18 88 132 498 15", PrismStyle.hex(0xF9A3E8), 0.85, 0.40),
        ]
        ctx.setLineCap(.round)
        for (d, color, width, alpha) in curves {
            let p = SVGPathParser.parse(d)
            ctx.saveGState()
            ctx.setShadow(offset: .zero, blur: 5, color: color.withAlphaComponent(0.45).cgColor)
            ctx.addPath(p)
            ctx.setStrokeColor(color.withAlphaComponent(alpha).cgColor)
            ctx.setLineWidth(width)
            ctx.strokePath()
            ctx.restoreGState()
        }

        // 左边入射亮点
        let spark = CGMutablePath()
        spark.move(to: CGPoint(x: 0, y: 17))
        spark.addLine(to: CGPoint(x: 2, y: 28))
        spark.addLine(to: CGPoint(x: 34, y: 19))
        spark.addLine(to: CGPoint(x: 2, y: 30))
        spark.addLine(to: CGPoint(x: 0, y: 60))
        ctx.addPath(spark)
        ctx.setFillColor(NSColor.white.withAlphaComponent(0.92).cgColor)
        ctx.fillPath()

        ctx.restoreGState()
    }
}

/// 导引光路层：从指针入射处 (1.5, top-29) 贴左内侧下行，提前 13pt 拐入目标键底边缝，收束于底边中心 2pt 亮点
private final class LightPathOverlay: NSView {
    private let glowLayer = CAShapeLayer()
    private let coreLayer = CAShapeLayer()
    private let gradientLayer = CAGradientLayer()
    private let hookLayer = CAShapeLayer()
    private let dotLayer = CAShapeLayer()

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true

        glowLayer.fillColor = nil
        glowLayer.lineCap = .round
        glowLayer.lineJoin = .round
        glowLayer.lineWidth = 4.5
        glowLayer.opacity = 0.56

        coreLayer.fillColor = nil
        coreLayer.lineCap = .round
        coreLayer.lineJoin = .round
        coreLayer.lineWidth = 1.15

        gradientLayer.startPoint = CGPoint(x: 0, y: 1)
        gradientLayer.endPoint = CGPoint(x: 1, y: 0)
        gradientLayer.mask = coreLayer

        hookLayer.fillColor = nil
        hookLayer.lineCap = .round
        hookLayer.lineJoin = .round
        hookLayer.lineWidth = 1.5

        dotLayer.fillColor = NSColor.white.cgColor

        layer?.addSublayer(glowLayer)
        layer?.addSublayer(gradientLayer)
        layer?.addSublayer(hookLayer)
        layer?.addSublayer(dotLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func clear() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        glowLayer.path = nil
        coreLayer.path = nil
        hookLayer.path = nil
        dotLayer.path = nil
        CATransaction.commit()
    }

    func update(panelHeight: CGFloat, gridMinX: CGFloat, targetRect: NSRect, tint: NSColor, dark: Bool) {
        let reduceTrans = PrismStyle.reduceTransparency
        let originX: CGFloat = 1.5
        let originY = panelHeight - 29.0
        let gutterX = max(5.0, gridMinX - 6.0)
        let seamY = targetRect.minY - 2.0
        let targetX = targetRect.midX
        let tipY = targetRect.minY + 3.5

        let path = CGMutablePath()
        path.move(to: CGPoint(x: originX, y: originY))
        path.addCurve(to: CGPoint(x: gutterX, y: seamY + 13),
                      control1: CGPoint(x: originX, y: originY - 45),
                      control2: CGPoint(x: gutterX, y: seamY + 64))
        path.addQuadCurve(to: CGPoint(x: gutterX + 17, y: seamY),
                          control: CGPoint(x: gutterX, y: seamY))
        let bendStart = max(gutterX + 17, targetX - 30)
        path.addLine(to: CGPoint(x: bendStart, y: seamY))
        path.addQuadCurve(to: CGPoint(x: targetX, y: tipY),
                          control: CGPoint(x: targetX - 14, y: seamY))

        let hook = CGMutablePath()
        hook.move(to: CGPoint(x: bendStart, y: seamY))
        hook.addQuadCurve(to: CGPoint(x: targetX, y: tipY),
                          control: CGPoint(x: targetX - 14, y: seamY))

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradientLayer.frame = bounds
        glowLayer.frame = bounds
        coreLayer.frame = bounds
        hookLayer.frame = bounds
        dotLayer.frame = bounds

        let cyan = PrismStyle.hex(0x65F9FF)
        gradientLayer.colors = [cyan.cgColor, tint.cgColor]

        glowLayer.isHidden = reduceTrans
        glowLayer.path = reduceTrans ? nil : path
        glowLayer.strokeColor = tint.withAlphaComponent(dark ? 0.55 : 0.38).cgColor
        glowLayer.shadowColor = tint.cgColor
        glowLayer.shadowRadius = 4.5
        glowLayer.shadowOpacity = dark ? 0.72 : 0.45
        glowLayer.shadowOffset = .zero

        coreLayer.path = path
        hookLayer.path = hook
        hookLayer.strokeColor = tint.cgColor
        dotLayer.path = CGPath(ellipseIn: CGRect(x: targetX - 2, y: tipY - 2, width: 4, height: 4), transform: nil)
        CATransaction.commit()
    }
}

// MARK: - 根面板子组件（缩略图扇面、数字槽、键帽、按钮）

private final class ThumbnailFanView: NSView {
    private var cards: [NSImageView] = []

    init(urls: [URL]) {
        super.init(frame: .zero)
        wantsLayer = true

        // 先按类型放通用图标，不访问磁盘；真实图标和预览图随后补上
        let items = urls.isEmpty ? [NSWorkspace.shared.icon(for: .folder)] : urls.map {
            NSWorkspace.shared.icon(for: $0.hasDirectoryPath ? .folder : UTType(filenameExtension: $0.pathExtension) ?? .data)
        }

        let configs: [(x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat, deg: CGFloat)] = items.count == 1
            ? [(11, 2, 44, 40, -5)]
            : [(1, 2, 42, 38, -16), (13, 5, 42, 38, -2), (23, 0, 42, 38, 12)]

        for (i, img) in items.enumerated() {
            let cfg = configs[min(i, configs.count - 1)]
            let card = NSImageView(frame: NSRect(x: cfg.x, y: cfg.y, width: cfg.w, height: cfg.h))
            card.image = img
            card.imageScaling = .scaleProportionallyUpOrDown
            card.wantsLayer = true
            card.layer?.cornerRadius = 4
            card.layer?.masksToBounds = true
            card.layer?.borderColor = NSColor.white.withAlphaComponent(0.9).cgColor
            card.layer?.borderWidth = items.count > 1 ? 1.5 : 0
            card.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.12).cgColor
            card.frameCenterRotation = -cfg.deg
            addSubview(card)
            cards.append(card)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func setThumbnail(_ image: NSImage, isIcon: Bool, at index: Int) {
        guard cards.indices.contains(index) else { return }
        cards[index].image = image
        if !isIcon { cards[index].imageScaling = .scaleAxesIndependently }
    }
}

private final class SearchPillButton: NSView {
    private let onTap: () -> Void
    private var tracking: NSTrackingArea?
    private let dark: Bool

    init(dark: Bool, onTap: @escaping () -> Void) {
        self.dark = dark
        self.onTap = onTap
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 13
        layer?.cornerCurve = .continuous
        layer?.backgroundColor = PrismStyle.shade(dark: dark).cgColor
        layer?.borderColor = PrismStyle.line(dark: dark).cgColor
        layer?.borderWidth = 1

        let icon = NSImageView(image: NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = PrismStyle.muted(dark: dark)
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.widthAnchor.constraint(equalToConstant: 13).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 13).isActive = true

        let label = NSTextField(labelWithString: L10n.text("搜索"))
        label.font = .systemFont(ofSize: 12)
        label.textColor = PrismStyle.ink(dark: dark)

        let kbd = makeKeycapView(L10n.text("空格"), dark: dark)

        let row = NSStackView(views: [icon, label, kbd])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)

        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(L10n.text("搜索全部动作，快捷键空格"))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func accessibilityPerformPress() -> Bool { onTap(); return true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        layer?.backgroundColor = PrismStyle.mark(dark: dark).cgColor
    }

    override func mouseExited(with event: NSEvent) {
        layer?.backgroundColor = PrismStyle.shade(dark: dark).cgColor
    }

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onTap() }
    }
}

private final class FolderSlotView: NSView {
    private let onTap: () -> Void
    private let dark: Bool
    private var tracking: NSTrackingArea?

    init(slot: FolderSlot, isMissing: Bool, dark: Bool, onTap: @escaping () -> Void) {
        self.dark = dark
        self.onTap = onTap
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.cornerCurve = .continuous

        let isEmpty = slot.folder == nil

        let topRow = NSStackView()
        topRow.orientation = .horizontal
        topRow.alignment = .centerY
        topRow.spacing = 4

        let iconImage: NSImage
        if isEmpty {
            iconImage = NSImage(systemSymbolName: "plus", accessibilityDescription: nil) ?? NSImage()
        } else if isMissing {
            iconImage = NSImage(systemSymbolName: "externaldrive.badge.exclamationmark", accessibilityDescription: nil) ?? NSImage()
        } else {
            iconImage = MenuIconFactory.prismIcon("folder", size: 14, isDark: dark)
        }
        let iv = NSImageView(image: iconImage)
        iv.translatesAutoresizingMaskIntoConstraints = false
        iv.widthAnchor.constraint(equalToConstant: 14).isActive = true
        iv.heightAnchor.constraint(equalToConstant: 14).isActive = true
        if isEmpty || isMissing {
            iv.contentTintColor = isMissing ? PrismStyle.warn(dark: dark) : PrismStyle.off(dark: dark)
        }
        topRow.addArrangedSubview(iv)

        let num = NSTextField(labelWithString: "\(slot.number)")
        num.font = PrismStyle.roundedFont(size: 13.5, weight: .semibold)
        num.textColor = (isEmpty || isMissing) ? PrismStyle.off(dark: dark) : PrismStyle.ink(dark: dark)
        topRow.addArrangedSubview(num)

        if isMissing {
            let bang = NSTextField(labelWithString: "!")
            bang.font = PrismStyle.roundedFont(size: 11, weight: .bold)
            bang.textColor = PrismStyle.warn(dark: dark)
            topRow.addArrangedSubview(bang)
        }

        let name = NSTextField(labelWithString: slot.folder?.name ?? L10n.text("未固定"))
        name.font = .systemFont(ofSize: 11.5, weight: .medium)
        name.textColor = (isEmpty || isMissing) ? PrismStyle.off(dark: dark) : PrismStyle.ink(dark: dark)
        name.lineBreakMode = .byTruncatingMiddle
        name.alignment = .center

        let stack = NSStackView(views: [topRow, name])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        toolTip = slot.folder?.path ?? L10n.text("在「设置 → 常用目录」中固定目录")
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(L10n.text("数字键 %@，%@%@", slot.number, slot.folder?.name ?? L10n.text("未固定"), isMissing ? L10n.text("，未连接") : ""))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func accessibilityPerformPress() -> Bool { onTap(); return true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        layer?.backgroundColor = PrismStyle.mark(dark: dark).cgColor
    }

    override func mouseExited(with event: NSEvent) {
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onTap() }
    }
}

/// 单个左手按键键帽（带顶部图标+字母、中间名称、以及支持连按的 5 颗键专属连按副标签）
private final class KeyCapView: NSView {
    let key: QuickKey
    private let iconID: String
    private let enabled: Bool
    private let dark: Bool
    private var isActive: Bool
    private let onHover: () -> Void
    private let onTap: () -> Void

    private let bgLayer = CAGradientLayer()
    private let borderLayer = CAShapeLayer()
    private let bottomGlowBar = CAGradientLayer()
    private let iconView = NSImageView()
    private let letterLabel: NSTextField
    private let titleLabel: NSTextField
    private let subLabel: NSTextField?
    private var tracking: NSTrackingArea?

    init(key: QuickKey,
         iconID: String,
         title: String,
         doubleTapNote: String?,
         enabled: Bool,
         active: Bool,
         dark: Bool,
         onHover: @escaping () -> Void,
         onTap: @escaping () -> Void) {
        self.key = key
        self.iconID = iconID
        self.enabled = enabled
        self.isActive = active
        self.dark = dark
        self.onHover = onHover
        self.onTap = onTap

        self.letterLabel = NSTextField(labelWithString: key.rawValue)
        self.titleLabel = NSTextField(labelWithString: title)
        self.subLabel = doubleTapNote.map { NSTextField(labelWithString: $0) }

        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = false

        bgLayer.cornerRadius = 14
        bgLayer.cornerCurve = .continuous
        bgLayer.startPoint = CGPoint(x: 0.1, y: 1.0)
        bgLayer.endPoint = CGPoint(x: 0.9, y: 0.0)
        layer?.addSublayer(bgLayer)

        borderLayer.fillColor = nil
        layer?.addSublayer(borderLayer)

        bottomGlowBar.startPoint = CGPoint(x: 0, y: 0.5)
        bottomGlowBar.endPoint = CGPoint(x: 1, y: 0.5)
        bottomGlowBar.cornerRadius = 1
        layer?.addSublayer(bottomGlowBar)

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.widthAnchor.constraint(equalToConstant: 20).isActive = true
        iconView.heightAnchor.constraint(equalToConstant: 20).isActive = true

        letterLabel.font = PrismStyle.roundedFont(size: 16, weight: .semibold)
        letterLabel.alignment = .center

        let topRow = NSStackView(views: [iconView, letterLabel])
        topRow.orientation = .horizontal
        topRow.alignment = .centerY
        topRow.spacing = 12

        titleLabel.font = .systemFont(ofSize: 12, weight: .medium)
        titleLabel.alignment = .center
        titleLabel.lineBreakMode = .byTruncatingTail

        var stackViews: [NSView] = [topRow, titleLabel]
        if let subLabel {
            subLabel.font = .systemFont(ofSize: 10, weight: .medium)
            subLabel.alignment = .center
            subLabel.lineBreakMode = .byTruncatingTail
            stackViews.append(subLabel)
        }

        let col = NSStackView(views: stackViews)
        col.orientation = .vertical
        col.alignment = .centerX
        col.spacing = subLabel == nil ? 4 : 1.5
        col.translatesAutoresizingMaskIntoConstraints = false
        addSubview(col)

        NSLayoutConstraint.activate([
            col.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            col.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            col.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityEnabled(enabled)
        applyVisualState(animated: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func accessibilityPerformPress() -> Bool { onTap(); return true }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bgLayer.frame = bounds
        borderLayer.frame = bounds
        let inset: CGFloat = isActive ? 0.7 : 0.5
        borderLayer.path = CGPath(roundedRect: bounds.insetBy(dx: inset, dy: inset),
                                  cornerWidth: 14 - inset, cornerHeight: 14 - inset, transform: nil)
        let glowW = bounds.width * 0.76
        bottomGlowBar.frame = CGRect(x: (bounds.width - glowW) / 2, y: 0.5, width: glowW, height: 2)
        CATransaction.commit()
    }

    func setActive(_ active: Bool) {
        guard isActive != active else { return }
        isActive = active
        applyVisualState(animated: !PrismStyle.reduceMotion)
    }

    func shake() {
        guard let layer else { return }
        if PrismStyle.reduceMotion {
            let anim = CABasicAnimation(keyPath: "opacity")
            anim.fromValue = 0.55
            anim.toValue = 1.0
            anim.duration = 0.10
            layer.add(anim, forKey: "pulse")
        } else {
            let anim = CAKeyframeAnimation(keyPath: "transform.translation.x")
            anim.values = [0, -3, 2, -2, 1, 0]
            anim.duration = 0.18
            anim.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(anim, forKey: "shake")
        }
    }

    private func applyVisualState(animated: Bool) {
        let tone = MenuIconFactory.primaryTone(for: iconID)
        let tint = tone.color(dark: dark)
        let ray = tone.rayColor
        let whiteIcon = isActive && dark && enabled

        iconView.image = MenuIconFactory.prismIcon(iconID, size: 20, dimmed: !enabled,
                                                   whiteOverride: whiteIcon, isDark: dark)

        if !enabled {
            letterLabel.textColor = PrismStyle.off(dark: dark).withAlphaComponent(0.85)
            titleLabel.textColor = PrismStyle.off(dark: dark).withAlphaComponent(0.85)
            subLabel?.textColor = PrismStyle.off(dark: dark).withAlphaComponent(0.75)
        } else if isActive {
            letterLabel.textColor = dark ? .white : PrismStyle.ink(dark: false)
            titleLabel.textColor = dark ? .white : PrismStyle.ink(dark: false)
            subLabel?.textColor = dark ? NSColor.white.withAlphaComponent(0.88) : PrismStyle.ink(dark: false).withAlphaComponent(0.85)
        } else {
            letterLabel.textColor = PrismStyle.muted(dark: dark)
            titleLabel.textColor = PrismStyle.ink(dark: dark)
            // 副标签在深浅实底上均 ≥ 4.5:1 对比度
            subLabel?.textColor = dark ? PrismStyle.hex(0xB8D4EE) : PrismStyle.hex(0x36506E)
        }

        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        CATransaction.setAnimationDuration(0.11)

        if !enabled {
            let bg = PrismStyle.wash(dark: dark)
            bgLayer.colors = [bg.cgColor, bg.cgColor]
            borderLayer.strokeColor = PrismStyle.line(dark: dark).cgColor
            borderLayer.lineWidth = 1.0
            bottomGlowBar.isHidden = true
            layer?.shadowOpacity = 0
            layer?.transform = CATransform3DIdentity
        } else if isActive {
            if dark {
                bgLayer.colors = [
                    ray.withAlphaComponent(0.42).cgColor,
                    PrismStyle.hex(0x19264B, alpha: 0.92).cgColor,
                    ray.withAlphaComponent(0.28).cgColor,
                ]
            } else {
                bgLayer.colors = [
                    NSColor.white.withAlphaComponent(0.92).cgColor,
                    ray.withAlphaComponent(0.18).cgColor,
                ]
            }
            borderLayer.strokeColor = (dark ? tint : ray.withAlphaComponent(0.88)).cgColor
            borderLayer.lineWidth = PrismStyle.increaseContrast ? 2.0 : 1.25
            bottomGlowBar.isHidden = PrismStyle.reduceTransparency
            bottomGlowBar.colors = [
                NSColor.clear.cgColor,
                tint.cgColor,
                NSColor.white.cgColor,
                tint.cgColor,
                NSColor.clear.cgColor,
            ]
            if !PrismStyle.reduceTransparency {
                layer?.shadowColor = ray.cgColor
                layer?.shadowRadius = 10
                layer?.shadowOpacity = dark ? 0.42 : 0.28
                layer?.shadowOffset = CGSize(width: 0, height: -3)
            }
            layer?.transform = PrismStyle.reduceMotion ? CATransform3DIdentity : CATransform3DMakeTranslation(0, 2, 0)
        } else {
            if dark {
                bgLayer.colors = [
                    PrismStyle.hex(0xD0EFFF, alpha: 0.14).cgColor,
                    PrismStyle.hex(0xAABFFF, alpha: 0.06).cgColor,
                    PrismStyle.hex(0xFFFFFF, alpha: 0.09).cgColor,
                ]
            } else {
                bgLayer.colors = [
                    NSColor.white.withAlphaComponent(0.82).cgColor,
                    NSColor.white.withAlphaComponent(0.55).cgColor,
                ]
            }
            borderLayer.strokeColor = (dark ? PrismStyle.line(dark: true) : PrismStyle.hex(0x405F8F, alpha: 0.18)).cgColor
            borderLayer.lineWidth = 1.0
            bottomGlowBar.isHidden = true
            layer?.shadowOpacity = 0
            layer?.transform = CATransform3DIdentity
        }
        CATransaction.commit()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        onHover()
    }

    override func mouseDown(with event: NSEvent) {
        if !PrismStyle.reduceMotion {
            layer?.transform = CATransform3DMakeScale(0.98, 0.98, 1)
        }
    }

    override func mouseUp(with event: NSEvent) {
        applyVisualState(animated: false)
        if bounds.contains(convert(event.locationInWindow, from: nil)) {
            onTap()
        }
    }
}

// MARK: - 内联列表行与小控件

private func makeKeycapView(_ text: String, dark: Bool) -> NSView {
    let l = NSTextField(labelWithString: text)
    return makeKeycapView(l, dark: dark)
}

private func makeKeycapView(_ l: NSTextField, dark: Bool) -> NSView {
    let box = NSView()
    box.wantsLayer = true
    box.layer?.cornerRadius = 5
    box.layer?.backgroundColor = PrismStyle.wash(dark: dark).cgColor
    box.layer?.borderColor = PrismStyle.line(dark: dark).cgColor
    box.layer?.borderWidth = 1

    l.font = PrismStyle.roundedFont(size: 11.5, weight: .semibold)
    l.textColor = PrismStyle.ink(dark: dark)
    l.alignment = .center
    l.translatesAutoresizingMaskIntoConstraints = false
    box.addSubview(l)
    NSLayoutConstraint.activate([
        box.widthAnchor.constraint(greaterThanOrEqualToConstant: 21),
        box.heightAnchor.constraint(equalToConstant: 19),
        l.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 5),
        l.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -5),
        l.centerYAnchor.constraint(equalTo: box.centerYAnchor),
    ])
    return box
}

private final class FooterUndoButton: NSView {
    private let enabled: Bool
    private let onTap: () -> Void

    init(text: String, enabled: Bool, dark: Bool, onTap: @escaping () -> Void) {
        self.enabled = enabled
        self.onTap = onTap
        super.init(frame: .zero)
        let kbd = makeKeycapView("Z", dark: dark)
        let l = NSTextField(labelWithString: text)
        l.font = .systemFont(ofSize: 12)
        l.textColor = enabled ? PrismStyle.muted(dark: dark) : PrismStyle.off(dark: dark).withAlphaComponent(0.75)
        l.lineBreakMode = .byTruncatingMiddle
        l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let row = NSStackView(views: [kbd, l])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func mouseUp(with event: NSEvent) {
        if enabled && bounds.contains(convert(event.locationInWindow, from: nil)) { onTap() }
    }
}

private final class BackCircleButton: NSView {
    private let onTap: () -> Void
    private let dark: Bool
    private var tracking: NSTrackingArea?

    init(dark: Bool, onTap: @escaping () -> Void) {
        self.dark = dark
        self.onTap = onTap
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.backgroundColor = PrismStyle.wash(dark: dark).cgColor
        layer?.borderColor = PrismStyle.line(dark: dark).cgColor
        layer?.borderWidth = 1

        let iv = NSImageView(image: NSImage(systemSymbolName: "chevron.left", accessibilityDescription: L10n.text("返回")) ?? NSImage())
        iv.contentTintColor = PrismStyle.ink(dark: dark)
        iv.translatesAutoresizingMaskIntoConstraints = false
        addSubview(iv)
        NSLayoutConstraint.activate([
            iv.centerXAnchor.constraint(equalTo: centerXAnchor),
            iv.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(L10n.text("返回主面板"))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func accessibilityPerformPress() -> Bool { onTap(); return true }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        tracking = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self)
        addTrackingArea(tracking!)
    }
    override func mouseEntered(with event: NSEvent) { layer?.backgroundColor = PrismStyle.mark(dark: dark).cgColor }
    override func mouseExited(with event: NSEvent) { layer?.backgroundColor = PrismStyle.wash(dark: dark).cgColor }
    override func mouseUp(with event: NSEvent) { if bounds.contains(convert(event.locationInWindow, from: nil)) { onTap() } }
}

private final class KeyBadgeButton: NSView {
    private let onTap: () -> Void
    init(text: String, dark: Bool, onTap: @escaping () -> Void) {
        self.onTap = onTap
        super.init(frame: .zero)
        let kbd = makeKeycapView(text, dark: dark)
        kbd.translatesAutoresizingMaskIntoConstraints = false
        addSubview(kbd)
        NSLayoutConstraint.activate([
            kbd.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            kbd.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            kbd.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            kbd.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
        ])
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
    override func mouseUp(with event: NSEvent) { if bounds.contains(convert(event.locationInWindow, from: nil)) { onTap() } }
}

private final class SegmentChipButton: NSView {
    private let onTap: () -> Void
    init(title: String, active: Bool, dark: Bool, onTap: @escaping () -> Void) {
        self.onTap = onTap
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.backgroundColor = active ? PrismStyle.paper(dark: dark).cgColor : NSColor.clear.cgColor
        if active {
            layer?.borderColor = PrismStyle.glassLine(dark: dark).cgColor
            layer?.borderWidth = 1
        }
        let l = NSTextField(labelWithString: title)
        l.font = .systemFont(ofSize: 12, weight: active ? .semibold : .regular)
        l.textColor = active ? PrismStyle.ink(dark: dark) : PrismStyle.muted(dark: dark)
        l.alignment = .center
        l.translatesAutoresizingMaskIntoConstraints = false
        addSubview(l)
        NSLayoutConstraint.activate([
            l.centerXAnchor.constraint(equalTo: centerXAnchor),
            l.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
    override func mouseUp(with event: NSEvent) { if bounds.contains(convert(event.locationInWindow, from: nil)) { onTap() } }
}

private protocol PanelListRow: NSView {
    var focused: Bool { get set }
}

private final class ChoiceRowView: NSView, PanelListRow {
    private weak var detailField: NSTextField?
    private weak var trailingField: NSTextField?
    private weak var checkmark: NSImageView?

    func updateEstimate(detail: String, trailing: String) {
        detailField?.stringValue = detail
        trailingField?.stringValue = trailing
    }

    func setChecked(_ checked: Bool) {
        checkmark?.isHidden = !checked
    }

    private let onTap: () -> Void
    private let dark: Bool
    var focused: Bool {
        didSet { applyBg(hovered: false) }
    }
    private let disabled: Bool
    private var tracking: NSTrackingArea?

    init(number: Int?,
         title: String,
         detail: String,
         trailingText: String?,
         trailingWarn: Bool,
         checked: Bool? = nil,
         focused: Bool,
         disabled: Bool,
         dark: Bool,
         onTap: @escaping () -> Void) {
        self.onTap = onTap
        self.dark = dark
        self.focused = focused
        self.disabled = disabled
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 11
        layer?.cornerCurve = .continuous
        applyBg(hovered: false)

        let kbd = makeKeycapView(number.map(String.init) ?? "·", dark: dark)
        let t = NSTextField(labelWithString: title)
        t.font = .systemFont(ofSize: 13, weight: .semibold)
        t.textColor = disabled ? PrismStyle.off(dark: dark) : PrismStyle.ink(dark: dark)
        t.lineBreakMode = .byTruncatingTail

        let d = NSTextField(labelWithString: detail)
        detailField = d
        d.font = .systemFont(ofSize: 11)
        d.textColor = PrismStyle.dim(dark: dark)
        d.lineBreakMode = .byTruncatingMiddle

        let textCol = NSStackView(views: [t, d])
        textCol.orientation = .vertical
        textCol.alignment = .leading
        textCol.spacing = 2
        textCol.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textCol.setHuggingPriority(.init(1), for: .horizontal)

        var views: [NSView] = [kbd, textCol]
        if let trailingText {
            let tr = NSTextField(labelWithString: trailingText)
            trailingField = tr
            tr.font = .systemFont(ofSize: 11.5, weight: trailingWarn ? .semibold : .regular)
            tr.textColor = trailingWarn ? PrismStyle.warn(dark: dark) : PrismStyle.muted(dark: dark)
            tr.setContentHuggingPriority(.required, for: .horizontal)
            views.append(tr)
        }
        if let checked {
            let chk = NSImageView(image: NSImage(systemSymbolName: "checkmark", accessibilityDescription: L10n.text("已选")) ?? NSImage())
            chk.contentTintColor = PrismStyle.blue(dark: dark)
            chk.setContentHuggingPriority(.required, for: .horizontal)
            chk.isHidden = !checked
            checkmark = chk
            views.append(chk)
        }

        let row = NSStackView(views: views)
        row.distribution = .fill
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 49),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(number.map { L10n.text("%@，%@，%@", $0, title, detail) } ?? L10n.text("%@，%@", title, detail))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func accessibilityPerformPress() -> Bool { onTap(); return true }

    private func applyBg(hovered: Bool) {
        if focused || hovered {
            layer?.backgroundColor = PrismStyle.mark(dark: dark).cgColor
            layer?.borderColor = PrismStyle.glassLine(dark: dark).cgColor
            layer?.borderWidth = 1
        } else {
            layer?.backgroundColor = NSColor.clear.cgColor
            layer?.borderWidth = 0
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        tracking = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self)
        addTrackingArea(tracking!)
    }
    override func mouseEntered(with event: NSEvent) { if !disabled { applyBg(hovered: true) } }
    override func mouseExited(with event: NSEvent) { applyBg(hovered: false) }
    override func mouseUp(with event: NSEvent) { if bounds.contains(convert(event.locationInWindow, from: nil)) { onTap() } }
}

private final class SearchResultRowView: NSView, PanelListRow {
    private let onTap: () -> Void
    private let dark: Bool
    var focused: Bool {
        didSet { applyFocus() }
    }
    private var tracking: NSTrackingArea?

    init(icon: NSImage, title: String, disabledReason: String?, shortcut: String, focused: Bool, dark: Bool, onTap: @escaping () -> Void) {
        self.onTap = onTap
        self.dark = dark
        self.focused = focused
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10
        applyFocus()

        let iv = NSImageView(image: icon)
        iv.translatesAutoresizingMaskIntoConstraints = false
        iv.widthAnchor.constraint(equalToConstant: 18).isActive = true
        iv.heightAnchor.constraint(equalToConstant: 18).isActive = true

        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 13)
        label.textColor = disabledReason == nil ? PrismStyle.ink(dark: dark) : PrismStyle.off(dark: dark)
        label.lineBreakMode = .byTruncatingTail

        var views: [NSView] = [iv, label]
        if let disabledReason {
            let reason = NSTextField(labelWithString: disabledReason)
            reason.font = .systemFont(ofSize: 11)
            reason.textColor = PrismStyle.dim(dark: dark)
            reason.setContentHuggingPriority(.required, for: .horizontal)
            views.append(reason)
        }
        views.append(makeKeycapView(shortcut, dark: dark))

        let row = NSStackView(views: views)
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 35),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func applyFocus() {
        layer?.backgroundColor = focused ? PrismStyle.mark(dark: dark).cgColor : NSColor.clear.cgColor
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        tracking = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self)
        addTrackingArea(tracking!)
    }
    override func mouseEntered(with event: NSEvent) { layer?.backgroundColor = PrismStyle.mark(dark: dark).cgColor }
    override func mouseExited(with event: NSEvent) { applyFocus() }
    override func mouseUp(with event: NSEvent) { if bounds.contains(convert(event.locationInWindow, from: nil)) { onTap() } }
}

/// 待合并的 PDF 列表。行高固定，只为滚动到的位置建行，选中、换序和移出只改相关的行。
private final class PDFListView: NSView {
    static let rowHeight: CGFloat = 58
    private static let gap: CGFloat = 3
    private static let inset: CGFloat = 5
    private static let step = rowHeight + gap

    var onSelect: ((Int) -> Void)?
    var onMove: ((Int, Int) -> Void)?
    var onRemove: ((Int) -> Void)?
    private var items: [PDFItemInfo]
    private var rows: [Int: PDFOrderRowView] = [:]
    private var focused: Int
    private let dark: Bool
    private let icon = NSWorkspace.shared.icon(for: .pdf)
    private var scrollObserver: NSObjectProtocol?

    override var isFlipped: Bool { true }

    init(items: [PDFItemInfo], focused: Int, width: CGFloat, dark: Bool) {
        self.items = items
        self.focused = focused
        self.dark = dark
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 0))
        wantsLayer = true
        layer?.cornerRadius = 15
        layer?.cornerCurve = .continuous
        layer?.backgroundColor = PrismStyle.shade(dark: dark).cgColor
        layer?.borderColor = PrismStyle.line(dark: dark).cgColor
        layer?.borderWidth = 1
        fitHeight()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        if let scrollObserver { NotificationCenter.default.removeObserver(scrollObserver) }
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if let scrollObserver { NotificationCenter.default.removeObserver(scrollObserver) }
        scrollObserver = nil
        guard let clip = superview as? NSClipView else { return }
        clip.postsBoundsChangedNotifications = true
        scrollObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: clip, queue: nil
        ) { [weak self] _ in self?.buildVisibleRows() }
    }

    func refresh(_ items: [PDFItemInfo]) {
        self.items = items
        for (index, row) in rows { row.refresh(items[index]) }
    }

    func focus(_ index: Int) {
        rows[focused]?.setFocused(false)
        focused = index
        rows[index]?.setFocused(true)
        showFocused()
    }

    func move(from: Int, to: Int) {
        items.insert(items.remove(at: from), at: to)
        focused = to
        remapRows { index in
            if index == from { return to }
            if (min(from, to)...max(from, to)).contains(index) { return index + (from < to ? -1 : 1) }
            return index
        }
        showFocused()
    }

    func remove(at index: Int, focus: Int) {
        items.remove(at: index)
        rows.removeValue(forKey: index)?.removeFromSuperview()
        focused = focus
        remapRows { $0 > index ? $0 - 1 : $0 }
        fitHeight()
        showFocused()
    }

    /// 滚到选中的行，并补齐可见处的行
    func showFocused() {
        if items.indices.contains(focused) {
            scrollToVisible(rowFrame(focused).insetBy(dx: 0, dy: -Self.inset))
        }
        buildVisibleRows()
    }

    private func rowFrame(_ index: Int) -> NSRect {
        NSRect(x: Self.inset, y: Self.inset + CGFloat(index) * Self.step,
               width: frame.width - Self.inset * 2, height: Self.rowHeight)
    }

    private func fitHeight() {
        setFrameSize(NSSize(width: frame.width, height: CGFloat(items.count) * Self.step - Self.gap + Self.inset * 2))
    }

    private func place(_ row: PDFOrderRowView, at index: Int) {
        rows[index] = row
        row.frame = rowFrame(index)
        row.place(at: index, of: items.count, focused: index == focused)
    }

    // 只移动已建的行，保留原来的控件和拖动对象。
    private func remapRows(_ newIndex: (Int) -> Int) {
        let previous = rows
        rows = [:]
        for (index, row) in previous {
            place(row, at: newIndex(index))
        }
    }

    private func buildVisibleRows() {
        let visible = visibleRect
        guard !visible.isEmpty else { return }
        // 上下各多备两行，慢速滚动时不会露出空白
        let first = max(0, Int(visible.minY / Self.step) - 2)
        let last = min(items.count - 1, Int(visible.maxY / Self.step) + 2)
        guard first <= last else { return }
        let range = first...last
        // 滚出缓冲区的控件直接交给新行，避免长清单越滚占用越多。
        var spare = rows.compactMap { index, row in
            !range.contains(index) && row.canReuse ? index : nil
        }
        for index in range where rows[index] == nil {
            let row: PDFOrderRowView
            if let old = spare.popLast(), let reused = rows.removeValue(forKey: old) {
                row = reused
            } else {
                row = PDFOrderRowView(icon: icon, dark: dark)
                row.onSelect = { [weak self] in self?.onSelect?($0) }
                row.onMove = { [weak self] in self?.onMove?($0, $1) }
                row.onRemove = { [weak self] in self?.onRemove?($0) }
                addSubview(row)
            }
            row.show(items[index])
            place(row, at: index)
        }
        for index in spare {
            rows.removeValue(forKey: index)?.removeFromSuperview()
        }
    }
}

private final class PDFOrderRowView: NSView {
    var onSelect: ((Int) -> Void)?
    var onMove: ((Int, Int) -> Void)?
    var onRemove: ((Int) -> Void)?
    private let dark: Bool
    private let title = NSTextField(labelWithString: "")
    private let sizeFormatter = ByteCountFormatter()
    private var index = 0
    private var total = 0
    private var dragStartY: CGFloat?
    private var trackingButton = false
    var canReuse: Bool {
        dragStartY == nil && !trackingButton && (window?.firstResponder as? NSView)?.isDescendant(of: self) != true
    }

    // 按住按钮时即使滚动清单，也不能把松开时的动作转给另一份文件。
    private final class RowButton: NSButton {
        override func mouseDown(with event: NSEvent) {
            let row = target as? PDFOrderRowView
            row?.trackingButton = true
            defer { row?.trackingButton = false }
            super.mouseDown(with: event)
        }
    }

    private let number = NSTextField(labelWithString: "")
    private let meta = NSTextField(labelWithString: "")
    private let upButton: NSButton
    private let downButton: NSButton

    init(icon: NSImage, dark: Bool) {
        self.dark = dark
        func button(_ symbol: String, _ label: String) -> NSButton {
            let button = RowButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: label) ?? NSImage(),
                                   target: nil, action: nil)
            button.isBordered = false
            button.contentTintColor = PrismStyle.ink(dark: dark)
            return button
        }
        upButton = button("chevron.up", L10n.text("上移"))
        downButton = button("chevron.down", L10n.text("下移"))
        let removeButton = button("xmark", L10n.text("移出列表"))
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 11
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.borderColor = PrismStyle.glassLine(dark: dark).cgColor

        for (button, action) in [(upButton, #selector(movePDFUp)), (downButton, #selector(movePDFDown)),
                                 (removeButton, #selector(removePDF))] {
            button.target = self
            button.action = action
        }
        removeButton.contentTintColor = PrismStyle.muted(dark: dark)
        removeButton.toolTip = L10n.text("移出列表")

        let grip = NSImageView(image: NSImage(systemSymbolName: "line.3.horizontal", accessibilityDescription: L10n.text("拖动排序")) ?? NSImage())
        grip.contentTintColor = PrismStyle.dim(dark: dark)
        let kbd = makeKeycapView(number, dark: dark)
        let iconView = NSImageView(image: icon)
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.widthAnchor.constraint(equalToConstant: 26).isActive = true
        iconView.heightAnchor.constraint(equalToConstant: 32).isActive = true

        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.textColor = PrismStyle.ink(dark: dark)
        title.lineBreakMode = .byTruncatingMiddle
        meta.font = .systemFont(ofSize: 11.5)
        meta.lineBreakMode = .byTruncatingTail

        let textCol = NSStackView(views: [title, meta])
        textCol.orientation = .vertical
        textCol.alignment = .leading
        textCol.spacing = 2
        textCol.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        textCol.setHuggingPriority(.init(1), for: .horizontal)

        let row = NSStackView(views: [grip, kbd, iconView, textCol, upButton, downButton, removeButton])
        row.distribution = .fill
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)

        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        setAccessibilityElement(true)
        setAccessibilityRole(.row)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func refresh(_ info: PDFItemInfo) {
        show(info)
        updateAccessibility()
    }

    func show(_ info: PDFItemInfo) {
        title.stringValue = info.url.lastPathComponent
        let size = info.isChecking ? "" : sizeFormatter.string(fromByteCount: info.fileSize)
        if info.isChecking {
            meta.stringValue = L10n.text("正在检查…")
        } else if info.isLocked {
            meta.stringValue = L10n.text("有密码保护 · %@", size)
        } else if info.pageCount > 0 {
            meta.stringValue = L10n.text("%@ 页 · %@", info.pageCount, size)
        } else {
            meta.stringValue = L10n.text("打不开或没有页面 · %@", size)
        }
        let isUsable = info.isChecking || (!info.isLocked && info.pageCount > 0)
        meta.textColor = isUsable ? PrismStyle.muted(dark: dark) : PrismStyle.warn(dark: dark)
    }

    func place(at index: Int, of total: Int, focused: Bool) {
        self.index = index
        self.total = total
        number.stringValue = "\(index + 1)"
        setEnabled(upButton, index > 0)
        setEnabled(downButton, index < total - 1)
        setFocused(focused)
        updateAccessibility()
    }

    func setFocused(_ focused: Bool) {
        layer?.backgroundColor = focused ? PrismStyle.mark(dark: dark).cgColor : NSColor.clear.cgColor
        layer?.borderWidth = focused ? 1 : 0
        setAccessibilitySelected(focused)
    }

    private func setEnabled(_ button: NSButton, _ enabled: Bool) {
        guard button.isEnabled != enabled else { return }
        button.isEnabled = enabled
        button.contentTintColor = enabled ? PrismStyle.ink(dark: dark) : PrismStyle.off(dark: dark).withAlphaComponent(0.35)
    }

    private func updateAccessibility() {
        setAccessibilityLabel(L10n.text("第 %@ 份，%@，%@", index + 1, title.stringValue, meta.stringValue))
    }

    @objc private func movePDFUp() { onMove?(index, index - 1) }
    @objc private func movePDFDown() { onMove?(index, index + 1) }
    @objc private func removePDF() { onRemove?(index) }

    override func mouseDown(with event: NSEvent) {
        dragStartY = event.locationInWindow.y
    }

    override func mouseUp(with event: NSEvent) {
        guard let startY = dragStartY else { return }
        dragStartY = nil
        let dy = startY - event.locationInWindow.y // 向下拖为正
        let steps = Int((dy / (bounds.height + 3)).rounded())
        let target = min(max(index + steps, 0), total - 1)
        if steps == 0 { onSelect?(index) } else if target != index { onMove?(index, target) }
    }
}

/// 专用于 W 原位新建的输入框：尊重中文输入法候选窗口（hasMarkedText 时回车交给输入法）
private final class IMEAwareTextField: NSTextField, NSTextFieldDelegate {
    var onTextChange: ((String) -> Void)?
    var onReturn: (() -> Void)?
    var onEscape: (() -> Void)?
    var onTab: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        delegate = self
    }

    convenience init(string: String) {
        self.init(frame: .zero)
        stringValue = string
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func selectStemOnly() {
        guard let editor = currentEditor() as? NSTextView else {
            selectText(nil)
            return
        }
        let ext = (stringValue as NSString).pathExtension
        let len = ext.isEmpty ? stringValue.utf16.count : max(0, stringValue.utf16.count - ext.utf16.count - 1)
        editor.selectedRange = NSRange(location: 0, length: len)
    }

    func shake() {
        guard let layer else { return }
        let anim = CAKeyframeAnimation(keyPath: "transform.translation.x")
        anim.values = [0, -3, 2, -2, 1, 0]
        anim.duration = 0.18
        layer.add(anim, forKey: "shake")
    }

    func controlTextDidChange(_ obj: Notification) {
        onTextChange?(stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        // 输入法正在组合候选字时，回车与 Esc 交给输入法处理
        if textView.hasMarkedText() { return false }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            onReturn?()
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            onEscape?()
            return true
        }
        if commandSelector == #selector(NSResponder.insertTab(_:)) {
            onTab?()
            return true
        }
        return false
    }
}
