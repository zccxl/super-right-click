import AppKit

/// 预览只勾选计划中的行。保留原始下标和预定落点，执行时由调用方复核。
final class TransferWindow: NSObject, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private let plan: TransferPlan
    private let eligible: IndexSet
    private var checked: IndexSet
    private var completion: ((IndexSet?) -> Void)?

    private let window: NSWindow
    private let root = TransferBackground()
    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let folder = NSTextField(labelWithString: "")
    private let summary = NSTextField(labelWithString: "")
    private let card = NSView()
    private let selectAll = NSButton(checkboxWithTitle: L10n.text("全选可执行项"), target: nil, action: nil)
    private let shortcut = NSTextField(labelWithString: L10n.text("按空格键切换所选行的勾选状态"))
    private let table = TransferTable()
    private let note = NSTextField(labelWithString: "")
    private let cancel: PrismButton
    private let confirm: PrismButton

    init(plan: TransferPlan, verb: String, completion: @escaping (IndexSet?) -> Void) {
        self.plan = plan
        self.completion = completion
        eligible = IndexSet(plan.rows.indices.filter { plan.rows[$0].canExecute })
        checked = eligible
        let height = 170 + CGFloat(min(8, max(2, plan.rows.count))) * TransferCell.height
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: height),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: true)
        cancel = PrismButton(title: eligible.isEmpty ? L10n.text("关闭") : L10n.text("取消"))
        confirm = PrismButton(title: L10n.text("确认%@", verb), style: .primary)
        super.init()

        window.title = L10n.text("%@预览", verb)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.tabbingMode = .disallowed
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 660, height: 280)
        window.delegate = self
        window.contentView = root
        root.onAppearanceChange = { [weak self] in self?.applyTheme() }
        buildLayout()
        applyTheme()
        updateSelection()
        window.initialFirstResponder = eligible.isEmpty ? cancel : table
    }

    func show() {
        guard completion != nil else { return }
        if !window.isVisible { window.center() }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func buildLayout() {
        icon.image = NSImage(systemSymbolName: plan.mode == .copy ? "doc.on.doc" : "folder", accessibilityDescription: nil)
        icon.symbolConfiguration = .init(pointSize: 19, weight: .medium)
        title.stringValue = window.title
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        folder.stringValue = L10n.text("目标文件夹：%@", plan.folder.path)
        folder.toolTip = plan.folder.path
        folder.lineBreakMode = .byTruncatingMiddle
        folder.font = .systemFont(ofSize: 12)
        folder.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        summary.font = PrismStyle.roundedFont(size: 12, weight: .semibold)
        summary.setContentCompressionResistancePriority(.required, for: .horizontal)

        card.wantsLayer = true
        card.layer?.cornerRadius = 13
        card.layer?.cornerCurve = .continuous
        card.layer?.borderWidth = 1
        selectAll.allowsMixedState = true
        selectAll.isEnabled = !eligible.isEmpty
        selectAll.target = self
        selectAll.action = #selector(toggleAll)
        shortcut.font = .systemFont(ofSize: 11.5)
        shortcut.isHidden = eligible.isEmpty
        let divider = NSBox()
        divider.boxType = .separator
        let scroll = makeList()

        note.font = .systemFont(ofSize: 12)
        note.stringValue = eligible.isEmpty ? L10n.text("没有可执行的项目") : L10n.text("重名时保留两份，不覆盖已有文件")
        cancel.keyEquivalent = "\u{1b}"
        cancel.target = self
        cancel.action = #selector(cancelTapped)
        confirm.keyEquivalent = "\r"
        confirm.target = self
        confirm.action = #selector(confirmTapped)
        let actions = NSStackView(views: eligible.isEmpty ? [cancel] : [cancel, confirm])
        actions.spacing = 10
        actions.setContentCompressionResistancePriority(.required, for: .horizontal)

        for view in [icon, title, folder, summary, card, note, actions] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        for view in [selectAll, shortcut, divider, scroll] {
            view.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(view)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 80),
            icon.centerYAnchor.constraint(equalTo: root.topAnchor, constant: 28),
            icon.widthAnchor.constraint(equalToConstant: 24),
            title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 10),
            title.topAnchor.constraint(equalTo: root.topAnchor, constant: 10),
            folder.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            folder.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 2),
            folder.trailingAnchor.constraint(lessThanOrEqualTo: summary.leadingAnchor, constant: -14),
            summary.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
            summary.centerYAnchor.constraint(equalTo: icon.centerYAnchor),

            card.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            card.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            card.topAnchor.constraint(equalTo: root.topAnchor, constant: 62),
            card.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -62),
            selectAll.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            selectAll.centerYAnchor.constraint(equalTo: card.topAnchor, constant: 19),
            shortcut.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -15),
            shortcut.centerYAnchor.constraint(equalTo: selectAll.centerYAnchor),
            divider.topAnchor.constraint(equalTo: card.topAnchor, constant: 38),
            divider.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: divider.bottomAnchor, constant: 1),
            scroll.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -6),
            scroll.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 6),
            scroll.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -6),

            note.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            note.centerYAnchor.constraint(equalTo: actions.centerYAnchor),
            note.trailingAnchor.constraint(lessThanOrEqualTo: actions.leadingAnchor, constant: -12),
            actions.centerYAnchor.constraint(equalTo: root.bottomAnchor, constant: -31),
            actions.trailingAnchor.constraint(equalTo: card.trailingAnchor),
        ])
    }

    private func makeList() -> NSScrollView {
        let column = NSTableColumn(identifier: TransferCell.reuseID)
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.style = .plain
        table.headerView = nil
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.rowHeight = TransferCell.height
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.allowsMultipleSelection = true
        table.gridStyleMask = .solidHorizontalGridLineMask
        table.dataSource = self
        table.delegate = self
        table.toggleSelection = { [weak self] in self?.toggleHighlightedRows() }
        table.setAccessibilityLabel(window.title)
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = table
        if let first = eligible.first { table.selectRowIndexes(IndexSet(integer: first), byExtendingSelection: false) }
        return scroll
    }

    private func applyTheme() {
        let dark = PrismStyle.isDark(root.effectiveAppearance)
        icon.contentTintColor = PrismStyle.blue(dark: dark)
        title.textColor = PrismStyle.ink(dark: dark)
        summary.textColor = PrismStyle.blue(dark: dark)
        for label in [folder, shortcut, note] { label.textColor = PrismStyle.muted(dark: dark) }
        card.layer?.backgroundColor = (dark ? PrismStyle.hex(0x1E293D) : .white).cgColor
        card.layer?.borderColor = PrismStyle.line(dark: dark).cgColor
        table.gridColor = PrismStyle.line(dark: dark)
        table.enumerateAvailableRowViews { rowView, index in
            guard self.plan.rows.indices.contains(index),
                  let cell = rowView.view(atColumn: 0) as? TransferCell else { return }
            cell.configure(self.plan.rows[index], dark: dark)
        }
    }

    // 勾选状态与表格高亮分开。批量切换只更新已经创建的复用行。
    private func updateSelection() {
        selectAll.state = checked.isEmpty ? .off : checked == eligible ? .on : .mixed
        summary.stringValue = L10n.text("已勾选 %@ 项，跳过 %@ 项", checked.count, plan.rows.count - checked.count)
        confirm.isEnabled = !checked.isEmpty
        confirm.updateAppearance()
        table.enumerateAvailableRowViews { rowView, index in
            let cell = rowView.view(atColumn: 0) as? TransferCell
            cell?.checkbox.state = self.checked.contains(index) ? .on : .off
        }
    }

    @objc private func toggleAll() {
        checked = checked == eligible ? [] : eligible
        updateSelection()
    }

    @objc private func toggleRow(_ sender: NSButton) {
        let index = table.row(for: sender)
        guard eligible.contains(index) else { return }
        if sender.state == .on { checked.insert(index) } else { checked.remove(index) }
        updateSelection()
    }

    private func toggleHighlightedRows() {
        let indexes = table.selectedRowIndexes.intersection(eligible)
        guard !indexes.isEmpty else { return }
        if indexes.isSubset(of: checked) {
            checked.subtract(indexes)
        } else {
            checked.formUnion(indexes)
        }
        updateSelection()
    }

    @objc private func cancelTapped() {
        window.close()
    }

    @objc private func confirmTapped() {
        guard let completion, !checked.isEmpty else { return }
        self.completion = nil
        window.close()
        completion(checked)
    }

    func windowWillClose(_ notification: Notification) {
        let callback = completion
        completion = nil
        callback?(nil)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { plan.rows.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        TransferRowView()
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard plan.rows.indices.contains(row) else { return nil }
        let cell = tableView.makeView(withIdentifier: TransferCell.reuseID, owner: self) as? TransferCell ?? TransferCell()
        cell.checkbox.target = self
        cell.checkbox.action = #selector(toggleRow(_:))
        cell.checkbox.state = checked.contains(row) ? .on : .off
        cell.configure(plan.rows[row], dark: PrismStyle.isDark(root.effectiveAppearance))
        return cell
    }
}

private final class TransferBackground: NSView {
    var onAppearanceChange: (() -> Void)?

    override func draw(_ dirtyRect: NSRect) {
        let dark = PrismStyle.isDark(effectiveAppearance)
        (dark ? PrismStyle.hex(0x161E2E) : PrismStyle.hex(0xF3F6FB)).setFill()
        dirtyRect.fill()
        let tint = NSGradient(starting: PrismStyle.cyan(dark: dark).withAlphaComponent(0.09),
                              ending: NSColor.systemPurple.withAlphaComponent(0.08))
        tint?.draw(in: NSRect(x: 0, y: bounds.height - 54, width: bounds.width, height: 54), angle: 0)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
        onAppearanceChange?()
    }
}

private final class TransferTable: NSTableView {
    var toggleSelection: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if event.charactersIgnoringModifiers == " ", event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
            if !event.isARepeat { toggleSelection?() }
            return
        }
        super.keyDown(with: event)
    }
}

private final class TransferRowView: NSTableRowView {
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }

    override func drawSelection(in dirtyRect: NSRect) {
        let dark = PrismStyle.isDark(effectiveAppearance)
        let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), xRadius: 8, yRadius: 8)
        PrismStyle.mark(dark: dark).setFill()
        outline.fill()
        PrismStyle.focus(dark: dark).withAlphaComponent(0.5).setStroke()
        outline.stroke()
    }
}

private final class TransferCell: NSTableCellView {
    static let reuseID = NSUserInterfaceItemIdentifier("TransferCell")
    static let height: CGFloat = 58
    let checkbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let name = NSTextField(labelWithString: "")
    private let source = NSTextField(labelWithString: "")
    private let arrow = NSImageView()
    private let destination = NSTextField(labelWithString: "")
    private let detail = NSTextField(wrappingLabelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = Self.reuseID
        arrow.image = NSImage(systemSymbolName: "arrow.right", accessibilityDescription: nil)
        for label in [name, destination, source, detail] {
            label.lineBreakMode = .byTruncatingMiddle
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        name.font = .systemFont(ofSize: 13, weight: .semibold)
        destination.font = name.font
        source.font = .systemFont(ofSize: 11.5)
        detail.font = source.font
        for view in [checkbox, name, source, arrow, destination, detail] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            checkbox.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            checkbox.centerYAnchor.constraint(equalTo: centerYAnchor),
            checkbox.widthAnchor.constraint(equalToConstant: 18),
            arrow.centerXAnchor.constraint(equalTo: centerXAnchor, constant: 8),
            arrow.centerYAnchor.constraint(equalTo: centerYAnchor),
            arrow.widthAnchor.constraint(equalToConstant: 18),

            name.leadingAnchor.constraint(equalTo: checkbox.trailingAnchor, constant: 11),
            name.trailingAnchor.constraint(equalTo: arrow.leadingAnchor, constant: -14),
            name.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -9),
            source.leadingAnchor.constraint(equalTo: name.leadingAnchor),
            source.trailingAnchor.constraint(equalTo: name.trailingAnchor),
            source.topAnchor.constraint(equalTo: name.bottomAnchor, constant: 2),

            destination.leadingAnchor.constraint(equalTo: arrow.trailingAnchor, constant: 14),
            destination.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            destination.centerYAnchor.constraint(equalTo: name.centerYAnchor),
            detail.leadingAnchor.constraint(equalTo: destination.leadingAnchor),
            detail.trailingAnchor.constraint(equalTo: destination.trailingAnchor),
            detail.topAnchor.constraint(equalTo: destination.bottomAnchor, constant: 2),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(_ row: TransferPlan.Row, dark: Bool) {
        let url = row.file.sourceURL
        let target = row.destination ?? (row.alreadyThere ? url : nil)
        name.stringValue = url.lastPathComponent
        source.stringValue = url.deletingLastPathComponent().path
        destination.stringValue = target?.lastPathComponent ?? L10n.text("跳过")
        checkbox.isEnabled = row.canExecute
        checkbox.setAccessibilityLabel(url.path)
        let muted = PrismStyle.muted(dark: dark)
        let ink = row.canExecute ? PrismStyle.ink(dark: dark) : muted
        name.textColor = ink
        source.textColor = muted
        arrow.contentTintColor = row.canExecute ? PrismStyle.blue(dark: dark) : muted
        destination.textColor = row.renamed ? PrismStyle.blue(dark: dark) : ink

        var notices: [String] = []
        if let issue = row.issue { notices.append(issue.reason) }
        if row.alreadyThere { notices.append(L10n.text("已在目标文件夹中")) }
        if row.renamed { notices.append(L10n.text("重名，保留两份")) }
        if row.crossVolume { notices.append(L10n.text("跨卷")) }
        let status = notices.joined(separator: " · ")
        detail.stringValue = notices.isEmpty ? target?.deletingLastPathComponent().path ?? "" : status
        detail.maximumNumberOfLines = row.issue == nil ? 1 : 2
        detail.lineBreakMode = row.issue == nil ? .byTruncatingMiddle : .byTruncatingTail
        detail.textColor = row.issue != nil ? PrismStyle.warn(dark: dark)
            : row.renamed || row.crossVolume ? PrismStyle.amber(dark: dark) : muted
        toolTip = [url.path, target?.path, status.isEmpty ? nil : status].compactMap { $0 }.joined(separator: "\n")
        checkbox.setAccessibilityHelp(toolTip)
    }
}
