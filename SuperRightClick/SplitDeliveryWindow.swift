import AppKit

/// 分件窗口只操作清单中的材料 ID。两个版本的顺序、附件和输出设置互相独立。
final class SplitDeliveryWindow: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    var onClose: (() -> Void)?
    private let onAction: (SplitDeliveryAction) -> Void
    private var state = SplitDeliveryState()
    private var audience: DeliveryAudience { versions.selectedSegment == 1 ? .team : .external }
    private var rows: [DeliveryItem] = []
    private var assigned = Set<UUID>()
    private var reviews: [UUID: DeliveryRow] = [:]
    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1040, height: 650),
                                  styleMask: [.titled, .closable, .resizable, .miniaturizable],
                                  backing: .buffered, defer: true)
    private let root = SplitSurface()
    private let cards = DeliveryAudience.allCases.map(SplitPartCard.init)
    private let list = SplitSurface()
    private let checks = SplitSurface()
    private let versions = NSSegmentedControl(labels: DeliveryAudience.allCases.map(\.title),
                                               trackingMode: .selectOne, target: nil, action: nil)
    private let hint = NSTextField(labelWithString: L10n.text("勾选分配，未选为附件的材料合并为 PDF"))
    private let table = SplitTable()
    private let scroll = NSScrollView()
    private let up = NSButton(title: "↑", target: nil, action: nil)
    private let down = NSButton(title: "↓", target: nil, action: nil)
    private let checkTitle = NSTextField(labelWithString: L10n.text("检查与提醒"))
    private let messages = NSTextView.scrollableTextView()
    private let acknowledge = NSButton(checkboxWithTitle: L10n.text("我已核对对外版的隐私提醒"), target: nil, action: nil)
    private let check = PrismButton(title: L10n.text("重新检查"))
    private let undo = PrismButton(title: L10n.text("撤销上次导出"))
    private let export = PrismButton(title: L10n.text("导出有变化的版本…"), style: .primary)
    private let cancel = PrismButton(title: L10n.text("取消导出"))
    private let progress = NSProgressIndicator()
    private let status = NSTextField(labelWithString: "")

    init(onAction: @escaping (SplitDeliveryAction) -> Void) {
        self.onAction = onAction
        super.init()
        window.title = L10n.text("分件交付")
        window.minSize = NSSize(width: 940, height: 550)
        window.tabbingMode = .disallowed
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = root
        root.layer?.borderWidth = 0
        root.layoutContent = { [weak self] in self?.layout() }
        root.onAppearance = { [weak self] in self?.theme() }
        for card in cards {
            card.send = { [weak self] action in self?.onAction(action) }
            root.addSubview(card)
        }
        for view in [list, checks, acknowledge, check, undo, export, cancel, progress, status] { root.addSubview(view) }
        for view in [versions, hint, up, down, scroll] { list.addSubview(view) }
        checks.addSubview(checkTitle)
        checks.addSubview(messages)
        versions.selectedSegment = 0
        versions.target = self
        versions.action = #selector(switchVersion)
        hint.font = .systemFont(ofSize: 11.5)
        hint.lineBreakMode = .byTruncatingTail
        hint.toolTip = hint.stringValue
        checkTitle.font = .systemFont(ofSize: 14, weight: .semibold)
        messages.drawsBackground = false
        if let text = messages.documentView as? NSTextView {
            text.isEditable = false
            text.drawsBackground = false
            text.font = .systemFont(ofSize: 12)
        }
        let column = NSTableColumn(identifier: SplitCell.reuseID)
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.style = .plain
        table.headerView = nil
        table.rowHeight = 54
        table.intercellSpacing = .zero
        table.gridStyleMask = .solidHorizontalGridLineMask
        table.backgroundColor = .clear
        table.dataSource = self
        table.delegate = self
        table.command = { [weak self] offset in self?.handleKey(offset) }
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        up.toolTip = L10n.text("上移（⌥↑）")
        down.toolTip = L10n.text("下移（⌥↓）")
        for button in [up, down, acknowledge, check, undo, export, cancel] {
            button.target = self
            button.action = #selector(clicked(_:))
        }
        cancel.keyEquivalent = "\u{1b}"
        export.keyEquivalent = "\r"
        export.keyEquivalentModifierMask = .command
        progress.isIndeterminate = false
        progress.maxValue = 1
        status.font = .systemFont(ofSize: 12, weight: .medium)
        status.lineBreakMode = .byTruncatingTail
        window.initialFirstResponder = table
        render(state)
    }

    func show() {
        if !window.isVisible { window.center() }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func layout() {
        let width = root.bounds.width, height = root.bounds.height
        let half = floor((width - 44) / 2)
        for (index, card) in cards.enumerated() {
            card.frame = NSRect(x: 16 + CGFloat(index) * (half + 12), y: 12, width: half, height: 184)
        }
        let sidebar: CGFloat = 282
        list.frame = NSRect(x: 16, y: 208, width: width - sidebar - 44, height: height - 290)
        checks.frame = NSRect(x: list.frame.maxX + 12, y: 208, width: sidebar, height: list.frame.height)
        let w = list.bounds.width
        versions.frame = NSRect(x: 12, y: 10, width: 188, height: 26)
        up.frame = NSRect(x: w - 86, y: 9, width: 38, height: 28)
        down.frame = NSRect(x: w - 48, y: 9, width: 38, height: 28)
        hint.frame = NSRect(x: 210, y: 16, width: w - 304, height: 17)
        scroll.frame = NSRect(x: 6, y: 46, width: w - 12, height: list.bounds.height - 53)
        checkTitle.frame = NSRect(x: 13, y: 14, width: sidebar - 26, height: 20)
        messages.frame = NSRect(x: 10, y: 43, width: sidebar - 20, height: checks.bounds.height - 55)
        status.frame = NSRect(x: 17, y: height - 70, width: width - 202, height: 18)
        progress.frame = NSRect(x: width - 170, y: height - 69, width: 154, height: 14)
        var edge = width - 16
        for button in [export, cancel, check, undo] where !button.isHidden {
            let size = button.intrinsicContentSize
            edge -= size.width
            button.frame = NSRect(x: edge, y: height - 43, width: size.width, height: 30)
            edge -= 10
        }
        acknowledge.frame = NSRect(x: 16, y: height - 40, width: max(0, edge - 20), height: 24)
    }

    func render(_ state: SplitDeliveryState, settingsOnly: Bool = false) {
        let continuingExport = self.state.busy && self.state.progress != nil && state.busy && state.progress != nil
        self.state = state
        progress.doubleValue = state.progress ?? 0
        status.stringValue = state.message
        status.toolTip = state.message
        // 同一轮导出中的进度更新无需重建行、重置滚动位置或触碰输入框。
        if continuingExport && !state.isError { return }
        for card in cards { card.render(state) }
        acknowledge.isHidden = !state.needsAcknowledgment
        acknowledge.state = state.draft.acknowledged ? .on : .off
        acknowledge.isEnabled = !state.busy && !state.checking
        check.isEnabled = !state.busy
        undo.isEnabled = state.canUndo && !state.busy
        export.isEnabled = state.canExport && state.draft.restricted.isDisjoint(with: state.draft.external.order)
        export.style = export.isEnabled ? .primary : .neutral
        cancel.isHidden = state.progress == nil
        progress.isHidden = state.progress == nil
        for button in [check, undo, cancel] { button.updateAppearance() }
        if !settingsOnly { updateList() }
        updateMessages()
        theme()
        root.needsLayout = true
    }

    private func theme() {
        let dark = PrismStyle.isDark(root.effectiveAppearance)
        root.layer?.backgroundColor = (dark ? PrismStyle.hex(0x161E2E) : PrismStyle.hex(0xF3F6FB)).cgColor
        for box in [list, checks] + cards {
            box.layer?.backgroundColor = (dark ? PrismStyle.hex(0x1E293D) : NSColor.white).cgColor
            box.layer?.borderColor = PrismStyle.line(dark: dark).cgColor
        }
        table.gridColor = PrismStyle.line(dark: dark)
        status.textColor = state.isError ? PrismStyle.warn(dark: dark) : PrismStyle.muted(dark: dark)
        hint.textColor = PrismStyle.muted(dark: dark)
    }

    private func updateList() {
        let previous = table.selectedRow
        let id = rows.indices.contains(previous) ? rows[previous].id : nil
        let part = state.draft[audience]
        assigned = Set(part.order)
        let byID = Dictionary(uniqueKeysWithValues: state.draft.items.map { ($0.id, $0) })
        rows = part.order.compactMap { byID[$0] } + state.draft.items.filter { !assigned.contains($0.id) }
        reviews = Dictionary(uniqueKeysWithValues: (state.parts[audience]?.review.rows ?? []).map { ($0.item.id, $0) })
        table.reloadData()
        if let index = rows.firstIndex(where: { $0.id == id }) ?? rows.indices.first {
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            if previous != index { table.scrollRowToVisible(index) }
        }
        updateArrows()
    }

    private func updateMessages() {
        var sections: [String] = []
        if state.isError && !state.message.isEmpty { sections.append(state.message) }
        // 阻断原因先于提示，避免对外版的长提醒把内部版错误挤到最下方。
        for key in [\PartReview.issues, \PartReview.warnings] {
            for version in DeliveryAudience.allCases {
                guard let notices = state.parts[version]?[keyPath: key], !notices.isEmpty else { continue }
                sections.append(([version.title] + notices.map { "• " + $0 }).joined(separator: "\n"))
            }
        }
        if state.draft.items.isEmpty { sections.append(L10n.text("请先添加交付材料")) }
        let text = messages.documentView as? NSTextView
        let content = sections.isEmpty ? L10n.text("暂无提醒") : sections.joined(separator: "\n\n")
        if text?.string != content {
            text?.string = content
            text?.scrollToBeginningOfDocument(nil)
        }
    }

    private func updateArrows() {
        let index = table.selectedRow
        let count = state.draft[audience].order.count
        up.isEnabled = !state.busy && index > 0 && index < count
        down.isEnabled = !state.busy && index >= 0 && index + 1 < count
    }

    func tableViewSelectionDidChange(_ notification: Notification) { updateArrows() }
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row) else { return nil }
        let cell = tableView.makeView(withIdentifier: SplitCell.reuseID, owner: self) as? SplitCell ?? SplitCell()
        let item = rows[row], included = assigned.contains(item.id)
        let restricted = state.draft.restricted.contains(item.id)
        let review = reviews[item.id]
        cell.name.stringValue = included ? "\(row + 1)  ·  \(item.label)" : item.label
        let notes = state.parts[audience]?.privacy[item.id] ?? []
        let problem = review?.error ?? review?.warning ?? notes.first
        cell.detail.stringValue = problem ?? item.url?.path ?? L10n.text("缺少必需材料")
        cell.detail.textColor = review?.error != nil ? .systemRed : problem != nil ? .systemOrange : .secondaryLabelColor
        cell.toolTip = ([item.url?.path, review?.error].compactMap { $0 } + notes).joined(separator: "\n")
        cell.assign.state = included ? .on : .off
        cell.assign.setAccessibilityLabel(item.label)
        cell.restricted.state = restricted ? .on : .off
        cell.attachment.state = state.draft[audience].attachments.contains(item.id) ? .on : .off
        for button in [cell.assign, cell.restricted, cell.attachment] {
            button.target = self
            button.action = #selector(rowClicked(_:))
            button.isEnabled = !state.busy
        }
        cell.attachment.isEnabled = included && !state.busy
        return cell
    }

    @objc private func rowClicked(_ button: NSButton) {
        let row = table.row(for: button)
        guard !state.busy, rows.indices.contains(row),
              let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? SplitCell else { return }
        let id = rows[row].id, value = button.state == .on
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        if button === cell.assign { onAction(.assign(id, audience, value)) }
        if button === cell.restricted { onAction(.restrict(id, value)) }
        if button === cell.attachment { onAction(.attach(id, audience, value)) }
    }

    private func handleKey(_ offset: Int) {
        let index = table.selectedRow
        guard !state.busy, rows.indices.contains(index) else { return }
        let id = rows[index].id
        if offset == 0 { onAction(.assign(id, audience, !assigned.contains(id))) }
        else if offset < 0 ? up.isEnabled : down.isEnabled { onAction(.move(id, audience, offset)) }
    }

    @objc private func switchVersion() { updateList() }

    func windowWillClose(_ notification: Notification) {
        if !state.busy { for card in cards { card.commit() } }
        onClose?()
    }

    @objc private func clicked(_ button: NSButton) {
        if button === cancel { return onAction(.cancel) }
        guard !state.busy else { return }
        if button === up || button === down { return handleKey(button === up ? -1 : 1) }
        if button === acknowledge { return onAction(.acknowledge(button.state == .on)) }
        guard window.makeFirstResponder(nil) else { return }
        for card in cards { card.commit() }
        guard !state.busy else { return }
        if button === check { return onAction(.check) }
        if button === undo { return onAction(.undo) }
        guard button === export, export.isEnabled else { return }
        let reviewID = state.reviewID
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, self.state.reviewID == reviewID,
                  self.export.isEnabled, let url = panel.url else { return }
            self.onAction(.export(url))
        }
    }
}

private class SplitSurface: NSView {
    var layoutContent: (() -> Void)?
    var onAppearance: (() -> Void)?
    override var isFlipped: Bool { true }
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.borderWidth = 1
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
    override func layout() { super.layout(); layoutContent?() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); onAppearance?() }
}

private final class SplitPartCard: SplitSurface, NSTextFieldDelegate {
    let audience: DeliveryAudience
    var send: ((SplitDeliveryAction) -> Void)?
    private var dirty = false
    private var previous: URL?
    private let title = NSTextField(labelWithString: "")
    private let metric = NSTextField(labelWithString: "")
    private let budget = NSProgressIndicator()
    private let name = NSTextField()
    private let limit = NSTextField()
    private let cap = NSTextField(labelWithString: L10n.text("大小上限 (MB)"))
    private let compress = NSButton(checkboxWithTitle: L10n.text("超限时进一步压缩图片"), target: nil, action: nil)
    private let path = NSTextField(labelWithString: "")
    private let reveal = PrismButton(title: L10n.text("显示目录"))

    init(_ audience: DeliveryAudience) {
        self.audience = audience
        super.init(frame: .zero)
        for view in [title, metric, budget, name, cap, limit, compress, path, reveal] { addSubview(view) }
        title.font = .systemFont(ofSize: 14, weight: .semibold)
        metric.font = PrismStyle.roundedFont(size: 12, weight: .medium)
        cap.font = .systemFont(ofSize: 12)
        path.font = .systemFont(ofSize: 11.5)
        path.lineBreakMode = .byTruncatingMiddle
        path.textColor = .secondaryLabelColor
        name.placeholderString = L10n.text("目标文件名")
        limit.placeholderString = L10n.text("不限")
        name.setAccessibilityLabel(L10n.text("目标文件名"))
        limit.setAccessibilityLabel(cap.stringValue)
        name.delegate = self
        limit.delegate = self
        budget.isIndeterminate = false
        budget.maxValue = 1
        compress.target = self
        compress.action = #selector(toggleCompression)
        reveal.target = self
        reveal.action = #selector(showFolder)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let w = bounds.width
        title.frame = NSRect(x: 14, y: 12, width: w - 28, height: 20)
        metric.frame = NSRect(x: 14, y: 36, width: w - 28, height: 17)
        budget.frame = NSRect(x: 14, y: 54, width: w - 28, height: 12)
        name.frame = NSRect(x: 14, y: 74, width: w - 208, height: 24)
        cap.frame = NSRect(x: w - 182, y: 78, width: 93, height: 18)
        limit.frame = NSRect(x: w - 87, y: 74, width: 73, height: 24)
        compress.frame = NSRect(x: 14, y: 106, width: w - 28, height: 22)
        let buttonWidth = reveal.intrinsicContentSize.width
        path.frame = NSRect(x: 14, y: 143, width: w - buttonWidth - 38, height: 18)
        reveal.frame = NSRect(x: w - buttonWidth - 14, y: 136, width: buttonWidth, height: 30)
    }

    func render(_ state: SplitDeliveryState) {
        let part = state.draft[audience]
        let report = state.parts[audience] ?? PartReview()
        if !dirty && name.currentEditor() == nil && limit.currentEditor() == nil {
            name.stringValue = part.name
            limit.stringValue = part.limitMB
            compress.state = part.compress ? .on : .off
        }
        for control in [name, limit, compress] { control.isEnabled = !state.busy }
        let status = !part.assigned ? L10n.text("未分配") : report.changed ? L10n.text("待更新") : L10n.text("已是最新")
        title.stringValue = audience.title + "  ·  " + status
        title.textColor = report.issues.isEmpty ? .labelColor : .systemRed
        let bytes = report.changed ? report.estimate : report.lastBytes ?? report.estimate
        func size(_ value: Int64) -> String { ByteCountFormatter.string(fromByteCount: value, countStyle: .file) }
        let amount = report.changed || report.lastBytes == nil ? L10n.text("预计 %@", size(bytes)) : L10n.text("实际 %@", size(bytes))
        let pages = L10n.text("%@ 项 · %@ 页", part.order.count, report.review.pageCount)
        metric.stringValue = pages + "    " + amount + " / " + (report.limit.map(size) ?? L10n.text("不限"))
        metric.toolTip = metric.stringValue
        let ratio = Double(bytes) / Double(max(1, report.limit ?? 1))
        budget.doubleValue = report.limit == nil ? 0 : min(1, ratio)
        metric.textColor = report.limit != nil && ratio > 1 ? .systemOrange : .secondaryLabelColor
        previous = report.lastURL
        if let previous, let last = report.lastBytes, report.changed {
            path.stringValue = L10n.text("实际 %@", size(last)) + "  ·  " + previous.path
        } else {
            path.stringValue = previous?.path ?? L10n.text("尚未导出")
        }
        path.toolTip = report.lastURL?.path
        reveal.isEnabled = previous != nil
        reveal.updateAppearance()
    }

    func controlTextDidChange(_ obj: Notification) {
        dirty = true
        if let field = obj.object as? NSTextField, let editor = field.currentEditor() as? NSTextView,
           editor.hasMarkedText() { return }
        commit()
    }
    func controlTextDidEndEditing(_ obj: Notification) { commit() }

    func commit() {
        guard dirty else { return }
        dirty = false
        send?(.configure(audience, name: name.stringValue, limitMB: limit.stringValue, compress: compress.state == .on))
    }

    @objc private func toggleCompression() { dirty = true; commit() }
    @objc private func showFolder() { if let previous { send?(.reveal(previous)) } }
}

private final class SplitTable: NSTableView {
    var command: ((Int) -> Void)?
    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.contains(.option), event.keyCode == 126 || event.keyCode == 125 {
            command?(event.keyCode == 126 ? -1 : 1)
        } else if event.charactersIgnoringModifiers == " " && event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
            if !event.isARepeat { command?(0) }
        } else { super.keyDown(with: event) }
    }
}

private final class SplitCell: NSTableCellView {
    static let reuseID = NSUserInterfaceItemIdentifier("SplitDeliveryMaterial")
    let assign = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    let restricted = NSButton(checkboxWithTitle: L10n.text("仅限内部"), target: nil, action: nil)
    let attachment = NSButton(checkboxWithTitle: L10n.text("作为附件"), target: nil, action: nil)
    let name = NSTextField(labelWithString: "")
    let detail = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = Self.reuseID
        for view in [assign, restricted, attachment, name, detail] { addSubview(view) }
        name.font = .systemFont(ofSize: 13, weight: .semibold)
        detail.font = .systemFont(ofSize: 11.5)
        name.lineBreakMode = .byTruncatingMiddle
        detail.lineBreakMode = .byTruncatingMiddle
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let w = bounds.width
        assign.frame = NSRect(x: 10, y: 19, width: 18, height: 17)
        restricted.frame = NSRect(x: w - 228, y: 17, width: 118, height: 20)
        attachment.frame = NSRect(x: w - 108, y: 17, width: 106, height: 20)
        name.frame = NSRect(x: 37, y: 28, width: max(0, w - 274), height: 18)
        detail.frame = NSRect(x: 37, y: 9, width: max(0, w - 274), height: 16)
    }
}
