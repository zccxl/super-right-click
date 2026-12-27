import AppKit
import QuartzCore

/// 菜单栏 18pt 单色模板图标 + 298pt 棱光弹层控制器（纯 AppKit + QuartzCore）。
/// 零轮询：仅在 ActionServer.shared.onStateChanged 事件到来或用户点击时刷新图标与弹层；
/// 弹层关闭时立即释放面板与全局鼠标监听器。
final class StatusBarController: NSObject {
    static let shared = StatusBarController()

    private var statusItem: NSStatusItem?
    private var onOpenQuickPanel: (() -> Void)?
    private var onOpenSettings: ((String?) -> Void)?
    private var onQuit: (() -> Void)?

    private var popoverPanel: StatusPopoverPanel?
    private var globalClickMonitor: Any?
    private var localKeyMonitor: Any?
    private let updateDot = StatusUpdateDot()
    private var updateVersion: String?
    private var checking = false

    private lazy var idleIcon: NSImage = Self.makeTemplateIcon(busy: false)
    private lazy var busyIcon: NSImage = Self.makeTemplateIcon(busy: true)

    func install(onOpenQuickPanel: @escaping () -> Void,
                 onOpenSettings: @escaping (String?) -> Void,
                 onQuit: @escaping () -> Void) {
        self.onOpenQuickPanel = onOpenQuickPanel
        self.onOpenSettings = onOpenSettings
        self.onQuit = onQuit

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = idleIcon
        item.button?.imagePosition = .imageOnly
        item.button?.toolTip = L10n.text("超右 · 棱光")
        item.button?.setAccessibilityLabel(L10n.text("超右"))
        item.button?.target = self
        item.button?.action = #selector(togglePopover)
        statusItem = item
        if let button = item.button {
            updateDot.wantsLayer = true
            updateDot.layer?.backgroundColor = NSColor.systemOrange.cgColor
            updateDot.layer?.cornerRadius = 3
            updateDot.isHidden = true
            updateDot.translatesAutoresizingMaskIntoConstraints = false
            button.addSubview(updateDot)
            NSLayoutConstraint.activate([
                updateDot.widthAnchor.constraint(equalToConstant: 6),
                updateDot.heightAnchor.constraint(equalToConstant: 6),
                updateDot.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -1),
                updateDot.topAnchor.constraint(equalTo: button.topAnchor, constant: 2)
            ])
        }

        ActionServer.shared.onStateChanged = { [weak self] in
            DispatchQueue.main.async {
                DeliveryController.shared.refreshUndo()
                SplitDeliveryController.shared.refreshUndo()
                self?.refreshIcon()
                self?.popoverPanel?.reloadState()
            }
        }
        refreshIcon()
    }

    func updateStatus(version: String?, checking: Bool) {
        guard updateVersion != version || self.checking != checking else { return }
        updateVersion = version
        self.checking = checking
        refreshIcon()
        popoverPanel?.reloadState()
    }

    func refreshIcon() {
        let isBusy = !ActionServer.shared.runningJobs.isEmpty
        let image = isBusy ? busyIcon : idleIcon
        if statusItem?.button?.image !== image { statusItem?.button?.image = image }
        updateDot.isHidden = updateVersion == nil
        let detail = updateVersion.map { L10n.text("发现新版本 %@", $0) }
        statusItem?.button?.toolTip = detail ?? (isBusy ? L10n.text("超右 · 正在处理任务") : L10n.text("超右 · 棱光"))
        statusItem?.button?.setAccessibilityHelp(detail)
    }

    fileprivate var updateTitle: String {
        if checking { return L10n.text("正在检查更新…") }
        return updateVersion.map { L10n.text("发现新版本 %@", $0) } ?? L10n.text("检查更新…")
    }

    private final class StatusUpdateDot: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func remove() {
        dismissPopover()
        if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
        statusItem = nil
    }

    @objc private func togglePopover() {
        if popoverPanel != nil {
            dismissPopover()
        } else {
            showPopover()
        }
    }

    private func showPopover() {
        guard let button = statusItem?.button, let btnWindow = button.window else { return }
        // 避免与快捷面板同时叠在一起
        QuickPanelController.shared.dismiss()

        let panel = StatusPopoverPanel(
            onUndo: { [weak self] id in
                self?.dismissPopover()
                ActionServer.shared.performUndo(expectedID: id) { result in
                    DispatchQueue.main.async {
                        switch result {
                        case .success(let msg):
                            HUD.shared.show(Notice(kind: .success, title: msg))
                        case .failure(let problem):
                            HUD.shared.show(Notice(kind: .failure, title: L10n.text("没能撤销"), detail: problem.reason))
                        }
                    }
                }
            },
            onCancelCut: { [weak self] id in
                ActionServer.shared.perform(ActionInfo(kind: .cancelCut, payload: id))
                self?.popoverPanel?.reloadState()
            },
            onOpenQuickPanel: { [weak self] in
                self?.dismissPopover()
                self?.onOpenQuickPanel?()
            },
            onOpenSettings: { [weak self] in
                self?.dismissPopover()
                self?.onOpenSettings?(nil)
            },
            onQuit: { [weak self] in
                self?.dismissPopover()
                self?.onQuit?()
            },
            onDismiss: { [weak self] in
                self?.dismissPopover()
            }
        )
        popoverPanel = panel
        panel.position(below: button, in: btnWindow)

        let targetFrame = panel.frame
        if !PrismStyle.reduceMotion {
            var startFrame = targetFrame
            startFrame.origin.y += 4
            panel.setFrame(startFrame, display: true)
            panel.alphaValue = 0
            panel.makeKeyAndOrderFront(nil)
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.155
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.82, 0.25, 1.0)
                panel.animator().setFrame(targetFrame, display: true)
                panel.animator().alphaValue = 1
            }
        } else {
            panel.alphaValue = 0
            panel.makeKeyAndOrderFront(nil)
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.10
                panel.animator().alphaValue = 1
            }
        }

        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.dismissPopover()
        }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, let panel = self.popoverPanel else { return event }
            if event.window !== panel && event.window !== self.statusItem?.button?.window {
                self.dismissPopover()
            }
            return event
        }
    }

    func dismissPopover() {
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
            self.globalClickMonitor = nil
        }
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
        guard let panel = popoverPanel else { return }
        popoverPanel = nil
        panel.orderOut(nil)
    }

    // MARK: - 18pt 模板图标（严格按 b/design.md 路径绘制）

    static func makeTemplateIcon(busy: Bool) -> NSImage {
        let size: CGFloat = 18
        let scale: CGFloat = 2
        let pixels = Int(size * scale)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixels, pixelsHigh: pixels,
            bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false,
            colorSpaceName: .calibratedRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ) else {
            return NSImage(size: NSSize(width: size, height: size))
        }
        rep.size = NSSize(width: size, height: size)

        NSGraphicsContext.saveGraphicsState()
        if let gc = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = gc
            gc.shouldAntialias = true
            let ctx = gc.cgContext
            // 18×18 SVG 上左原点转 AppKit 下左原点
            ctx.translateBy(x: 0, y: size)
            ctx.scaleBy(x: 1, y: -1)
            ctx.setStrokeColor(NSColor.black.cgColor)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)

            // 左下中空指针箭头
            ctx.addPath(SVGPathParser.parse("M2 2.3 14.8 10 9.8 11 7.5 16Z"))
            ctx.setLineWidth(1.45)
            ctx.strokePath()

            // 右上折角（空闲）或进度弧（任务中）
            let secondary = busy
                ? "M8 1.4a7.2 7.2 0 0 1 8 8"
                : "M8 1.4h3.7L16 5.6V8M13 14h2"
            ctx.addPath(SVGPathParser.parse(secondary))
            ctx.setLineWidth(1.8)
            ctx.strokePath()
        }
        NSGraphicsContext.restoreGraphicsState()

        let img = NSImage(size: NSSize(width: size, height: size))
        img.addRepresentation(rep)
        img.isTemplate = true
        return img
    }
}

// MARK: - 298pt 棱光菜单栏弹层

private final class StatusPopoverPanel: NSPanel {
    private let cardWidth: CGFloat = 298
    private let shadowHost = PrismShadowHost(margin: 24, cornerRadius: 18)
    private let glass = PrismGlassView(cornerRadius: 18)
    private let stack = NSStackView()

    private let onUndo: (String) -> Void
    private let onCancelCut: (String) -> Void
    private let onOpenQuickPanel: () -> Void
    private let onOpenSettings: () -> Void
    private let onQuit: () -> Void
    private let onDismiss: () -> Void

    private var actionRows: [StatusActionRow] = []
    private var focusedIndex: Int = -1
    private var anchorButton: NSStatusBarButton?
    private weak var anchorWindow: NSWindow?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(onUndo: @escaping (String) -> Void,
         onCancelCut: @escaping (String) -> Void,
         onOpenQuickPanel: @escaping () -> Void,
         onOpenSettings: @escaping () -> Void,
         onQuit: @escaping () -> Void,
         onDismiss: @escaping () -> Void) {
        self.onUndo = onUndo
        self.onCancelCut = onCancelCut
        self.onOpenQuickPanel = onOpenQuickPanel
        self.onOpenSettings = onOpenSettings
        self.onQuit = onQuit
        self.onDismiss = onDismiss

        super.init(contentRect: NSRect(x: 0, y: 0, width: cardWidth + 48, height: 240),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)

        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false

        glass.accentHue = NSColor(srgbRed: 76 / 255, green: 216 / 255, blue: 255 / 255, alpha: 1)
        glass.translatesAutoresizingMaskIntoConstraints = false
        shadowHost.addSubview(glass)
        contentView = shadowHost

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        glass.contentContainer.addSubview(stack)

        let m = shadowHost.shadowMargin
        NSLayoutConstraint.activate([
            glass.widthAnchor.constraint(equalToConstant: cardWidth),
            glass.topAnchor.constraint(equalTo: shadowHost.topAnchor, constant: m),
            glass.bottomAnchor.constraint(equalTo: shadowHost.bottomAnchor, constant: -m),
            glass.leadingAnchor.constraint(equalTo: shadowHost.leadingAnchor, constant: m),
            glass.trailingAnchor.constraint(equalTo: shadowHost.trailingAnchor, constant: -m),

            stack.topAnchor.constraint(equalTo: glass.contentContainer.topAnchor, constant: 11),
            stack.bottomAnchor.constraint(equalTo: glass.contentContainer.bottomAnchor, constant: -11),
            stack.leadingAnchor.constraint(equalTo: glass.contentContainer.leadingAnchor, constant: 11),
            stack.trailingAnchor.constraint(equalTo: glass.contentContainer.trailingAnchor, constant: -11),
        ])

        setAccessibilityRole(.popover)
        setAccessibilityLabel(L10n.text("超右菜单栏弹层"))
        reloadState()
    }

    func position(below button: NSStatusBarButton, in btnWindow: NSWindow) {
        anchorButton = button
        anchorWindow = btnWindow
        reposition()
    }

    private func reposition() {
        shadowHost.layoutSubtreeIfNeeded()
        let size = shadowHost.fittingSize
        guard let btnWindow = anchorWindow else {
            setContentSize(size)
            return
        }
        let btnRect = btnWindow.frame
        let screen = btnWindow.screen ?? NSScreen.main
        let visible = (screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)).insetBy(dx: 12, dy: 8)

        let m = shadowHost.shadowMargin
        let cardHeight = size.height - m * 2
        let desiredCardX = btnRect.midX - cardWidth / 2
        let clampedCardX = max(visible.minX, min(desiredCardX, visible.maxX - cardWidth))
        let desiredCardY = btnRect.minY - 6 - cardHeight
        let clampedCardY = max(visible.minY, desiredCardY)

        setFrame(NSRect(x: clampedCardX - m, y: clampedCardY - m, width: size.width, height: size.height), display: true)
    }

    func reloadState() {
        for sub in stack.arrangedSubviews {
            stack.removeArrangedSubview(sub)
            sub.removeFromSuperview()
        }
        actionRows.removeAll()

        let dark = PrismStyle.isDark(glass.effectiveAppearance)
        let jobs = ActionServer.shared.runningJobs
        let isBusy = !jobs.isEmpty
        let undo = UndoCenter.shared.current
        let undoTitle = undo?.title
        let cut = ActionServer.shared.cutSummary
        let config = ConfigStore.load()
        let contentW = cardWidth - 22

        // 1. 运行中任务卡片
        for job in jobs {
            let card = RunningJobCard(job: job, dark: dark)
            card.translatesAutoresizingMaskIntoConstraints = false
            card.widthAnchor.constraint(equalToConstant: contentW).isActive = true
            stack.addArrangedSubview(card)
        }

        // 2. 撤销上一步
        let canUndo = (undoTitle?.isEmpty == false) && !isBusy
        let undoRow = StatusActionRow(
            icon: MenuIconFactory.prismIcon("undo", size: 16, dimmed: !canUndo, isDark: dark),
            title: undoTitle.map { L10n.text("撤销：%@", $0) } ?? L10n.text("没有可撤销的操作"),
            trailing: nil,
            enabled: canUndo,
            onActivate: { [onUndo] in if let undo { onUndo(undo.id) } }
        )
        addRow(undoRow, width: contentW)

        // 3. 已剪切项 + 取消剪切
        let cutRow = StatusCutRow(count: cut?.count ?? 0, dark: dark) { [onCancelCut] in
            if let id = cut?.id { onCancelCut(id) }
        }
        cutRow.translatesAutoresizingMaskIntoConstraints = false
        cutRow.widthAnchor.constraint(equalToConstant: contentW).isActive = true
        stack.addArrangedSubview(cutRow)

        addDivider(width: contentW, dark: dark)

        // 4. 打开快捷面板
        let summonRow = StatusActionRow(
            icon: nil,
            title: L10n.text("打开快捷面板"),
            trailing: config.quickPanelEnabled ? config.quickPanelHotKey.displayString : nil,
            enabled: !isBusy,
            onActivate: onOpenQuickPanel
        )
        addRow(summonRow, width: contentW)

        let delivery = StatusActionRow(
            icon: MenuIconFactory.functionIcon("delivery"),
            title: L10n.text("交付清单"),
            trailing: DeliveryController.shared.summary,
            enabled: true,
            onActivate: { [onDismiss] in
                onDismiss()
                ActionServer.shared.perform(ActionInfo(kind: .delivery))
            }
        )
        addRow(delivery, width: contentW)

        // 5. 设置…
        let settingsRow = StatusActionRow(
            icon: nil,
            title: L10n.text("设置…"),
            trailing: "⌘,",
            enabled: !isBusy,
            onActivate: onOpenSettings
        )
        addRow(settingsRow, width: contentW)

        let updates = StatusActionRow(
            icon: nil, title: StatusBarController.shared.updateTitle, trailing: nil, enabled: true,
            onActivate: { [onDismiss] in
                onDismiss()
                NotificationCenter.default.post(name: .srcCheckForUpdates, object: nil)
            }
        )
        addRow(updates, width: contentW)
        addDivider(width: contentW, dark: dark)

        // 6. 退出超右
        let quitRow = StatusActionRow(
            icon: nil,
            title: L10n.text("退出超右"),
            trailing: "⌘Q",
            enabled: true,
            onActivate: onQuit
        )
        addRow(quitRow, width: contentW)

        // 重设焦点到有效项
        if focusedIndex >= 0 {
            let enabled = enabledIndices()
            if !enabled.contains(focusedIndex) {
                focusedIndex = enabled.first ?? -1
            }
            updateFocusHighlights()
        }
        reposition()
    }

    private func addRow(_ row: StatusActionRow, width: CGFloat) {
        row.translatesAutoresizingMaskIntoConstraints = false
        row.widthAnchor.constraint(equalToConstant: width).isActive = true
        let idx = actionRows.count
        row.onHover = { [weak self] inside in
            guard let self else { return }
            if inside && row.isEnabled {
                self.focusedIndex = idx
                self.updateFocusHighlights()
            } else if !inside && self.focusedIndex == idx {
                self.focusedIndex = -1
                self.updateFocusHighlights()
            }
        }
        actionRows.append(row)
        stack.addArrangedSubview(row)
    }

    private func addDivider(width: CGFloat, dark: Bool) {
        let wrap = NSView()
        wrap.translatesAutoresizingMaskIntoConstraints = false
        let line = NSView()
        line.wantsLayer = true
        line.layer?.backgroundColor = PrismStyle.line(dark: dark).cgColor
        line.translatesAutoresizingMaskIntoConstraints = false
        wrap.addSubview(line)
        NSLayoutConstraint.activate([
            wrap.widthAnchor.constraint(equalToConstant: width),
            wrap.heightAnchor.constraint(equalToConstant: 9),
            line.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: 4),
            line.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -4),
            line.centerYAnchor.constraint(equalTo: wrap.centerYAnchor),
            line.heightAnchor.constraint(equalToConstant: 1),
        ])
        stack.addArrangedSubview(wrap)
    }

    private func enabledIndices() -> [Int] {
        actionRows.indices.filter { actionRows[$0].isEnabled }
    }

    private func updateFocusHighlights() {
        for (i, row) in actionRows.enumerated() {
            row.setHighlighted(i == focusedIndex)
        }
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        // ⌘, 打开设置
        if flags.contains(.command) && event.keyCode == 43 {
            if ActionServer.shared.runningJobs.isEmpty { onOpenSettings() }
            return
        }
        // ⌘Q 退出
        if flags.contains(.command) && event.keyCode == 12 {
            onQuit()
            return
        }
        switch event.keyCode {
        case 53: // Esc
            onDismiss()
        case 126: // ArrowUp
            moveFocus(delta: -1)
        case 125: // ArrowDown
            moveFocus(delta: 1)
        case 48: // Tab / Shift-Tab
            moveFocus(delta: flags.contains(.shift) ? -1 : 1)
        case 36, 76, 49: // Return / Space
            if focusedIndex >= 0 && focusedIndex < actionRows.count && actionRows[focusedIndex].isEnabled {
                actionRows[focusedIndex].trigger()
            }
        default:
            super.keyDown(with: event)
        }
    }

    private func moveFocus(delta: Int) {
        let enabled = enabledIndices()
        guard !enabled.isEmpty else { return }
        if let pos = enabled.firstIndex(of: focusedIndex) {
            focusedIndex = enabled[(pos + delta + enabled.count) % enabled.count]
        } else {
            focusedIndex = delta > 0 ? enabled[0] : enabled[enabled.count - 1]
        }
        updateFocusHighlights()
    }
}

private final class RunningJobCard: NSView {
    init(job: RunningJobSnapshot, dark: Bool) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.cornerCurve = .continuous
        layer?.backgroundColor = PrismStyle.wash(dark: dark).cgColor
        layer?.borderColor = PrismStyle.line(dark: dark).cgColor
        layer?.borderWidth = 1

        let title = NSTextField(labelWithString: job.title)
        title.font = .systemFont(ofSize: 12.5, weight: .semibold)
        title.textColor = PrismStyle.ink(dark: dark)
        title.lineBreakMode = .byTruncatingMiddle

        let pctText = job.progress.map { "\(Int(($0 * 100).rounded()))%" } ?? L10n.text("处理中")
        let pct = NSTextField(labelWithString: pctText)
        pct.font = PrismStyle.roundedFont(size: 11.5, weight: .medium)
        pct.textColor = PrismStyle.muted(dark: dark)
        pct.setContentHuggingPriority(.required, for: .horizontal)

        let top = NSStackView(views: [title, pct])
        top.orientation = .horizontal
        top.spacing = 8

        let bar = NSView()
        bar.wantsLayer = true
        bar.layer?.cornerRadius = 2.5
        bar.layer?.backgroundColor = PrismStyle.line(dark: dark).cgColor
        bar.translatesAutoresizingMaskIntoConstraints = false

        let fill = CAGradientLayer()
        fill.cornerRadius = 2.5
        fill.startPoint = CGPoint(x: 0, y: 0.5)
        fill.endPoint = CGPoint(x: 1, y: 0.5)
        fill.colors = [PrismStyle.hex(0x15BAD1).cgColor, PrismStyle.hex(0x5C94FF).cgColor, PrismStyle.hex(0xAE7DF7).cgColor]
        let fraction = CGFloat(min(max(job.progress ?? 0.58, 0.08), 1.0))
        fill.frame = CGRect(x: 0, y: 0, width: 254 * fraction, height: 5)
        bar.layer?.addSublayer(fill)

        let col = NSStackView(views: [top, bar])
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = 8
        col.translatesAutoresizingMaskIntoConstraints = false
        addSubview(col)

        NSLayoutConstraint.activate([
            bar.heightAnchor.constraint(equalToConstant: 5),
            bar.widthAnchor.constraint(equalTo: col.widthAnchor),
            top.widthAnchor.constraint(equalTo: col.widthAnchor),
            col.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            col.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
            col.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            col.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

private final class StatusCutRow: NSView {
    private let onCancel: () -> Void

    init(count: Int, dark: Bool, onCancel: @escaping () -> Void) {
        self.onCancel = onCancel
        super.init(frame: .zero)
        let iconView = NSImageView(image: MenuIconFactory.prismIcon("cut", size: 16, dimmed: count == 0, isDark: dark))
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.widthAnchor.constraint(equalToConstant: 16).isActive = true
        iconView.heightAnchor.constraint(equalToConstant: 16).isActive = true

        let label = NSTextField(labelWithString: count > 0 ? L10n.text("已剪切 %@ 项", count) : L10n.text("没有剪切项"))
        label.font = .systemFont(ofSize: 13)
        label.textColor = count > 0 ? PrismStyle.ink(dark: dark) : PrismStyle.muted(dark: dark)
        label.lineBreakMode = .byTruncatingTail

        var views: [NSView] = [iconView, label]
        if count > 0 {
            let cancelBtn = NSButton(title: L10n.text("取消剪切"), target: self, action: #selector(tapped))
            cancelBtn.isBordered = false
            cancelBtn.font = .systemFont(ofSize: 12.5, weight: .medium)
            cancelBtn.attributedTitle = NSAttributedString(string: L10n.text("取消剪切"), attributes: [
                .foregroundColor: PrismStyle.blue(dark: dark),
                .font: NSFont.systemFont(ofSize: 12.5, weight: .medium),
            ])
            cancelBtn.setContentHuggingPriority(.required, for: .horizontal)
            views.append(cancelBtn)
        }

        let row = NSStackView(views: views)
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 30),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc private func tapped() { onCancel() }
}

private final class StatusActionRow: NSView {
    let isEnabled: Bool
    var onHover: ((Bool) -> Void)?
    private let onActivate: () -> Void
    private var tracking: NSTrackingArea?
    private var highlighted = false

    init(icon: NSImage?, title: String, trailing: String?, enabled: Bool, onActivate: @escaping () -> Void) {
        self.isEnabled = enabled
        self.onActivate = onActivate
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous

        let dark = PrismStyle.isDark(effectiveAppearance)
        var views: [NSView] = []
        if let icon {
            let iv = NSImageView(image: icon)
            iv.translatesAutoresizingMaskIntoConstraints = false
            iv.widthAnchor.constraint(equalToConstant: 16).isActive = true
            iv.heightAnchor.constraint(equalToConstant: 16).isActive = true
            views.append(iv)
        }
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 13)
        label.textColor = enabled ? PrismStyle.ink(dark: dark) : PrismStyle.off(dark: dark).withAlphaComponent(0.7)
        label.lineBreakMode = .byTruncatingMiddle
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        views.append(label)

        if let trailing {
            let right = NSTextField(labelWithString: trailing)
            right.font = PrismStyle.roundedFont(size: 11.5, weight: .medium)
            right.textColor = PrismStyle.muted(dark: dark)
            right.setContentHuggingPriority(.required, for: .horizontal)
            views.append(right)
        }

        let row = NSStackView(views: views)
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 30),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
        setAccessibilityEnabled(enabled)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        trigger()
        return true
    }

    func setHighlighted(_ flag: Bool) {
        highlighted = flag && isEnabled
        let dark = PrismStyle.isDark(effectiveAppearance)
        layer?.backgroundColor = highlighted ? PrismStyle.mark(dark: dark).cgColor : NSColor.clear.cgColor
    }

    func trigger() {
        guard isEnabled else { return }
        onActivate()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }
    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if bounds.contains(pt) && isEnabled { trigger() }
    }
}
