import AppKit
import QuartzCore

/// 棱光确认弹窗（纯 AppKit + QuartzCore）：
/// - 彻底删除确认窗：默认聚焦「取消」，Esc 退出，**回车永远拦截不触发删除**，需明确点击或无障碍激活红色「彻底删除」。
/// - 文件访问引导窗：Esc 以后再说，回车打开「文件与文件夹」。
/// - 结束后把键盘焦点归还给刚才的前台应用（访达）。
enum Dialogs {
    /// 彻底删除之前确认
    static func confirmDelete(_ urls: [URL], proceed: @escaping () -> Void) {
        present {
            let title = urls.count == 1
                ? L10n.text("彻底删除「%@」？", urls[0].lastPathComponent)
                : L10n.text("彻底删除这 %@ 项？", urls.count)
            let files = urls.prefix(4).map(\.lastPathComponent)
                + (urls.count > 4 ? [L10n.text("……等 %@ 项", urls.count)] : [])
            let confirmed = PrismDialogPanel.runModal(
                kind: .delete(files: files),
                title: title,
                detail: L10n.text("删除后在废纸篓里也找不回来。"),
                cancelTitle: L10n.text("取消"),
                confirmTitle: L10n.text("彻底删除"),
                isDestructive: true
            )
            if confirmed { proceed() }
        }
    }

    private static var didShowPrivacyGuide = false

    /// 被 macOS 隐私保护挡住时引导授权；每次启动最多出现一次
    static func showPrivacyGuide(for url: URL) {
        guard !didShowPrivacyGuide else { return }
        didShowPrivacyGuide = true
        present {
            let confirmed = PrismDialogPanel.runModal(
                kind: .privacy,
                title: L10n.text("超右没有权限访问「%@」", url.lastPathComponent),
                detail: L10n.text("请检查文件的读写权限及「隐私与安全性 → 文件与文件夹」。受保护的位置可能还需要完整磁盘访问权限。"),
                cancelTitle: L10n.text("以后再说"),
                confirmTitle: L10n.text("打开系统设置"),
                isDestructive: false
            )
            if confirmed { SystemSettings.open(.filesAndFolders) }
        }
    }

    /// 弹窗从运行循环打开，避免嵌套在主队列任务里阻塞后续右键操作
    private static func present(_ body: @escaping () -> Void) {
        RunLoop.main.perform(inModes: [.common], block: body)
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }
}

// MARK: - 棱光模态对话框（纯 AppKit）

private final class PrismDialogPanel: NSPanel {
    enum Kind {
        case delete(files: [String])
        case privacy
    }

    private let isDestructive: Bool
    private var didConfirm = false
    private let cancelButton: PrismButton
    private let confirmButton: PrismButton
    private let hintLabel: NSTextField

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    static func runModal(kind: Kind,
                         title: String,
                         detail: String,
                         cancelTitle: String,
                         confirmTitle: String,
                         isDestructive: Bool) -> Bool {
        let dialog = PrismDialogPanel(kind: kind, title: title, detail: detail,
                                      cancelTitle: cancelTitle, confirmTitle: confirmTitle,
                                      isDestructive: isDestructive)
        let previous = NSWorkspace.shared.frontmostApplication
        NSApp.activate(ignoringOtherApps: true)
        dialog.centerOnActiveScreen()
        dialog.makeKeyAndOrderFront(nil)
        dialog.makeFirstResponder(dialog.cancelButton)
        _ = NSApp.runModal(for: dialog)
        dialog.orderOut(nil)
        if let previous, previous != .current {
            previous.activate(from: .current)
        }
        return dialog.didConfirm
    }

    private init(kind: Kind,
                 title: String,
                 detail: String,
                 cancelTitle: String,
                 confirmTitle: String,
                 isDestructive: Bool) {
        self.isDestructive = isDestructive
        self.cancelButton = PrismButton(title: cancelTitle, style: .neutral)
        self.confirmButton = PrismButton(title: confirmTitle, style: isDestructive ? .danger : .primary)
        self.hintLabel = NSTextField(labelWithString: "")

        let width: CGFloat = isDestructive ? 336 : 352
        super.init(contentRect: NSRect(x: 0, y: 0, width: width + 56, height: 300),
                   styleMask: [.borderless], backing: .buffered, defer: false)

        level = .modalPanel
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovableByWindowBackground = true

        let shadowHost = PrismShadowHost(margin: 28, cornerRadius: 23)
        let glass = PrismGlassView(cornerRadius: 23)
        glass.accentHue = isDestructive
            ? NSColor(srgbRed: 1.0, green: 146 / 255, blue: 65 / 255, alpha: 1)
            : NSColor(srgbRed: 74 / 255, green: 186 / 255, blue: 243 / 255, alpha: 1)
        glass.translatesAutoresizingMaskIntoConstraints = false
        shadowHost.addSubview(glass)
        contentView = shadowHost

        let dark = PrismStyle.isDark(glass.effectiveAppearance)

        // 顶图（60×60）
        let topVisual: NSView
        switch kind {
        case .delete:
            topVisual = DeleteBadgeView()
        case .privacy:
            let iv = NSImageView(image: NSApp.applicationIconImage)
            iv.imageScaling = .scaleProportionallyUpOrDown
            topVisual = iv
        }
        topVisual.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            topVisual.widthAnchor.constraint(equalToConstant: 60),
            topVisual.heightAnchor.constraint(equalToConstant: 60),
        ])

        let titleField = NSTextField(wrappingLabelWithString: title)
        titleField.alignment = .center
        titleField.font = .systemFont(ofSize: 16, weight: .semibold)
        titleField.textColor = PrismStyle.ink(dark: dark)
        titleField.preferredMaxLayoutWidth = width - 44

        let detailField = NSTextField(wrappingLabelWithString: detail)
        detailField.alignment = .center
        detailField.font = .systemFont(ofSize: 12, weight: .regular)
        detailField.textColor = PrismStyle.muted(dark: dark)
        detailField.preferredMaxLayoutWidth = width - 44

        hintLabel.alignment = .center
        hintLabel.font = .systemFont(ofSize: 11.5, weight: .medium)
        hintLabel.textColor = PrismStyle.warn(dark: dark)
        hintLabel.isHidden = true

        var stackItems: [NSView] = [topVisual, titleField, detailField]

        if case .delete(let files) = kind, !files.isEmpty {
            let fileBox = FileListCard(files: files, dark: dark)
            stackItems.append(fileBox)
            fileBox.widthAnchor.constraint(equalToConstant: width - 44).isActive = true
        }
        stackItems.append(hintLabel)

        cancelButton.target = self
        cancelButton.action = #selector(cancelTapped)
        confirmButton.target = self
        confirmButton.action = #selector(confirmTapped)

        // 彻底删除严禁绑定回车；隐私引导允许回车打开系统设置
        cancelButton.keyEquivalent = "\u{1b}"
        confirmButton.keyEquivalent = isDestructive ? "" : "\r"

        let buttonRow = NSStackView(views: [cancelButton, confirmButton])
        buttonRow.orientation = .horizontal
        buttonRow.distribution = .fillEqually
        buttonRow.spacing = 10
        buttonRow.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            cancelButton.heightAnchor.constraint(equalToConstant: 32),
            confirmButton.heightAnchor.constraint(equalToConstant: 32),
            buttonRow.widthAnchor.constraint(equalToConstant: width - 44),
        ])
        stackItems.append(buttonRow)

        let vStack = NSStackView(views: stackItems)
        vStack.orientation = .vertical
        vStack.alignment = .centerX
        vStack.spacing = 10
        vStack.setCustomSpacing(14, after: topVisual)
        if case .delete = kind {
            vStack.setCustomSpacing(12, after: detailField)
        }
        vStack.setCustomSpacing(14, after: hintLabel)
        vStack.translatesAutoresizingMaskIntoConstraints = false
        glass.contentContainer.addSubview(vStack)

        let m = shadowHost.shadowMargin
        NSLayoutConstraint.activate([
            glass.widthAnchor.constraint(equalToConstant: width),
            glass.topAnchor.constraint(equalTo: shadowHost.topAnchor, constant: m),
            glass.bottomAnchor.constraint(equalTo: shadowHost.bottomAnchor, constant: -m),
            glass.leadingAnchor.constraint(equalTo: shadowHost.leadingAnchor, constant: m),
            glass.trailingAnchor.constraint(equalTo: shadowHost.trailingAnchor, constant: -m),

            vStack.topAnchor.constraint(equalTo: glass.contentContainer.topAnchor, constant: 22),
            vStack.bottomAnchor.constraint(equalTo: glass.contentContainer.bottomAnchor, constant: -18),
            vStack.leadingAnchor.constraint(equalTo: glass.contentContainer.leadingAnchor, constant: 22),
            vStack.trailingAnchor.constraint(equalTo: glass.contentContainer.trailingAnchor, constant: -22),
        ])

        setAccessibilityRole(.sheet)
        setAccessibilityLabel(title)

        shadowHost.layoutSubtreeIfNeeded()
        let size = shadowHost.fittingSize
        setContentSize(size)
    }

    private func centerOnActiveScreen() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { center(); return }
        let x = visible.midX - frame.width / 2
        let y = visible.midY - frame.height / 2 + 24
        setFrameOrigin(NSPoint(x: x.rounded(), y: y.rounded()))
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: // Esc
            cancelTapped()
        case 36, 76: // Return / NumpadEnter
            if isDestructive {
                // 彻底删除铁律：回车始终拦截，绝不误删
                hintLabel.stringValue = L10n.text("请点击「彻底删除」确认，或按 Esc 取消")
                hintLabel.isHidden = false
                contentView?.layoutSubtreeIfNeeded()
                if let size = contentView?.fittingSize {
                    let oldTop = frame.maxY
                    setFrame(NSRect(x: frame.minX, y: oldTop - size.height, width: size.width, height: size.height), display: true)
                }
                NSSound.beep()
            } else {
                confirmTapped()
            }
        case 48: // Tab
            let next = (firstResponder === cancelButton) ? confirmButton : cancelButton
            makeFirstResponder(next)
        case 49: // Space
            if firstResponder === cancelButton {
                cancelTapped()
            } else if !isDestructive {
                confirmTapped()
            }
        default:
            super.keyDown(with: event)
        }
    }

    @objc private func cancelTapped() {
        didConfirm = false
        NSApp.stopModal()
    }

    @objc private func confirmTapped() {
        didConfirm = true
        NSApp.stopModal()
    }
}

private final class DeleteBadgeView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let path = CGPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), cornerWidth: 17, cornerHeight: 17, transform: nil)
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        let colors = [PrismStyle.hex(0xFFEDC4).cgColor, PrismStyle.hex(0xFFB343).cgColor] as CFArray
        let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1])!
        ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: bounds.height), end: CGPoint(x: bounds.width, y: 0), options: [])
        ctx.restoreGState()

        ctx.addPath(path)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.75).cgColor)
        ctx.setLineWidth(1.2)
        ctx.strokePath()

        // 居中绘制废纸篓矢量路径
        ctx.saveGState()
        let iconSize: CGFloat = 34
        let s = iconSize / 16.0
        ctx.translateBy(x: (bounds.width - iconSize) / 2, y: (bounds.height + iconSize) / 2)
        ctx.scaleBy(x: s, y: -s)
        let bin = "M1.7 4h12.6M6 3.5V2q0-.5.5-.5h3q.5 0 .5.5v1.5M3.2 4.5l.7 8.5q.1 1.5 1.5 1.5h5.2q1.4 0 1.5-1.5l.7-8.5M6.5 7v4M9.5 7v4"
        ctx.addPath(SVGPathParser.parse(bin))
        ctx.setStrokeColor(PrismStyle.hex(0x752D00).cgColor)
        ctx.setLineWidth(1.25)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
        ctx.restoreGState()
    }
}

private final class FileListCard: NSView {
    init(files: [String], dark: Bool) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.cornerCurve = .continuous
        layer?.backgroundColor = PrismStyle.wash(dark: dark).cgColor
        layer?.borderColor = PrismStyle.line(dark: dark).cgColor
        layer?.borderWidth = 1

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 3
        stack.translatesAutoresizingMaskIntoConstraints = false
        for name in files {
            let label = NSTextField(labelWithString: name)
            label.font = .systemFont(ofSize: 12)
            label.textColor = PrismStyle.ink(dark: dark)
            label.lineBreakMode = .byTruncatingMiddle
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            stack.addArrangedSubview(label)
        }
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 11),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -11),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}
