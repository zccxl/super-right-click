import AppKit
import QuartzCore

// MARK: - 棱光共用色板与玻璃容器（纯 AppKit + QuartzCore，供主程序各浮层/面板共用）

enum PrismStyle {
    static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    static var reduceTransparency: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency }
    static var increaseContrast: Bool { NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast }

    static func isDark(_ appearance: NSAppearance? = nil) -> Bool {
        let eff = appearance ?? NSAppearance.currentDrawing()
        if let match = eff.bestMatch(from: [.darkAqua, .aqua]) {
            return match == .darkAqua
        }
        return (NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
    }

    static func hex(_ value: UInt32, alpha: CGFloat = 1) -> NSColor {
        NSColor(
            srgbRed: CGFloat((value >> 16) & 0xFF) / 255.0,
            green: CGFloat((value >> 8) & 0xFF) / 255.0,
            blue: CGFloat(value & 0xFF) / 255.0,
            alpha: alpha
        )
    }

    static func ink(dark: Bool) -> NSColor { dark ? hex(0xF6FAFF) : hex(0x142640) }
    static func muted(dark: Bool) -> NSColor {
        if increaseContrast { return ink(dark: dark) }
        return dark ? hex(0xC1D0E4) : hex(0x435570)
    }
    static func dim(dark: Bool) -> NSColor {
        if increaseContrast { return ink(dark: dark) }
        return dark ? hex(0xABBAD1) : hex(0x4B6078)
    }
    static func off(dark: Bool) -> NSColor { dark ? hex(0xB4C1D5) : hex(0x465972) }
    static func paper(dark: Bool) -> NSColor { dark ? hex(0x27344D) : hex(0xF8FBFF) }
    static func field(dark: Bool) -> NSColor { dark ? hex(0x122139) : hex(0xFFFFFF, alpha: 0.78) }
    static func wash(dark: Bool) -> NSColor { dark ? hex(0xC5D9FF, alpha: 0.08) : hex(0x22609D, alpha: 0.055) }
    static func shade(dark: Bool) -> NSColor { dark ? hex(0x010923, alpha: 0.18) : hex(0x263E68, alpha: 0.075) }
    static func mark(dark: Bool) -> NSColor { dark ? hex(0x69DAFF, alpha: 0.16) : hex(0x308CFF, alpha: 0.13) }

    static func line(dark: Bool) -> NSColor {
        if increaseContrast { return off(dark: dark) }
        return dark ? hex(0xD4EDFF, alpha: 0.19) : hex(0x40638C, alpha: 0.15)
    }

    static func glassLine(dark: Bool) -> NSColor {
        if increaseContrast { return off(dark: dark) }
        return dark ? hex(0xD6EAFF, alpha: 0.24) : hex(0x637FA9, alpha: 0.22)
    }

    static func focus(dark: Bool) -> NSColor { dark ? hex(0x91E6FF) : hex(0x0077BD) }
    static func warn(dark: Bool) -> NSColor { dark ? hex(0xFF9B83) : hex(0xA72E11) }
    static func green(dark: Bool) -> NSColor { dark ? hex(0x70E9C8) : hex(0x076B56) }
    static func blue(dark: Bool) -> NSColor { dark ? hex(0x84DCFF) : hex(0x005BB4) }
    static func amber(dark: Bool) -> NSColor { dark ? hex(0xFFBE73) : hex(0x984A00) }
    static func cyan(dark: Bool) -> NSColor { dark ? hex(0x68F1EC) : hex(0x006D78) }

    static func roundedFont(size: CGFloat, weight: NSFont.Weight) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        if let desc = base.fontDescriptor.withDesign(.rounded),
           let font = NSFont(descriptor: desc, size: size) {
            return font
        }
        return base
    }
}

/// 棱光单层毛玻璃容器（支持降低透明度实底、增强对比度、顶部内反光与语义柔光）
final class PrismGlassView: NSView {
    let cornerRadius: CGFloat
    var accentHue: NSColor = NSColor(srgbRed: 48 / 255, green: 222 / 255, blue: 220 / 255, alpha: 1) {
        didSet { updateColors() }
    }

    private let visualEffect = NSVisualEffectView()
    private let panelGradient = CAGradientLayer()
    private let accentGlow = CAGradientLayer()
    private let borderLayer = CAShapeLayer()
    private let topHighlight = CAGradientLayer()
    let contentContainer = NSView()

    init(cornerRadius: CGFloat) {
        self.cornerRadius = cornerRadius
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true

        visualEffect.material = .hudWindow
        visualEffect.blendingMode = .behindWindow
        visualEffect.state = .active
        visualEffect.autoresizingMask = [.width, .height]
        addSubview(visualEffect)

        // 118° 三段冷暖玻璃渐变
        panelGradient.startPoint = CGPoint(x: 0.0, y: 1.0)
        panelGradient.endPoint = CGPoint(x: 1.0, y: 0.15)
        panelGradient.locations = [0.0, 0.50, 1.0]

        // 局部语义微光
        accentGlow.type = .radial
        accentGlow.startPoint = CGPoint(x: 0.14, y: 0.85)
        accentGlow.endPoint = CGPoint(x: 0.72, y: 0.15)

        // 顶部 1.5pt 微白内反光
        topHighlight.startPoint = CGPoint(x: 0, y: 0.5)
        topHighlight.endPoint = CGPoint(x: 1, y: 0.5)
        topHighlight.locations = [0.0, 0.22, 0.50, 0.78, 1.0]

        borderLayer.fillColor = nil

        contentContainer.wantsLayer = true
        contentContainer.autoresizingMask = [.width, .height]
        addSubview(contentContainer)

        layer?.insertSublayer(panelGradient, above: visualEffect.layer)
        layer?.insertSublayer(accentGlow, above: panelGradient)
        layer?.addSublayer(topHighlight)
        layer?.addSublayer(borderLayer)

        updateColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        visualEffect.frame = bounds
        contentContainer.frame = bounds
        panelGradient.frame = bounds
        accentGlow.frame = bounds
        topHighlight.frame = CGRect(x: cornerRadius * 0.5, y: bounds.height - 1.5,
                                    width: max(0, bounds.width - cornerRadius), height: 1.5)
        let inset: CGFloat = PrismStyle.increaseContrast ? 0.75 : 0.5
        borderLayer.frame = bounds
        borderLayer.path = CGPath(roundedRect: bounds.insetBy(dx: inset, dy: inset),
                                  cornerWidth: cornerRadius - inset, cornerHeight: cornerRadius - inset,
                                  transform: nil)
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    func updateColors() {
        let dark = PrismStyle.isDark(effectiveAppearance)
        let solid = PrismStyle.reduceTransparency || PrismStyle.increaseContrast

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        visualEffect.isHidden = solid
        visualEffect.material = dark ? .hudWindow : .popover
        panelGradient.isHidden = solid
        accentGlow.isHidden = solid
        topHighlight.isHidden = solid

        if solid {
            layer?.backgroundColor = PrismStyle.paper(dark: dark).cgColor
        } else {
            layer?.backgroundColor = NSColor.clear.cgColor
            if dark {
                panelGradient.colors = [
                    PrismStyle.hex(0x112B4A, alpha: 0.88).cgColor,
                    PrismStyle.hex(0x0C172E, alpha: 0.86).cgColor,
                    PrismStyle.hex(0x1F1B3E, alpha: 0.82).cgColor,
                ]
            } else {
                panelGradient.colors = [
                    PrismStyle.hex(0xE7F8FF, alpha: 0.87).cgColor,
                    PrismStyle.hex(0xF0F6FF, alpha: 0.89).cgColor,
                    PrismStyle.hex(0xF7F2FF, alpha: 0.85).cgColor,
                ]
            }
            accentGlow.colors = [
                accentHue.withAlphaComponent(dark ? 0.24 : 0.16).cgColor,
                accentHue.withAlphaComponent(0.0).cgColor,
            ]
            topHighlight.colors = [
                NSColor.white.withAlphaComponent(0.0).cgColor,
                NSColor.white.withAlphaComponent(dark ? 0.55 : 0.95).cgColor,
                NSColor.white.withAlphaComponent(dark ? 0.78 : 1.0).cgColor,
                NSColor.white.withAlphaComponent(dark ? 0.45 : 0.90).cgColor,
                NSColor.white.withAlphaComponent(0.0).cgColor,
            ]
        }

        borderLayer.lineWidth = PrismStyle.increaseContrast ? 1.5 : 1.0
        borderLayer.strokeColor = (PrismStyle.increaseContrast
            ? PrismStyle.off(dark: dark)
            : (dark ? PrismStyle.hex(0xD6EAFF, alpha: 0.30) : NSColor.white.withAlphaComponent(0.88))).cgColor

        CATransaction.commit()
    }
}

/// 棱光容器外投影（绕开窗口系统阴影裁剪问题，仅画在圆角之外）
final class PrismShadowHost: NSView {
    let shadowMargin: CGFloat
    let cornerRadius: CGFloat

    init(margin: CGFloat = 28, cornerRadius: CGFloat = 19) {
        self.shadowMargin = margin
        self.cornerRadius = cornerRadius
        super.init(frame: .zero)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let cardRect = bounds.insetBy(dx: shadowMargin, dy: shadowMargin)
        let card = NSBezierPath(roundedRect: cardRect, xRadius: cornerRadius, yRadius: cornerRadius)
        let dark = PrismStyle.isDark(effectiveAppearance)

        let outside = NSBezierPath(rect: bounds)
        outside.append(card)
        outside.windingRule = .evenOdd
        outside.addClip()

        if !PrismStyle.reduceTransparency {
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowColor = dark
                ? PrismStyle.hex(0x04071D, alpha: 0.68)
                : PrismStyle.hex(0x133872, alpha: 0.36)
            shadow.shadowBlurRadius = 22
            shadow.shadowOffset = NSSize(width: 0, height: -8)
            shadow.set()
            NSColor.black.setFill()
            card.fill()
            NSGraphicsContext.restoreGraphicsState()
        }

        let rim = dark ? PrismStyle.hex(0x0A1128, alpha: 0.45) : PrismStyle.hex(0x526691, alpha: 0.28)
        rim.setStroke()
        card.lineWidth = 0.75
        card.stroke()
    }
}

/// 棱光操作按钮（支持中性 / 主色 / 危险色三态，纯 AppKit）
final class PrismButton: NSButton {
    enum Style { case neutral, primary, danger }

    var style: Style { didSet { updateAppearance() } }
    private var isHovered = false
    private var tracking: NSTrackingArea?
    private let bgGradient = CAGradientLayer()
    private let borderLayer = CAShapeLayer()
    private var focusRingLayer: CAShapeLayer?

    init(title: String, style: Style = .neutral, target: AnyObject? = nil, action: Selector? = nil) {
        self.style = style
        super.init(frame: .zero)
        self.title = title
        self.target = target
        self.action = action
        isBordered = false
        bezelStyle = .regularSquare
        font = .systemFont(ofSize: 13, weight: style == .neutral ? .medium : .semibold)
        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = false

        bgGradient.cornerRadius = 9
        bgGradient.cornerCurve = .continuous
        bgGradient.startPoint = CGPoint(x: 0.1, y: 1.0)
        bgGradient.endPoint = CGPoint(x: 0.9, y: 0.0)
        layer?.insertSublayer(bgGradient, at: 0)

        borderLayer.fillColor = nil
        layer?.addSublayer(borderLayer)
        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        let text = super.intrinsicContentSize
        return NSSize(width: max(62, text.width + 24), height: 30)
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bgGradient.frame = bounds
        borderLayer.frame = bounds
        borderLayer.path = CGPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
                                  cornerWidth: 8.5, cornerHeight: 8.5, transform: nil)
        focusRingLayer?.frame = bounds
        focusRingLayer?.path = CGPath(roundedRect: bounds.insetBy(dx: -2, dy: -2),
                                      cornerWidth: 10.5, cornerHeight: 10.5, transform: nil)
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
        isHovered = true
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateAppearance()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { setFocusRing(visible: true) }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { setFocusRing(visible: false) }
        return ok
    }

    func setFocusRing(visible: Bool) {
        if visible {
            if focusRingLayer == nil {
                let ring = CAShapeLayer()
                ring.fillColor = nil
                ring.lineWidth = 2
                layer?.addSublayer(ring)
                focusRingLayer = ring
            }
            let dark = PrismStyle.isDark(effectiveAppearance)
            focusRingLayer?.strokeColor = PrismStyle.focus(dark: dark).cgColor
            focusRingLayer?.isHidden = false
            needsLayout = true
        } else {
            focusRingLayer?.isHidden = true
        }
    }

    func updateAppearance() {
        let dark = PrismStyle.isDark(effectiveAppearance)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let titleColor: NSColor
        switch style {
        case .neutral:
            let base = isHovered ? PrismStyle.mark(dark: dark) : PrismStyle.wash(dark: dark)
            bgGradient.colors = [base.cgColor, base.cgColor]
            borderLayer.strokeColor = (isHovered ? PrismStyle.focus(dark: dark) : PrismStyle.line(dark: dark)).cgColor
            borderLayer.lineWidth = 1.0
            titleColor = PrismStyle.ink(dark: dark)
        case .primary:
            bgGradient.colors = [
                PrismStyle.hex(isHovered ? 0x1678EB : 0x0A6BDC).cgColor,
                PrismStyle.hex(isHovered ? 0x1A68DC : 0x125ED0).cgColor,
                PrismStyle.hex(0x3D52C7).cgColor,
            ]
            borderLayer.strokeColor = NSColor.white.withAlphaComponent(0.35).cgColor
            borderLayer.lineWidth = 1.0
            titleColor = .white
        case .danger:
            bgGradient.colors = [
                PrismStyle.hex(isHovered ? 0xD84436 : 0xCA382B).cgColor,
                PrismStyle.hex(isHovered ? 0xC12928 : 0xB42120).cgColor,
            ]
            borderLayer.strokeColor = NSColor.white.withAlphaComponent(0.32).cgColor
            borderLayer.lineWidth = 1.0
            titleColor = .white
        }
        CATransaction.commit()

        let para = NSMutableParagraphStyle()
        para.alignment = .center
        attributedTitle = NSAttributedString(string: title, attributes: [
            .foregroundColor: isEnabled ? titleColor : titleColor.withAlphaComponent(0.45),
            .font: font ?? NSFont.systemFont(ofSize: 13, weight: .medium),
            .paragraphStyle: para,
        ])
    }
}

// MARK: - 棱光提示浮层 HUD

/// 在鼠标旁展示操作进度、结果和需要处理的问题。
/// 绝不抢焦点；仅可撤销态开放鼠标交互并支持悬停停表与原地刷新。
final class HUD {
    static let shared = HUD()
    static var feedback: OperationFeedback = .all {
        didSet {
            if feedback != oldValue && feedback != .all { shared.filterNotices() }
        }
    }

    private let panel: NSPanel
    private let shadowHost = PrismShadowHost(margin: 26, cornerRadius: 19)
    private let glass = PrismGlassView(cornerRadius: 19)
    private let badgeView = HUDStatusBadge()
    private let titleLabel = HUD.makeLabel(size: 14, weight: .semibold, lines: 2)
    private let detailLabel = HUD.makeLabel(size: 12, weight: .regular, lines: 5)
    private let progressTrack = HUDProgressBar()
    private let undoButton = PrismButton(title: L10n.text("撤销"), style: .neutral)
    private let hoverView = HUDHoverOverlay()

    private var waiting: [Notice] = []
    private var currentNotice: Notice?
    private var timer: Timer?
    private var holdUntil = Date.distantPast
    private var remainingWhenHovered: TimeInterval?
    private var fireDate: Date?
    private var isHovered = false
    private var isUndoing = false
    private var isVisible = false
    private var presentationToken = 0

    private init() {
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: true)
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.animationBehavior = .none
        panel.alphaValue = 0

        panel.contentView = shadowHost
        shadowHost.addSubview(glass)
        glass.translatesAutoresizingMaskIntoConstraints = false

        let textStack = NSStackView(views: [titleLabel, detailLabel, progressTrack])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 4
        textStack.translatesAutoresizingMaskIntoConstraints = false

        badgeView.translatesAutoresizingMaskIntoConstraints = false
        undoButton.translatesAutoresizingMaskIntoConstraints = false
        undoButton.target = self
        undoButton.action = #selector(handleUndoClick)
        undoButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        undoButton.setContentHuggingPriority(.required, for: .horizontal)

        let row = NSStackView(views: [badgeView, textStack, undoButton])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 12
        row.translatesAutoresizingMaskIntoConstraints = false

        hoverView.translatesAutoresizingMaskIntoConstraints = false
        hoverView.onHoverChange = { [weak self] inside in
            self?.handleHoverChanged(inside)
        }

        glass.contentContainer.addSubview(hoverView)
        glass.contentContainer.addSubview(row)

        let m = shadowHost.shadowMargin
        NSLayoutConstraint.activate([
            glass.topAnchor.constraint(equalTo: shadowHost.topAnchor, constant: m),
            glass.bottomAnchor.constraint(equalTo: shadowHost.bottomAnchor, constant: -m),
            glass.leadingAnchor.constraint(equalTo: shadowHost.leadingAnchor, constant: m),
            glass.trailingAnchor.constraint(equalTo: shadowHost.trailingAnchor, constant: -m),
            glass.widthAnchor.constraint(lessThanOrEqualToConstant: 432),

            hoverView.topAnchor.constraint(equalTo: glass.contentContainer.topAnchor),
            hoverView.bottomAnchor.constraint(equalTo: glass.contentContainer.bottomAnchor),
            hoverView.leadingAnchor.constraint(equalTo: glass.contentContainer.leadingAnchor),
            hoverView.trailingAnchor.constraint(equalTo: glass.contentContainer.trailingAnchor),

            badgeView.widthAnchor.constraint(equalToConstant: 32),
            badgeView.heightAnchor.constraint(equalToConstant: 32),

            progressTrack.heightAnchor.constraint(equalToConstant: 5),
            progressTrack.widthAnchor.constraint(greaterThanOrEqualToConstant: 180),
            progressTrack.widthAnchor.constraint(equalTo: textStack.widthAnchor),

            row.topAnchor.constraint(equalTo: glass.contentContainer.topAnchor, constant: 14),
            row.bottomAnchor.constraint(equalTo: glass.contentContainer.bottomAnchor, constant: -14),
            row.leadingAnchor.constraint(equalTo: glass.contentContainer.leadingAnchor, constant: 17),
            row.trailingAnchor.constraint(equalTo: glass.contentContainer.trailingAnchor, constant: -17),
        ])
    }

    /// 切换设置时同步清理队列，避免旧提示在下一次操作时重新出现。
    private func filterNotices() {
        waiting.removeAll { !$0.shouldShow(in: Self.feedback) }
        guard let currentNotice, !currentNotice.shouldShow(in: Self.feedback) else { return }
        showNext()
    }

    private func showNext() {
        timer?.invalidate()
        timer = nil
        fireDate = nil
        holdUntil = .distantPast
        remainingWhenHovered = nil
        isHovered = false
        isUndoing = false
        if waiting.isEmpty {
            presentationToken += 1
            currentNotice = nil
            isVisible = false
            hide()
        } else {
            present(waiting.removeFirst())
        }
    }

    func show(_ notice: Notice) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { self.show(notice) }
            return
        }
        guard notice.shouldShow(in: Self.feedback) else { return }
        // 连续进度更新时原位平滑刷新进度条，不闪跳、不重置悬停态
        if isVisible, currentNotice?.kind == .working, notice.kind == .working,
           currentNotice?.jobID == notice.jobID {
            updateWorkingInPlace(notice)
            return
        }
        if notice.kind == .working, let id = notice.jobID,
           let index = waiting.firstIndex(where: { $0.jobID == id }) {
            waiting[index] = notice
            return
        }
        if isVisible, currentNotice?.kind == .working, notice.kind == .working {
            waiting.append(notice)
            return
        }
        let wait = holdUntil.timeIntervalSinceNow
        guard wait <= 0 else {
            waiting.append(notice)
            advance(after: wait)
            return
        }
        present(notice)
    }

    func finishJob(_ id: Int) {
        waiting.removeAll { $0.jobID == id && $0.kind == .working }
        if currentNotice?.jobID == id, currentNotice?.kind == .working { advance(after: 0.05) }
    }

    private func updateWorkingInPlace(_ notice: Notice) {
        let titleChanged = currentNotice?.title != notice.title
        currentNotice = notice
        fill(notice)
        resizePreservingOrigin()
        advance(after: max(notice.duration, 3.0))
        if titleChanged { announce(notice) }
    }

    private func present(_ notice: Notice) {
        currentNotice = notice
        isUndoing = false
        isHovered = false
        remainingWhenHovered = nil

        fill(notice)

        // 仅可撤销状态开启鼠标交互，普通浮层始终 100% 穿透
        panel.ignoresMouseEvents = !notice.isUndoable
        hoverView.trackingEnabled = notice.isUndoable

        shadowHost.layoutSubtreeIfNeeded()
        let fitting = glass.fittingSize
        let size = NSSize(width: min(432, max(210, fitting.width.rounded(.up))),
                          height: max(60, fitting.height.rounded(.up)))
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        let origin = Self.origin(for: size, near: mouse, in: screen?.visibleFrame ?? .zero)
        let cardFrame = NSRect(origin: origin, size: size)
        let fullFrame = cardFrame.insetBy(dx: -shadowHost.shadowMargin, dy: -shadowHost.shadowMargin)

        let wasVisible = isVisible
        isVisible = true
        presentationToken += 1

        // 快速任务可能在入场动画结束前切到可撤销状态。只淡入，避免旧动画写回进度条的尺寸。
        panel.setFrame(fullFrame, display: true)
        if !wasVisible { panel.alphaValue = 0 }
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = PrismStyle.reduceMotion ? 0.10 : 0.15
            panel.animator().alphaValue = 1
        }

        // 失败至少保底 2.5 秒不被顶掉
        holdUntil = notice.kind == .failure ? Date().addingTimeInterval(2.5) : .distantPast
        let duration = notice.kind == .failure ? max(notice.duration, 2.8) : notice.duration
        advance(after: duration)
        announce(notice)
    }

    private func resizePreservingOrigin() {
        shadowHost.layoutSubtreeIfNeeded()
        let fitting = glass.fittingSize
        let size = NSSize(width: min(432, max(210, fitting.width.rounded(.up))),
                          height: max(60, fitting.height.rounded(.up)))
        let currentCard = panel.frame.insetBy(dx: shadowHost.shadowMargin, dy: shadowHost.shadowMargin)
        var nextCard = NSRect(x: currentCard.minX, y: currentCard.maxY - size.height,
                              width: size.width, height: size.height)
        if let screen = panel.screen ?? NSScreen.main {
            let safe = screen.visibleFrame.insetBy(dx: 12, dy: 12)
            nextCard.origin.x = max(safe.minX, min(nextCard.origin.x, safe.maxX - size.width))
            nextCard.origin.y = max(safe.minY, min(nextCard.origin.y, safe.maxY - size.height))
        }
        panel.setFrame(nextCard.insetBy(dx: -shadowHost.shadowMargin, dy: -shadowHost.shadowMargin), display: true)
    }

    private func fill(_ notice: Notice) {
        let dark = PrismStyle.isDark(glass.effectiveAppearance)
        titleLabel.stringValue = notice.title
        titleLabel.textColor = PrismStyle.ink(dark: dark)

        let hasDetail = notice.detail?.isEmpty == false
        detailLabel.stringValue = notice.detail ?? ""
        detailLabel.textColor = PrismStyle.muted(dark: dark)
        detailLabel.isHidden = !hasDetail

        let isWorking = notice.kind == .working
        progressTrack.isHidden = !isWorking
        if isWorking {
            progressTrack.setProgress(notice.progress ?? 0.56)
        }

        undoButton.isHidden = !notice.isUndoable
        undoButton.isEnabled = !isUndoing
        undoButton.title = notice.undoLabel ?? L10n.text("撤销")
        undoButton.updateAppearance()
        undoButton.setAccessibilityLabel(undoButton.title)

        titleLabel.preferredMaxLayoutWidth = notice.isUndoable ? 260 : 334
        detailLabel.preferredMaxLayoutWidth = notice.isUndoable ? 260 : 334

        let hue: NSColor
        switch notice.kind {
        case .success:
            hue = NSColor(srgbRed: 36 / 255, green: 235 / 255, blue: 214 / 255, alpha: 1)
        case .info, .working:
            hue = NSColor(srgbRed: 75 / 255, green: 164 / 255, blue: 252 / 255, alpha: 1)
        case .attention, .failure:
            hue = NSColor(srgbRed: 251 / 255, green: 167 / 255, blue: 61 / 255, alpha: 1)
        }
        glass.accentHue = hue
        badgeView.configure(kind: notice.kind, hue: hue)
        shadowHost.needsDisplay = true
    }

    @objc private func handleUndoClick() {
        guard let notice = currentNotice, let onUndo = notice.onUndo, !isUndoing else { return }
        isUndoing = true
        timer?.invalidate()
        timer = nil
        undoButton.isEnabled = false
        undoButton.title = L10n.text("撤销中…")
        undoButton.updateAppearance()

        let token = presentationToken
        onUndo { [weak self] result in
            DispatchQueue.main.async {
                guard let self else { return }
                let response: Notice
                switch result {
                case .success(let message):
                    response = Notice(kind: .success, title: message, seconds: 2.2)
                case .failure(let problem):
                    response = Notice(kind: .failure, title: L10n.text("没能撤销"), detail: problem.reason, seconds: 3.5)
                }
                guard self.presentationToken == token else {
                    if response.kind == .failure { self.show(response) }
                    return
                }
                guard response.shouldShow(in: Self.feedback) else { return self.showNext() }
                self.isUndoing = false
                self.isHovered = false
                self.remainingWhenHovered = nil
                self.currentNotice = response
                self.panel.ignoresMouseEvents = true
                self.hoverView.trackingEnabled = false
                self.fill(response)
                self.resizePreservingOrigin()
                self.holdUntil = response.kind == .failure ? Date().addingTimeInterval(2.5) : .distantPast
                self.advance(after: response.duration)
                self.announce(response)
            }
        }
    }

    private func handleHoverChanged(_ inside: Bool) {
        guard currentNotice?.isUndoable == true, !isUndoing else { return }
        isHovered = inside
        if inside {
            if let fireDate {
                remainingWhenHovered = max(1.2, fireDate.timeIntervalSinceNow)
            }
            timer?.invalidate()
            timer = nil
        } else {
            let resume = remainingWhenHovered ?? 1.5
            remainingWhenHovered = nil
            advance(after: resume)
        }
    }

    private func advance(after seconds: TimeInterval) {
        timer?.invalidate()
        guard !isHovered else {
            remainingWhenHovered = max(seconds, 1.2)
            return
        }
        let delay = max(seconds, 0.05)
        fireDate = Date().addingTimeInterval(delay)
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            self?.showNext()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func hide() {
        let token = presentationToken
        panel.ignoresMouseEvents = true
        hoverView.trackingEnabled = false
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = PrismStyle.reduceMotion ? 0.10 : 0.20
            panel.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            guard let self, self.presentationToken == token else { return }
            self.panel.orderOut(nil)
        }
    }

    private func announce(_ notice: Notice) {
        let text = [notice.title, notice.detail].compactMap { $0 }.joined(separator: L10n.text("，"))
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    /// 放在鼠标右下方 16pt；靠近屏幕边缘时换到另一侧，留 12pt 安全边
    static func origin(for size: NSSize, near mouse: NSPoint, in visible: NSRect) -> NSPoint {
        let gap: CGFloat = 16, margin: CGFloat = 12
        let area = visible.insetBy(dx: margin, dy: margin)
        var x = mouse.x + gap
        var y = mouse.y - gap - size.height
        if x + size.width > area.maxX { x = mouse.x - gap - size.width }
        if y < area.minY { y = mouse.y + gap }
        return NSPoint(x: max(area.minX, min(x, area.maxX - size.width)),
                       y: max(area.minY, min(y, area.maxY - size.height)))
    }

    private static func makeLabel(size: CGFloat, weight: NSFont.Weight, lines: Int) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: "")
        label.font = .systemFont(ofSize: size, weight: weight)
        label.isSelectable = false
        label.maximumNumberOfLines = lines
        label.cell?.truncatesLastVisibleLine = true
        label.preferredMaxLayoutWidth = 320
        return label
    }
}

// MARK: - HUD 子组件

private final class HUDHoverOverlay: NSView {
    var onHoverChange: ((Bool) -> Void)?
    var trackingEnabled: Bool = false {
        didSet { updateTrackingAreas() }
    }
    private var area: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area); self.area = nil }
        guard trackingEnabled else { return }
        let next = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(next)
        area = next
    }

    override func mouseEntered(with event: NSEvent) { onHoverChange?(true) }
    override func mouseExited(with event: NSEvent) { onHoverChange?(false) }
}

private final class HUDStatusBadge: NSView {
    private var kind: Notice.Kind = .success
    private var hue: NSColor = .systemTeal

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(kind: Notice.Kind, hue: NSColor) {
        self.kind = kind
        self.hue = hue
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = PrismStyle.isDark(effectiveAppearance)
        let tone: NSColor = switch kind {
        case .success: PrismStyle.green(dark: dark)
        case .info, .working: PrismStyle.blue(dark: dark)
        case .attention, .failure: PrismStyle.amber(dark: dark)
        }

        let circle = bounds.insetBy(dx: 1, dy: 1)
        ctx.saveGState()
        // 内部柔和色光
        if !PrismStyle.reduceTransparency {
            ctx.setFillColor(hue.withAlphaComponent(dark ? 0.22 : 0.14).cgColor)
            ctx.fillEllipse(in: circle)
        }
        ctx.setStrokeColor(tone.cgColor)
        ctx.setLineWidth(1.2)
        ctx.strokeEllipse(in: circle)

        // 顶部细白反光弧
        if !PrismStyle.reduceTransparency {
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.85).cgColor)
            ctx.setLineWidth(1.0)
            ctx.move(to: CGPoint(x: bounds.minX + 8, y: bounds.maxY - 1.2))
            ctx.addLine(to: CGPoint(x: bounds.maxX - 8, y: bounds.maxY - 1.2))
            ctx.strokePath()
        }

        // 中央状态矢量符号（16×16 坐标系居中缩放至 18×18）
        let glyphSize: CGFloat = 18
        let ox = (bounds.width - glyphSize) / 2
        let oy = (bounds.height + glyphSize) / 2
        let s = glyphSize / 16.0
        ctx.translateBy(x: ox, y: oy)
        ctx.scaleBy(x: s, y: -s)
        ctx.setStrokeColor(tone.cgColor)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        let pathString: String
        let width: CGFloat
        switch kind {
        case .working:
            pathString = "M8 1.6A6.4 6.4 0 1 1 3 12M5 8l3 3 3-3M8 4v7"
            width = 1.65
        case .attention, .failure:
            pathString = "M8 3v6M8 12v.2"
            width = 2.0
        case .success, .info:
            pathString = "M3 8l3.6 3.6L13 4"
            width = 1.9
        }
        ctx.addPath(SVGPathParser.parse(pathString))
        ctx.setLineWidth(width)
        ctx.strokePath()
        ctx.restoreGState()
    }
}

private final class HUDProgressBar: NSView {
    private let track = CALayer()
    private let fill = CAGradientLayer()
    private var progress: CGFloat = 0.56

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        track.cornerRadius = 2.5
        layer?.addSublayer(track)

        fill.cornerRadius = 2.5
        fill.startPoint = CGPoint(x: 0, y: 0.5)
        fill.endPoint = CGPoint(x: 1, y: 0.5)
        fill.colors = [
            PrismStyle.hex(0x15BAD1).cgColor,
            PrismStyle.hex(0x5C94FF).cgColor,
            PrismStyle.hex(0xAE7DF7).cgColor,
        ]
        layer?.addSublayer(fill)
        updateColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func setProgress(_ value: Double) {
        progress = CGFloat(min(max(value, 0.06), 1.0))
        needsLayout = true
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(PrismStyle.reduceMotion)
        CATransaction.setAnimationDuration(0.18)
        track.frame = bounds
        fill.frame = CGRect(x: 0, y: 0, width: bounds.width * progress, height: bounds.height)
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        let dark = PrismStyle.isDark(effectiveAppearance)
        track.backgroundColor = PrismStyle.line(dark: dark).cgColor
    }
}
