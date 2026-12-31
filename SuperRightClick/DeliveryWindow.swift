import AppKit
import QuartzCore
import UniformTypeIdentifiers

/// 原生 AppKit「交付清单」窗口：延续棱光视觉语言，只发送 DeliveryAction，不持有业务状态。
final class DeliveryWindow: NSObject, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    private let onAction: (DeliveryAction) -> Void
    private let usesChinese = L10n.isChinese
    var needsLanguageRefresh: Bool { !window.isVisible && usesChinese != L10n.isChinese }
    private var state = DeliveryViewState()
    private var summary = ReviewSummary(DeliveryReview())

    private struct ReviewSummary {
        var errors = 0
        var changes = 0
        var hasFiles = false
        let canExport: Bool

        init(_ review: DeliveryReview) {
            canExport = review.canExport
            for row in review.rows {
                if row.error != nil { errors += 1 }
                if row.change != nil { changes += 1 }
                if row.item.url != nil { hasFiles = true }
            }
        }
    }

    private let window: DeliveryHostWindow
    private let rootView = DeliveryAppearanceView()

    // 顶栏
    private let headerIcon = NSImageView()
    private let headerTitle = NSTextField(labelWithString: L10n.text("交付清单"))
    private let headerSubtitle = NSTextField(labelWithString: "")
    private let addFilesButton: PrismButton
    private let addReqButton: PrismButton
    private let checkButton: PrismButton
    private let moreButton: PrismButton
    private let splitButton = PrismButton(title: L10n.text("分件交付…"), style: .neutral)
    private let moreMenu = NSMenu()
    private let resetFilesMenuItem: NSMenuItem
    private let clearMenuItem: NSMenuItem
    private let headerDivider = NSView()

    // 左栏：空态、材料清单表与选中项操作区
    private let emptyCard = DeliveryDropCard()
    private let emptyIcon = NSImageView()
    private let emptyTitle = NSTextField(labelWithString: L10n.text("还没有加入交付材料"))
    private let emptyDetail = NSTextField(wrappingLabelWithString: L10n.text("将 PDF 或图片拖到这里，也可以先新建材料，稍后补件。"))
    private let emptyAddFilesButton: PrismButton
    private let emptyAddReqButton: PrismButton

    private let listContainer = NSView()
    private let tableCard = DeliveryCardView()
    private let listHeaderTitle = NSTextField(labelWithString: L10n.text("材料顺序与核对"))
    private let listDropHint = NSTextField(labelWithString: L10n.text("拖到材料上换件，拖到行间插入"))
    private let listStatusPill = DeliveryPillView()
    private let tableHeaderDivider = NSView()
    private let suggestionBar = NSStackView()
    private let suggestionLabel = NSTextField(wrappingLabelWithString: "")
    private let acceptSuggestionButton = PrismButton(title: L10n.text("确认补件 ↩"), style: .primary)
    private let dismissSuggestionButton = PrismButton(title: L10n.text("忽略"), style: .neutral)
    private let tableScroll = NSScrollView()
    private let tableView = DeliveryTableView()

    private let inspectorCard = DeliveryCardView()
    private let inspectorPlaceholder = NSTextField(labelWithString: L10n.text("点击上方材料以编辑名称、调整顺序或换件"))
    private let inspectorContent = NSStackView()
    private let labelCaption = NSTextField(labelWithString: L10n.text("材料名称"))
    private let labelField = NSTextField(string: "")
    private let requiredCheckbox = NSButton(checkboxWithTitle: L10n.text("必填"), target: nil, action: nil)
    private let includeCheckbox = NSButton(checkboxWithTitle: L10n.text("纳入合并"), target: nil, action: nil)
    private let replaceButton: PrismButton
    private let moveUpButton: NSButton
    private let moveDownButton: NSButton
    private let revealItemButton: PrismButton
    private let removeButton: PrismButton

    // 右栏：导出核对与上次结果
    private let rightScroll = NSScrollView()
    private let rightStack = NSStackView()
    private let exportCard = DeliveryCardView()
    private let exportTitle = NSTextField(labelWithString: L10n.text("提交前检查与导出"))
    private let pagesMetric = DeliveryMetricTile(title: L10n.text("预计页数"))
    private let bytesMetric = DeliveryMetricTile(title: L10n.text("合并源文件合计"))
    private let fileNameCaption = NSTextField(labelWithString: L10n.text("目标文件名"))
    private let fileNameField = NSTextField(string: "")
    private let limitCaption = NSTextField(labelWithString: L10n.text("大小上限 (MB)"))
    private let limitField = NSTextField(string: "")
    private let limitHint = NSTextField(labelWithString: L10n.text("留空表示不限体积"))
    private let compressCheckbox = NSButton(checkboxWithTitle: L10n.text("超限时进一步压缩图片"), target: nil, action: nil)
    private let exportButton: PrismButton
    private let busySpinner = NSProgressIndicator()
    private let exportProgressBar = NSProgressIndicator()
    private let exportPercent = NSTextField(labelWithString: "")
    private let cancelExportButton = PrismButton(title: L10n.text("取消导出"), style: .neutral)
    private let feedbackLabel = NSTextField(wrappingLabelWithString: "")

    private let receiptCard = DeliveryCardView()
    private let receiptHeader = NSTextField(labelWithString: L10n.text("上次导出结果"))
    private let receiptNameLabel = NSTextField(labelWithString: "")
    private let receiptMetaLabel = NSTextField(wrappingLabelWithString: "")
    private let receiptDiffLabel = NSTextField(wrappingLabelWithString: "")
    private let removedItemsLabel = NSTextField(wrappingLabelWithString: "")
    private let revealReceiptButton: PrismButton
    private let undoButton: PrismButton

    // 选区与编辑提交保护
    private var selectedItemID: UUID?
    private var editingLabelItemID: UUID?
    private var labelDirty = false
    private var fileNameDirty = false
    private var limitDirty = false
    private var isUpdatingUI = false
    private var pendingSelectAddedIDs: Set<UUID>?
    private var moveTarget: (id: UUID, index: Int)?

    init(onAction: @escaping (DeliveryAction) -> Void) {
        self.onAction = onAction

        window = DeliveryHostWindow(
            contentRect: NSRect(x: 0, y: 0, width: 940, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )
        addFilesButton = PrismButton(title: L10n.text("添加文件…"), style: .primary)
        addReqButton = PrismButton(title: L10n.text("新建材料"), style: .neutral)
        checkButton = PrismButton(title: L10n.text("重新检查"), style: .neutral)
        moreButton = PrismButton(title: L10n.text("更多 ▾"), style: .neutral)
        resetFilesMenuItem = NSMenuItem(title: L10n.text("清空文件引用"), action: nil, keyEquivalent: "")
        clearMenuItem = NSMenuItem(title: L10n.text("清空清单"), action: nil, keyEquivalent: "")

        emptyAddFilesButton = PrismButton(title: L10n.text("添加文件…"), style: .primary)
        emptyAddReqButton = PrismButton(title: L10n.text("新建空白材料"), style: .neutral)

        replaceButton = PrismButton(title: L10n.text("选择文件…"), style: .neutral)
        moveUpButton = Self.makeIconButton(symbol: "chevron.up", label: L10n.text("上移"), tip: L10n.text("上移（⌥↑）"))
        moveDownButton = Self.makeIconButton(symbol: "chevron.down", label: L10n.text("下移"), tip: L10n.text("下移（⌥↓）"))
        revealItemButton = PrismButton(title: L10n.text("定位"), style: .neutral)
        removeButton = PrismButton(title: L10n.text("移除"), style: .danger)

        exportButton = PrismButton(title: L10n.text("选择目录并导出…"), style: .primary)
        revealReceiptButton = PrismButton(title: L10n.text("在访达中定位"), style: .neutral)
        undoButton = PrismButton(title: L10n.text("撤销"), style: .neutral)

        super.init()

        configureWindow()
        buildLayout()
        wireControls()
        applyTheme()
        render(state)
    }

    /// 主线程更新界面。绝不抢焦点，不打断正在输入的文本框。
    func render(_ nextState: DeliveryViewState) {
        let wasBusy = state.busy
        let previousSuggestion = state.suggestion
        let previousRows = state.review.rows
        let previousIndex = selectedRowIndex
        // 进入忙碌、更新撤销状态或重新打开时往往沿用同一个值快照。
        // 只在两个数组都可读时比较存储，不保存地址。内容改动后按新快照重算。
        let sameRows = previousRows.withUnsafeBufferPointer { old in
            nextState.review.rows.withUnsafeBufferPointer { new in
                old.count == new.count && old.baseAddress == new.baseAddress
            }
        }
        if !sameRows || state.review.pageCount != nextState.review.pageCount {
            summary = ReviewSummary(nextState.review)
        }
        state = nextState

        isUpdatingUI = true
        resolveSelection(previousIndex: previousIndex)
        updateHeader()
        updateListOrEmpty()
        updateSuggestion()
        updateTable(from: previousRows, sameRows: sameRows, previousIndex: previousIndex)
        updateSelectedInspector()
        updateExportPanel()
        updateReceiptPanel()
        applyBusyAndEnabledStates()
        if let suggestion = state.suggestion,
           suggestion.targetID != previousSuggestion?.targetID || suggestion.sourceID != previousSuggestion?.sourceID,
           let index = state.review.rows.firstIndex(where: { $0.item.id == suggestion.targetID }) {
            // 只滚动到新建议，保留选区和正在编辑的材料。
            rootView.layoutSubtreeIfNeeded()
            revealRow(index)
        }
        isUpdatingUI = false

        // 外部 busy 结束（如从访达直接追加新件完成）后，自动提交此前因禁用输入而挂起的编辑内容。
        if wasBusy, !state.busy {
            commitDetachedDirtyEdits()
            continueMove(previousIndex: previousIndex)
        }
    }

    /// 仅在用户主动触发时展示或重新唤起已关闭的窗口。
    func show() {
        if !window.isVisible {
            window.center()
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: - 窗口与布局

    private func configureWindow() {
        window.title = L10n.text("交付清单")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.tabbingMode = .disallowed
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 820, height: 540)
        window.delegate = self
        window.contentView = rootView
        rootView.onAppearanceChange = { [weak self] in
            self?.applyTheme()
        }
    }

    private func buildLayout() {
        let header = buildHeaderBar()
        headerDivider.wantsLayer = true
        headerDivider.translatesAutoresizingMaskIntoConstraints = false

        let leftCol = buildLeftColumn()
        let rightCol = buildRightColumn()

        let body = NSView()
        body.translatesAutoresizingMaskIntoConstraints = false
        body.addSubview(leftCol)
        body.addSubview(rightCol)

        rootView.addSubview(header)
        rootView.addSubview(headerDivider)
        rootView.addSubview(body)

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: rootView.topAnchor),
            header.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: 54),

            headerDivider.topAnchor.constraint(equalTo: header.bottomAnchor),
            headerDivider.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            headerDivider.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
            headerDivider.heightAnchor.constraint(equalToConstant: 1),

            body.topAnchor.constraint(equalTo: headerDivider.bottomAnchor, constant: 14),
            body.bottomAnchor.constraint(equalTo: rootView.bottomAnchor, constant: -14),
            body.leadingAnchor.constraint(equalTo: rootView.leadingAnchor, constant: 16),
            body.trailingAnchor.constraint(equalTo: rootView.trailingAnchor, constant: -16),

            leftCol.topAnchor.constraint(equalTo: body.topAnchor),
            leftCol.bottomAnchor.constraint(equalTo: body.bottomAnchor),
            leftCol.leadingAnchor.constraint(equalTo: body.leadingAnchor),

            rightCol.topAnchor.constraint(equalTo: body.topAnchor),
            rightCol.bottomAnchor.constraint(equalTo: body.bottomAnchor),
            rightCol.leadingAnchor.constraint(equalTo: leftCol.trailingAnchor, constant: 14),
            rightCol.trailingAnchor.constraint(equalTo: body.trailingAnchor),
            rightCol.widthAnchor.constraint(equalToConstant: 304),
        ])
    }

    private func buildHeaderBar() -> NSView {
        let bar = NSView()
        bar.translatesAutoresizingMaskIntoConstraints = false

        headerIcon.translatesAutoresizingMaskIntoConstraints = false
        headerIcon.widthAnchor.constraint(equalToConstant: 22).isActive = true
        headerIcon.heightAnchor.constraint(equalToConstant: 22).isActive = true

        headerTitle.font = .systemFont(ofSize: 15, weight: .semibold)
        headerTitle.lineBreakMode = .byTruncatingTail
        headerTitle.setContentCompressionResistancePriority(.required, for: .horizontal)

        headerSubtitle.font = .systemFont(ofSize: 12)
        headerSubtitle.lineBreakMode = .byTruncatingTail
        headerSubtitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let titleCol = NSStackView(views: [headerTitle, headerSubtitle])
        titleCol.orientation = .vertical
        titleCol.alignment = .leading
        titleCol.spacing = 1
        titleCol.translatesAutoresizingMaskIntoConstraints = false

        moreButton.toolTip = L10n.text("清空文件引用或清空清单")
        let actions = NSStackView(views: [addFilesButton, addReqButton, checkButton, splitButton, moreButton])
        actions.orientation = .horizontal
        actions.alignment = .centerY
        actions.spacing = 7
        actions.translatesAutoresizingMaskIntoConstraints = false
        for button in [addFilesButton, addReqButton, checkButton, splitButton, moreButton] {
            button.setContentHuggingPriority(.required, for: .horizontal)
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
        }

        bar.addSubview(headerIcon)
        bar.addSubview(titleCol)
        bar.addSubview(actions)

        NSLayoutConstraint.activate([
            headerIcon.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 78),
            headerIcon.centerYAnchor.constraint(equalTo: bar.centerYAnchor),

            titleCol.leadingAnchor.constraint(equalTo: headerIcon.trailingAnchor, constant: 10),
            titleCol.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            titleCol.trailingAnchor.constraint(lessThanOrEqualTo: actions.leadingAnchor, constant: -12),

            actions.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -16),
            actions.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
        ])
        return bar
    }

    private func buildLeftColumn() -> NSView {
        let host = NSView()
        host.translatesAutoresizingMaskIntoConstraints = false

        buildEmptyStateCard()
        buildListAndInspector()

        host.addSubview(emptyCard)
        host.addSubview(listContainer)

        NSLayoutConstraint.activate([
            emptyCard.topAnchor.constraint(equalTo: host.topAnchor),
            emptyCard.bottomAnchor.constraint(equalTo: host.bottomAnchor),
            emptyCard.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            emptyCard.trailingAnchor.constraint(equalTo: host.trailingAnchor),

            listContainer.topAnchor.constraint(equalTo: host.topAnchor),
            listContainer.bottomAnchor.constraint(equalTo: host.bottomAnchor),
            listContainer.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            listContainer.trailingAnchor.constraint(equalTo: host.trailingAnchor),
        ])
        return host
    }

    private func buildEmptyStateCard() {
        emptyCard.translatesAutoresizingMaskIntoConstraints = false
        emptyCard.registerForDraggedTypes([.fileURL])
        emptyCard.onFileDrag = { [weak self] info, perform in
            guard let self, self.state.review.rows.isEmpty else { return false }
            return self.handleFileDrag(info, row: 0, operation: .above, perform: perform)
        }

        emptyIcon.translatesAutoresizingMaskIntoConstraints = false
        emptyIcon.widthAnchor.constraint(equalToConstant: 40).isActive = true
        emptyIcon.heightAnchor.constraint(equalToConstant: 40).isActive = true

        emptyTitle.font = .systemFont(ofSize: 16, weight: .semibold)
        emptyTitle.alignment = .center

        emptyDetail.font = .systemFont(ofSize: 12.5)
        emptyDetail.alignment = .center
        emptyDetail.maximumNumberOfLines = 3
        emptyDetail.preferredMaxLayoutWidth = 360

        let buttons = NSStackView(views: [emptyAddFilesButton, emptyAddReqButton])
        buttons.orientation = .horizontal
        buttons.spacing = 10

        let stack = NSStackView(views: [emptyIcon, emptyTitle, emptyDetail, buttons])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 10
        stack.setCustomSpacing(16, after: emptyDetail)
        stack.translatesAutoresizingMaskIntoConstraints = false

        emptyCard.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: emptyCard.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: emptyCard.centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: emptyCard.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: emptyCard.trailingAnchor, constant: -24),
        ])
    }

    private func buildListAndInspector() {
        listContainer.translatesAutoresizingMaskIntoConstraints = false
        tableCard.translatesAutoresizingMaskIntoConstraints = false
        inspectorCard.translatesAutoresizingMaskIntoConstraints = false

        // 列表头
        let headerRow = NSView()
        headerRow.translatesAutoresizingMaskIntoConstraints = false
        listHeaderTitle.font = .systemFont(ofSize: 12.5, weight: .semibold)
        listHeaderTitle.translatesAutoresizingMaskIntoConstraints = false
        listDropHint.font = .systemFont(ofSize: 11)
        listDropHint.lineBreakMode = .byTruncatingTail
        listDropHint.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        listDropHint.toolTip = listDropHint.stringValue
        listDropHint.translatesAutoresizingMaskIntoConstraints = false
        listStatusPill.translatesAutoresizingMaskIntoConstraints = false
        headerRow.addSubview(listHeaderTitle)
        headerRow.addSubview(listDropHint)
        headerRow.addSubview(listStatusPill)

        tableHeaderDivider.wantsLayer = true
        tableHeaderDivider.translatesAutoresizingMaskIntoConstraints = false

        // 表格
        let column = NSTableColumn(identifier: DeliveryRowCellView.columnID)
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.backgroundColor = .clear
        tableView.usesAutomaticRowHeights = true
        tableView.rowHeight = 50
        tableView.intercellSpacing = NSSize(width: 0, height: 4)
        tableView.selectionHighlightStyle = .regular
        tableView.allowsEmptySelection = false
        tableView.allowsMultipleSelection = false
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.dataSource = self
        tableView.delegate = self
        tableView.registerForDraggedTypes([.fileURL])
        tableView.onMoveOffset = { [weak self] offset in
            self?.handleMoveOffset(offset)
        }

        tableScroll.documentView = tableView
        tableScroll.hasVerticalScroller = true
        tableScroll.autohidesScrollers = true
        tableScroll.drawsBackground = false
        tableScroll.translatesAutoresizingMaskIntoConstraints = false

        suggestionBar.orientation = .horizontal
        suggestionBar.alignment = .centerY
        suggestionBar.spacing = 6
        suggestionBar.edgeInsets = NSEdgeInsets(top: 7, left: 10, bottom: 7, right: 7)
        suggestionBar.wantsLayer = true
        suggestionBar.layer?.cornerRadius = 9
        suggestionLabel.font = .systemFont(ofSize: 12, weight: .medium)
        suggestionLabel.maximumNumberOfLines = 3
        suggestionLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        suggestionLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        suggestionBar.addArrangedSubview(suggestionLabel)
        for button in [dismissSuggestionButton, acceptSuggestionButton] {
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
            button.setContentHuggingPriority(.required, for: .horizontal)
            suggestionBar.addArrangedSubview(button)
        }
        let listBody = NSStackView(views: [suggestionBar, tableScroll])
        listBody.orientation = .vertical
        listBody.alignment = .leading
        listBody.spacing = 4
        listBody.translatesAutoresizingMaskIntoConstraints = false

        tableCard.addSubview(headerRow)
        tableCard.addSubview(tableHeaderDivider)
        tableCard.addSubview(listBody)

        NSLayoutConstraint.activate([
            headerRow.topAnchor.constraint(equalTo: tableCard.topAnchor),
            headerRow.leadingAnchor.constraint(equalTo: tableCard.leadingAnchor),
            headerRow.trailingAnchor.constraint(equalTo: tableCard.trailingAnchor),
            headerRow.heightAnchor.constraint(equalToConstant: 36),

            listHeaderTitle.leadingAnchor.constraint(equalTo: headerRow.leadingAnchor, constant: 12),
            listHeaderTitle.centerYAnchor.constraint(equalTo: headerRow.centerYAnchor),
            listDropHint.leadingAnchor.constraint(equalTo: listHeaderTitle.trailingAnchor, constant: 10),
            listDropHint.centerYAnchor.constraint(equalTo: headerRow.centerYAnchor),
            listDropHint.trailingAnchor.constraint(lessThanOrEqualTo: listStatusPill.leadingAnchor, constant: -8),
            listStatusPill.trailingAnchor.constraint(equalTo: headerRow.trailingAnchor, constant: -12),
            listStatusPill.centerYAnchor.constraint(equalTo: headerRow.centerYAnchor),

            tableHeaderDivider.topAnchor.constraint(equalTo: headerRow.bottomAnchor),
            tableHeaderDivider.leadingAnchor.constraint(equalTo: tableCard.leadingAnchor),
            tableHeaderDivider.trailingAnchor.constraint(equalTo: tableCard.trailingAnchor),
            tableHeaderDivider.heightAnchor.constraint(equalToConstant: 1),

            listBody.topAnchor.constraint(equalTo: tableHeaderDivider.bottomAnchor, constant: 4),
            listBody.bottomAnchor.constraint(equalTo: tableCard.bottomAnchor, constant: -6),
            listBody.leadingAnchor.constraint(equalTo: tableCard.leadingAnchor, constant: 6),
            listBody.trailingAnchor.constraint(equalTo: tableCard.trailingAnchor, constant: -6),
            suggestionBar.widthAnchor.constraint(equalTo: listBody.widthAnchor),
            tableScroll.widthAnchor.constraint(equalTo: listBody.widthAnchor),
        ])

        // 选中项编辑与操作区
        inspectorPlaceholder.font = .systemFont(ofSize: 12)
        inspectorPlaceholder.alignment = .center
        inspectorPlaceholder.translatesAutoresizingMaskIntoConstraints = false

        labelCaption.font = .systemFont(ofSize: 12, weight: .medium)
        labelCaption.setContentHuggingPriority(.required, for: .horizontal)
        configureInputField(labelField, placeholder: L10n.text("输入材料名称"))
        labelField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        includeCheckbox.toolTip = L10n.text("取消勾选后只保留原件，不合入导出 PDF")
        for box in [requiredCheckbox, includeCheckbox] {
            box.font = .systemFont(ofSize: 12)
            box.setContentHuggingPriority(.required, for: .horizontal)
        }

        let editRow = NSStackView(views: [labelCaption, labelField, requiredCheckbox, includeCheckbox])
        editRow.orientation = .horizontal
        editRow.alignment = .centerY
        editRow.spacing = 10

        revealItemButton.toolTip = L10n.text("在访达中定位原件")
        for button in [replaceButton, revealItemButton, removeButton] {
            button.setContentHuggingPriority(.required, for: .horizontal)
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
        }

        let moveGroup = NSStackView(views: [moveUpButton, moveDownButton])
        moveGroup.orientation = .horizontal
        moveGroup.spacing = 4

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let actionRow = NSStackView(views: [replaceButton, moveGroup, revealItemButton, spacer, removeButton])
        actionRow.orientation = .horizontal
        actionRow.alignment = .centerY
        actionRow.spacing = 7

        inspectorContent.orientation = .vertical
        inspectorContent.alignment = .leading
        inspectorContent.spacing = 9
        inspectorContent.addArrangedSubview(editRow)
        inspectorContent.addArrangedSubview(actionRow)
        inspectorContent.translatesAutoresizingMaskIntoConstraints = false

        inspectorCard.addSubview(inspectorPlaceholder)
        inspectorCard.addSubview(inspectorContent)

        NSLayoutConstraint.activate([
            editRow.widthAnchor.constraint(equalTo: inspectorContent.widthAnchor),
            actionRow.widthAnchor.constraint(equalTo: inspectorContent.widthAnchor),

            inspectorContent.topAnchor.constraint(equalTo: inspectorCard.topAnchor, constant: 11),
            inspectorContent.bottomAnchor.constraint(equalTo: inspectorCard.bottomAnchor, constant: -11),
            inspectorContent.leadingAnchor.constraint(equalTo: inspectorCard.leadingAnchor, constant: 12),
            inspectorContent.trailingAnchor.constraint(equalTo: inspectorCard.trailingAnchor, constant: -12),

            inspectorPlaceholder.centerXAnchor.constraint(equalTo: inspectorCard.centerXAnchor),
            inspectorPlaceholder.centerYAnchor.constraint(equalTo: inspectorCard.centerYAnchor),
        ])

        listContainer.addSubview(tableCard)
        listContainer.addSubview(inspectorCard)

        NSLayoutConstraint.activate([
            tableCard.topAnchor.constraint(equalTo: listContainer.topAnchor),
            tableCard.leadingAnchor.constraint(equalTo: listContainer.leadingAnchor),
            tableCard.trailingAnchor.constraint(equalTo: listContainer.trailingAnchor),

            inspectorCard.topAnchor.constraint(equalTo: tableCard.bottomAnchor, constant: 10),
            inspectorCard.bottomAnchor.constraint(equalTo: listContainer.bottomAnchor),
            inspectorCard.leadingAnchor.constraint(equalTo: listContainer.leadingAnchor),
            inspectorCard.trailingAnchor.constraint(equalTo: listContainer.trailingAnchor),
        ])
    }

    private func buildRightColumn() -> NSView {
        rightScroll.hasVerticalScroller = true
        rightScroll.autohidesScrollers = true
        rightScroll.drawsBackground = false
        rightScroll.translatesAutoresizingMaskIntoConstraints = false

        let docView = FlippedView()
        docView.translatesAutoresizingMaskIntoConstraints = false
        rightScroll.documentView = docView

        rightStack.orientation = .vertical
        rightStack.alignment = .leading
        rightStack.spacing = 12
        rightStack.translatesAutoresizingMaskIntoConstraints = false
        docView.addSubview(rightStack)

        buildExportCard()
        buildReceiptCard()

        rightStack.addArrangedSubview(exportCard)
        rightStack.addArrangedSubview(receiptCard)

        NSLayoutConstraint.activate([
            docView.widthAnchor.constraint(equalTo: rightScroll.contentView.widthAnchor),
            rightStack.topAnchor.constraint(equalTo: docView.topAnchor),
            rightStack.bottomAnchor.constraint(equalTo: docView.bottomAnchor),
            rightStack.leadingAnchor.constraint(equalTo: docView.leadingAnchor),
            rightStack.trailingAnchor.constraint(equalTo: docView.trailingAnchor),
            exportCard.widthAnchor.constraint(equalTo: rightStack.widthAnchor),
            receiptCard.widthAnchor.constraint(equalTo: rightStack.widthAnchor),
        ])
        return rightScroll
    }

    private func buildExportCard() {
        exportTitle.font = .systemFont(ofSize: 13.5, weight: .semibold)

        let metricsRow = NSStackView(views: [pagesMetric, bytesMetric])
        metricsRow.orientation = .horizontal
        metricsRow.distribution = .fillEqually
        metricsRow.spacing = 8

        fileNameCaption.font = .systemFont(ofSize: 12, weight: .medium)
        configureInputField(fileNameField, placeholder: L10n.text("交付材料.pdf"))

        limitCaption.font = .systemFont(ofSize: 12, weight: .medium)
        configureInputField(limitField, placeholder: L10n.text("不限"))
        limitField.widthAnchor.constraint(equalToConstant: 86).isActive = true
        limitHint.font = .systemFont(ofSize: 11.5)
        let limitRow = NSStackView(views: [limitField, limitHint])
        limitRow.orientation = .horizontal
        limitRow.alignment = .centerY
        limitRow.spacing = 8

        compressCheckbox.font = .systemFont(ofSize: 12.5)

        busySpinner.style = .spinning
        busySpinner.controlSize = .small
        busySpinner.isDisplayedWhenStopped = false
        busySpinner.isHidden = true
        busySpinner.translatesAutoresizingMaskIntoConstraints = false

        exportProgressBar.style = .bar
        exportProgressBar.isIndeterminate = false
        exportProgressBar.minValue = 0
        exportProgressBar.maxValue = 1
        exportProgressBar.setContentHuggingPriority(.init(1), for: .horizontal)
        exportPercent.font = PrismStyle.roundedFont(size: 12, weight: .medium)
        exportPercent.setContentHuggingPriority(.required, for: .horizontal)
        cancelExportButton.setContentHuggingPriority(.required, for: .horizontal)

        let exportRow = NSStackView(views: [exportButton, busySpinner, exportProgressBar, exportPercent, cancelExportButton])
        exportRow.orientation = .horizontal
        exportRow.alignment = .centerY
        exportRow.spacing = 8
        exportButton.setContentHuggingPriority(.init(1), for: .horizontal)

        feedbackLabel.font = .systemFont(ofSize: 12)
        feedbackLabel.maximumNumberOfLines = 4
        feedbackLabel.preferredMaxLayoutWidth = 272
        feedbackLabel.isHidden = true

        let stack = NSStackView(views: [
            exportTitle,
            metricsRow,
            fileNameCaption,
            fileNameField,
            limitCaption,
            limitRow,
            compressCheckbox,
            exportRow,
            feedbackLabel,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.setCustomSpacing(10, after: exportTitle)
        stack.setCustomSpacing(12, after: metricsRow)
        stack.setCustomSpacing(10, after: fileNameField)
        stack.setCustomSpacing(10, after: limitRow)
        stack.setCustomSpacing(12, after: compressCheckbox)
        stack.setCustomSpacing(10, after: exportRow)
        stack.translatesAutoresizingMaskIntoConstraints = false

        exportCard.addSubview(stack)
        NSLayoutConstraint.activate([
            metricsRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            fileNameField.widthAnchor.constraint(equalTo: stack.widthAnchor),
            exportRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            feedbackLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            stack.topAnchor.constraint(equalTo: exportCard.topAnchor, constant: 13),
            stack.bottomAnchor.constraint(equalTo: exportCard.bottomAnchor, constant: -13),
            stack.leadingAnchor.constraint(equalTo: exportCard.leadingAnchor, constant: 13),
            stack.trailingAnchor.constraint(equalTo: exportCard.trailingAnchor, constant: -13),
        ])
    }

    private func buildReceiptCard() {
        receiptHeader.font = .systemFont(ofSize: 13, weight: .semibold)
        receiptNameLabel.font = .systemFont(ofSize: 12.5, weight: .semibold)
        receiptNameLabel.lineBreakMode = .byTruncatingMiddle
        receiptMetaLabel.font = .systemFont(ofSize: 11.5)
        receiptMetaLabel.maximumNumberOfLines = 2
        receiptMetaLabel.preferredMaxLayoutWidth = 272

        receiptDiffLabel.font = .systemFont(ofSize: 11.5, weight: .medium)
        receiptDiffLabel.maximumNumberOfLines = 2
        receiptDiffLabel.preferredMaxLayoutWidth = 272
        removedItemsLabel.font = .systemFont(ofSize: 11.5)
        removedItemsLabel.preferredMaxLayoutWidth = 272

        let buttons = NSStackView(views: [revealReceiptButton, undoButton])
        buttons.orientation = .horizontal
        buttons.spacing = 8

        let stack = NSStackView(views: [receiptHeader, receiptNameLabel, receiptMetaLabel, receiptDiffLabel, buttons, removedItemsLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.setCustomSpacing(10, after: receiptDiffLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false

        receiptCard.addSubview(stack)
        NSLayoutConstraint.activate([
            receiptNameLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            receiptMetaLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            receiptDiffLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            removedItemsLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            stack.topAnchor.constraint(equalTo: receiptCard.topAnchor, constant: 13),
            stack.bottomAnchor.constraint(equalTo: receiptCard.bottomAnchor, constant: -13),
            stack.leadingAnchor.constraint(equalTo: receiptCard.leadingAnchor, constant: 13),
            stack.trailingAnchor.constraint(equalTo: receiptCard.trailingAnchor, constant: -13),
        ])
    }

    private func configureInputField(_ field: NSTextField, placeholder: String) {
        field.placeholderString = placeholder
        field.font = .systemFont(ofSize: 12.5)
        field.isBordered = true
        field.isBezeled = true
        field.bezelStyle = .roundedBezel
        field.lineBreakMode = .byTruncatingTail
        field.usesSingleLineMode = true
        field.delegate = self
        field.translatesAutoresizingMaskIntoConstraints = false
        field.heightAnchor.constraint(equalToConstant: 26).isActive = true
    }

    private func wireControls() {
        addFilesButton.target = self
        addFilesButton.action = #selector(addFilesTapped)
        emptyAddFilesButton.target = self
        emptyAddFilesButton.action = #selector(addFilesTapped)

        addReqButton.target = self
        addReqButton.action = #selector(addRequirementTapped)
        emptyAddReqButton.target = self
        emptyAddReqButton.action = #selector(addRequirementTapped)

        checkButton.target = self
        checkButton.action = #selector(checkTapped)
        splitButton.target = self
        splitButton.action = #selector(splitTapped)

        moreButton.target = self
        moreButton.action = #selector(showMoreMenuTapped)
        resetFilesMenuItem.target = self
        resetFilesMenuItem.action = #selector(resetFilesTapped)
        clearMenuItem.target = self
        clearMenuItem.action = #selector(clearTapped)
        moreMenu.autoenablesItems = false
        moreMenu.addItem(resetFilesMenuItem)
        moreMenu.addItem(clearMenuItem)

        acceptSuggestionButton.target = self
        acceptSuggestionButton.action = #selector(acceptSuggestionTapped)
        dismissSuggestionButton.target = self
        dismissSuggestionButton.action = #selector(dismissSuggestionTapped)
        window.onConfirmSuggestion = { [weak self] in
            guard let self, !self.state.busy, self.state.suggestion != nil else { return false }
            self.acceptSuggestionTapped()
            return true
        }

        requiredCheckbox.target = self
        requiredCheckbox.action = #selector(requiredToggled)
        includeCheckbox.target = self
        includeCheckbox.action = #selector(includeToggled)

        replaceButton.target = self
        replaceButton.action = #selector(replaceTapped)
        moveUpButton.target = self
        moveUpButton.action = #selector(moveUpTapped)
        moveDownButton.target = self
        moveDownButton.action = #selector(moveDownTapped)
        revealItemButton.target = self
        revealItemButton.action = #selector(revealItemTapped)
        removeButton.target = self
        removeButton.action = #selector(removeTapped)

        compressCheckbox.target = self
        compressCheckbox.action = #selector(compressToggled)
        exportButton.target = self
        exportButton.action = #selector(exportTapped)
        cancelExportButton.target = self
        cancelExportButton.action = #selector(cancelExportTapped)
        revealReceiptButton.target = self
        revealReceiptButton.action = #selector(revealReceiptTapped)
        undoButton.target = self
        undoButton.action = #selector(undoTapped)
    }

    // MARK: - 渲染与状态同步

    private func resolveSelection(previousIndex: Int?) {
        let rows = state.review.rows
        // 开始检查时仍是旧清单，等结果返回后再找新加入的材料。
        if !state.busy, let pending = pendingSelectAddedIDs {
            pendingSelectAddedIDs = nil
            if let added = rows.last(where: { !pending.contains($0.item.id) }) {
                selectedItemID = added.item.id
                return
            }
        }
        if selectedRowIndex != nil {
            return
        }
        if let previousIndex, !rows.isEmpty {
            selectedItemID = rows[min(previousIndex, rows.count - 1)].item.id
        } else {
            selectedItemID = rows.first?.item.id
        }
        if let editingID = editingLabelItemID, !rows.contains(where: { $0.item.id == editingID }) {
            labelDirty = false
            editingLabelItemID = nil
            if isActivelyEditing(labelField) {
                window.makeFirstResponder(nil)
            }
        }
    }

    private func updateHeader() {
        let rows = state.review.rows
        if rows.isEmpty {
            headerSubtitle.stringValue = L10n.text("跨目录汇集 PDF 与图片，核对后再导出")
        } else {
            headerSubtitle.stringValue = L10n.text("共 %@ 项 · 预计 %@ 页", rows.count, state.review.pageCount)
        }
    }

    private func updateListOrEmpty() {
        let isEmpty = state.review.rows.isEmpty
        emptyCard.isHidden = !isEmpty
        listContainer.isHidden = isEmpty
        guard !isEmpty else { return }

        let dark = PrismStyle.isDark(rootView.effectiveAppearance)
        let errorCount = summary.errors
        if errorCount > state.review.missingCount {
            listStatusPill.configure(text: L10n.text("有 %@ 处错误", errorCount),
                                     foreground: PrismStyle.warn(dark: dark),
                                     background: PrismStyle.warn(dark: dark).withAlphaComponent(dark ? 0.20 : 0.12))
        } else if state.review.missingCount > 0 {
            listStatusPill.configure(text: L10n.text("缺 %@ 项", state.review.missingCount),
                                     foreground: PrismStyle.amber(dark: dark),
                                     background: PrismStyle.amber(dark: dark).withAlphaComponent(dark ? 0.20 : 0.12))
        } else if summary.canExport {
            listStatusPill.configure(text: L10n.text("材料齐全"),
                                     foreground: PrismStyle.green(dark: dark),
                                     background: PrismStyle.green(dark: dark).withAlphaComponent(dark ? 0.20 : 0.12))
        } else {
            listStatusPill.configure(text: L10n.text("等待补齐"),
                                     foreground: PrismStyle.muted(dark: dark),
                                     background: PrismStyle.wash(dark: dark))
        }
    }

    private func updateSuggestion() {
        suggestionBar.isHidden = state.suggestion == nil
        guard let suggestion = state.suggestion else { return }
        // 两个长名称都保留开头和结尾，完整名称供悬停和辅助功能读取。
        func preview(_ name: String) -> String {
            guard name.count > 22 else { return name }
            return "\(name.prefix(11))…\(name.suffix(10))"
        }
        let fullText = L10n.text("用「%@」补齐「%@」", suggestion.fileName, suggestion.label)
        suggestionLabel.stringValue = L10n.text("用「%@」补齐「%@」", preview(suggestion.fileName), preview(suggestion.label))
        suggestionLabel.toolTip = fullText
        suggestionLabel.setAccessibilityLabel(fullText)
        for button in [acceptSuggestionButton, dismissSuggestionButton] {
            button.isEnabled = !state.busy
            button.updateAppearance()
        }
    }

    private func updateTable(from previous: [DeliveryRow], sameRows: Bool, previousIndex: Int?) {
        let rows = state.review.rows
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            if previous.isEmpty || rows.isEmpty {
                if previous.count != rows.count { tableView.reloadData() }
            } else {
                if !sameRows && !rows.elementsEqual(previous, by: { $0.item.id == $1.item.id }) {
                    updateRowOrder(from: previous.map(\.item.id), to: rows.map(\.item.id))
                }
                refreshVisibleRows(previous: previous)
            }

            guard let index = selectedRowIndex else { return }
            let previousID = previousIndex.map { previous[$0].item.id }
            let needsSelection = tableView.selectedRow != index
            if needsSelection {
                tableView.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            }
            if needsSelection || previousIndex != index || previousID != selectedItemID {
                revealRow(index)
            }
        }
    }

    private func revealRow(_ index: Int) {
        tableView.scrollRowToVisible(index)
        // 远处的行先按估计高度滚动。完成布局后，按实际行高校正被裁切的边缘。
        tableView.layoutSubtreeIfNeeded()
        if !tableView.visibleRect.contains(tableView.rect(ofRow: index)) {
            tableView.scrollRowToVisible(index)
        }
    }

    private func updateRowOrder(from oldIDs: [UUID], to newIDs: [UUID]) {
        var removed = IndexSet()
        var inserted = IndexSet()
        for change in newIDs.difference(from: oldIDs) {
            switch change {
            case .remove(let index, _, _): removed.insert(index)
            case .insert(let index, _, _): inserted.insert(index)
            }
        }
        if removed.count == oldIDs.count {
            tableView.reloadData()
            return
        }
        if removed.count == 1, inserted.count == 1,
           let from = removed.first, let to = inserted.first, oldIDs[from] == newIDs[to] {
            tableView.moveRow(at: from, to: to)
            return
        }
        tableView.beginUpdates()
        if !removed.isEmpty { tableView.removeRows(at: removed, withAnimation: []) }
        if !inserted.isEmpty { tableView.insertRows(at: inserted, withAnimation: []) }
        tableView.endUpdates()
    }

    // 移动后的行会沿用原视图，序号、页码和核对提示都可能改变。离屏行在复用时读取最新数据。
    private func refreshVisibleRows(previous: [DeliveryRow] = []) {
        let rows = state.review.rows
        let dark = PrismStyle.isDark(rootView.effectiveAppearance)
        tableView.enumerateAvailableRowViews { rowView, index in
            guard rows.indices.contains(index),
                  let cell = rowView.view(atColumn: 0) as? DeliveryRowCellView else { return }
            let suggested = state.suggestion?.targetID == rows[index].item.id
            if previous.indices.contains(index), cell.suggested == suggested,
               DeliveryRowCellView.sameContent(previous[index], rows[index]) {
                return
            }
            cell.configure(row: rows[index], index: index, dark: dark, suggested: suggested)
        }
    }

    private func updateSelectedInspector() {
        guard let row = selectedRow else {
            inspectorPlaceholder.isHidden = false
            inspectorContent.isHidden = true
            editingLabelItemID = nil
            labelDirty = false
            return
        }
        inspectorPlaceholder.isHidden = true
        inspectorContent.isHidden = false

        let keepDraftLabel = editingLabelItemID == row.item.id && (labelDirty || isActivelyEditing(labelField))
        if !keepDraftLabel {
            editingLabelItemID = row.item.id
            labelDirty = false
            if labelField.stringValue != row.item.label {
                labelField.stringValue = row.item.label
            }
        }

        requiredCheckbox.state = row.item.required ? .on : .off
        includeCheckbox.state = row.item.included ? .on : .off
        replaceButton.title = row.item.url == nil ? L10n.text("选择文件…") : L10n.text("换件…")
    }

    private static func pagesText(_ count: Int) -> String {
        count == 1 ? L10n.text("1 页") : L10n.text("%@ 页", count)
    }

    /// 导出进度不会改变清单内容或选区，避免逐帧重新比较整张表。
    func updateExportProgress(_ progress: Double) {
        let fraction = min(max(progress, 0), 1)
        state.exportProgress = fraction
        exportProgressBar.doubleValue = fraction
        exportPercent.stringValue = "\(Int((fraction * 100).rounded()))%"
    }

    private func updateExportPanel() {
        pagesMetric.setValue(Self.pagesText(state.review.pageCount))
        let bytesText = state.review.totalBytes > 0
            ? ByteCountFormatter.string(fromByteCount: state.review.totalBytes, countStyle: .file)
            : "0 KB"
        bytesMetric.setValue(bytesText)

        if !fileNameDirty, !isActivelyEditing(fileNameField), fileNameField.stringValue != state.fileName {
            fileNameField.stringValue = state.fileName
        }
        if !limitDirty, !isActivelyEditing(limitField), limitField.stringValue != state.limitMB {
            limitField.stringValue = state.limitMB
        }

        compressCheckbox.state = state.compress ? .on : .off
        exportButton.title = state.busy ? L10n.text("正在处理…") : L10n.text("选择目录并导出…")
        exportButton.updateAppearance()

        let exporting = state.exportProgress != nil
        exportButton.isHidden = exporting
        exportProgressBar.isHidden = !exporting
        exportPercent.isHidden = !exporting
        cancelExportButton.isHidden = !exporting
        if let progress = state.exportProgress {
            updateExportProgress(progress)
        } else {
            cancelExportButton.isEnabled = true
        }
        busySpinner.isHidden = !state.busy || exporting
        if !busySpinner.isHidden {
            busySpinner.startAnimation(nil)
        } else {
            busySpinner.stopAnimation(nil)
        }

        let dark = PrismStyle.isDark(rootView.effectiveAppearance)
        let message = state.message.trimmingCharacters(in: .whitespacesAndNewlines)
        feedbackLabel.isHidden = message.isEmpty
        feedbackLabel.stringValue = message
        feedbackLabel.textColor = state.isError ? PrismStyle.warn(dark: dark) : PrismStyle.muted(dark: dark)
    }

    private func updateReceiptPanel() {
        let hasReceipt = state.receipt != nil
        receiptCard.isHidden = !hasReceipt && !state.canUndo
        guard !receiptCard.isHidden else { return }

        if let receipt = state.receipt {
            receiptNameLabel.isHidden = false
            receiptMetaLabel.isHidden = false
            revealReceiptButton.isHidden = false

            receiptNameLabel.stringValue = receipt.url.lastPathComponent
            receiptNameLabel.toolTip = receipt.url.path
            let size = ByteCountFormatter.string(fromByteCount: receipt.bytes, countStyle: .file)
            let mode = receipt.compressed ? L10n.text("已压缩图片") : L10n.text("未额外压缩")
            receiptMetaLabel.stringValue = "\(Self.pagesText(receipt.pageCount)) · \(size) · \(mode)"

            let removed = state.review.removedItems
            let diffCount = summary.changes + removed.count
            receiptDiffLabel.isHidden = diffCount == 0
            if diffCount > 0 {
                receiptDiffLabel.stringValue = L10n.text("当前有 %@ 项换版变动", diffCount)
            }
            removedItemsLabel.isHidden = removed.isEmpty
            removedItemsLabel.stringValue = removed.map { row in
                let name = row.item.label.isEmpty ? L10n.text("未命名") : row.item.label
                let text = L10n.text("已移除「%@」", name)
                guard let range = row.range else { return text }
                let pages = range.count == 1 ? "\(range.lowerBound)" : "\(range.lowerBound)–\(range.upperBound)"
                return text + " · " + L10n.text("原第 %@ 页", pages)
            }.joined(separator: "\n")
            undoButton.title = L10n.text("撤销")
        } else {
            receiptNameLabel.isHidden = true
            receiptMetaLabel.isHidden = true
            receiptDiffLabel.isHidden = true
            removedItemsLabel.isHidden = true
            revealReceiptButton.isHidden = true
            undoButton.title = L10n.text("撤销上次导出")
        }

        undoButton.isHidden = !state.canUndo
    }

    private func applyBusyAndEnabledStates() {
        let busy = state.busy
        let hasRows = !state.review.rows.isEmpty

        addFilesButton.isEnabled = !busy
        addReqButton.isEnabled = !busy
        checkButton.isEnabled = !busy && hasRows
        splitButton.isEnabled = !busy && hasRows
        let canClear = !busy && (hasRows || state.receipt != nil)
        moreButton.isEnabled = canClear
        resetFilesMenuItem.isEnabled = !busy && summary.hasFiles
        clearMenuItem.isEnabled = canClear

        emptyAddFilesButton.isEnabled = !busy
        emptyAddReqButton.isEnabled = !busy

        fileNameField.isEnabled = !busy
        limitField.isEnabled = !busy
        compressCheckbox.isEnabled = !busy
        exportButton.isEnabled = !busy && summary.canExport
        revealReceiptButton.isEnabled = state.receipt != nil
        undoButton.isEnabled = !busy && state.canUndo

        refreshButtons([
            addFilesButton, addReqButton, checkButton, splitButton, moreButton,
            emptyAddFilesButton, emptyAddReqButton,
            exportButton, cancelExportButton, revealReceiptButton, undoButton,
        ])
        applyInspectorEnabledStates()
    }

    // 切换选区只影响当前材料的操作，不需要重新核对整张清单的导出条件。
    private func applyInspectorEnabledStates() {
        let busy = state.busy
        let idx = selectedRowIndex
        let row = idx.map { state.review.rows[$0] }
        labelField.isEnabled = !busy && row != nil
        requiredCheckbox.isEnabled = !busy && row != nil
        includeCheckbox.isEnabled = !busy && row != nil
        replaceButton.isEnabled = !busy && row != nil
        let canUp = !busy && (idx ?? 0) > 0
        let canDown = !busy && idx.map { $0 < state.review.rows.count - 1 } == true
        moveUpButton.isEnabled = canUp
        moveDownButton.isEnabled = canDown
        revealItemButton.isEnabled = row?.item.url != nil
        removeButton.isEnabled = !busy && row != nil

        let dark = PrismStyle.isDark(rootView.effectiveAppearance)
        for iconBtn in [moveUpButton, moveDownButton] {
            iconBtn.contentTintColor = iconBtn.isEnabled ? PrismStyle.ink(dark: dark) : PrismStyle.off(dark: dark).withAlphaComponent(0.45)
            iconBtn.layer?.backgroundColor = PrismStyle.wash(dark: dark).cgColor
            iconBtn.layer?.borderColor = PrismStyle.line(dark: dark).cgColor
        }

        refreshButtons([replaceButton, revealItemButton, removeButton])
    }

    private func refreshButtons(_ buttons: [PrismButton]) {
        for button in buttons {
            button.alphaValue = button.isEnabled ? 1.0 : 0.55
            button.updateAppearance()
        }
    }

    private func applyTheme() {
        let dark = PrismStyle.isDark(rootView.effectiveAppearance)
        headerIcon.image = MenuIconFactory.prismIcon("delivery", size: 22, isDark: dark)
        emptyIcon.image = MenuIconFactory.prismIcon("delivery", size: 40, isDark: dark)

        headerTitle.textColor = PrismStyle.ink(dark: dark)
        headerSubtitle.textColor = PrismStyle.muted(dark: dark)
        headerDivider.layer?.backgroundColor = PrismStyle.line(dark: dark).cgColor
        tableHeaderDivider.layer?.backgroundColor = PrismStyle.line(dark: dark).cgColor

        emptyTitle.textColor = PrismStyle.ink(dark: dark)
        emptyDetail.textColor = PrismStyle.muted(dark: dark)
        listHeaderTitle.textColor = PrismStyle.ink(dark: dark)
        listDropHint.textColor = PrismStyle.muted(dark: dark)
        suggestionBar.layer?.backgroundColor = PrismStyle.mark(dark: dark).cgColor
        suggestionLabel.textColor = PrismStyle.ink(dark: dark)
        inspectorPlaceholder.textColor = PrismStyle.muted(dark: dark)
        labelCaption.textColor = PrismStyle.muted(dark: dark)

        exportTitle.textColor = PrismStyle.ink(dark: dark)
        fileNameCaption.textColor = PrismStyle.muted(dark: dark)
        limitCaption.textColor = PrismStyle.muted(dark: dark)
        limitHint.textColor = PrismStyle.dim(dark: dark)
        exportPercent.textColor = PrismStyle.ink(dark: dark)
        feedbackLabel.textColor = state.isError ? PrismStyle.warn(dark: dark) : PrismStyle.muted(dark: dark)

        receiptHeader.textColor = PrismStyle.ink(dark: dark)
        receiptNameLabel.textColor = PrismStyle.ink(dark: dark)
        receiptMetaLabel.textColor = PrismStyle.muted(dark: dark)
        receiptDiffLabel.textColor = PrismStyle.cyan(dark: dark)
        removedItemsLabel.textColor = PrismStyle.muted(dark: dark)

        for card in [emptyCard, tableCard, inspectorCard, exportCard, receiptCard] {
            card.applyTheme(dark: dark)
        }
        pagesMetric.applyTheme(dark: dark)
        bytesMetric.applyTheme(dark: dark)
        updateListOrEmpty()
        refreshVisibleRows()
        applyBusyAndEnabledStates()
    }

    // MARK: - 选区辅助与编辑提交保护

    private var selectedRowIndex: Int? {
        guard let id = selectedItemID else { return nil }
        let rows = state.review.rows
        let index = tableView.selectedRow
        // 换序、插入或删除后表格可能仍指向旧位置，始终用材料 ID 校验。
        if rows.indices.contains(index), rows[index].item.id == id { return index }
        return rows.firstIndex(where: { $0.item.id == id })
    }

    private var selectedRow: DeliveryRow? {
        selectedRowIndex.map { state.review.rows[$0] }
    }

    private func isActivelyEditing(_ field: NSTextField) -> Bool {
        guard let editor = window.firstResponder as? NSTextView else { return false }
        return editor.delegate as AnyObject? === field
    }

    private func applyLocalRename(id: UUID, label: String) {
        guard let idx = state.review.rows.firstIndex(where: { $0.item.id == id }) else { return }
        state.review.rows[idx].item.label = label
        let previousUpdating = isUpdatingUI
        isUpdatingUI = true
        tableView.reloadData(forRowIndexes: IndexSet(integer: idx), columnIndexes: IndexSet(integer: 0))
        isUpdatingUI = previousUpdating
    }

    private func commitField(_ field: NSTextField) {
        if field === labelField, labelDirty, let id = editingLabelItemID {
            labelDirty = false
            let newText = labelField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let current = state.review.rows.first(where: { $0.item.id == id })?.item.label else { return }
            labelField.stringValue = newText.isEmpty ? current : newText
            if !newText.isEmpty, newText != current {
                applyLocalRename(id: id, label: newText)
                onAction(.rename(id, newText))
            }
        } else if field === fileNameField, fileNameDirty {
            fileNameDirty = false
            let newName = fileNameField.stringValue
            if newName != state.fileName {
                state.fileName = newName
                onAction(.fileName(newName))
            }
        } else if field === limitField, limitDirty {
            limitDirty = false
            let newLimit = limitField.stringValue
            if newLimit != state.limitMB {
                state.limitMB = newLimit
                onAction(.limitMB(newLimit))
            }
        }
    }

    /// 在任何动作、切行或关闭前提交待定输入，避免丢字或改到错误行。
    private func commitPendingEdits(skipLabelFor removedID: UUID? = nil) {
        guard !state.busy else { return }
        if let removedID, removedID == editingLabelItemID { labelDirty = false }
        commitField(labelField)
        commitField(fileNameField)
        commitField(limitField)
    }

    private func commitDetachedDirtyEdits() {
        if labelDirty, !isActivelyEditing(labelField) { commitField(labelField) }
        if fileNameDirty, !isActivelyEditing(fileNameField) { commitField(fileNameField) }
        if limitDirty, !isActivelyEditing(limitField) { commitField(limitField) }
    }

    private func endTextEditingAndCommit(skipLabelFor removedID: UUID? = nil) {
        commitPendingEdits(skipLabelFor: removedID)
        if window.firstResponder is NSTextView {
            window.makeFirstResponder(nil)
        }
    }

    // MARK: - NSTextFieldDelegate & NSWindowDelegate

    func controlTextDidChange(_ obj: Notification) {
        guard !isUpdatingUI, let field = obj.object as? NSTextField else { return }
        if field === labelField {
            labelDirty = true
        } else if field === fileNameField {
            fileNameDirty = true
        } else if field === limitField {
            limitDirty = true
        }
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard !isUpdatingUI, !state.busy, let field = obj.object as? NSTextField else { return }
        commitField(field)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        // 尊重中文输入法候选组合，回车不打断选词。
        if textView.hasMarkedText() { return false }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            if let field = control as? NSTextField { commitField(field) }
            window.makeFirstResponder(nil)
            return true
        }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        moveTarget = nil
        endTextEditingAndCommit()
    }

    // MARK: - NSTableViewDataSource & NSTableViewDelegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        state.review.rows.count
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        DeliveryRowView()
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row rowIndex: Int) -> NSView? {
        guard state.review.rows.indices.contains(rowIndex) else { return nil }
        let cell = (tableView.makeView(withIdentifier: DeliveryRowCellView.reuseID, owner: self) as? DeliveryRowCellView)
            ?? DeliveryRowCellView()
        let dark = PrismStyle.isDark(rootView.effectiveAppearance)
        let row = state.review.rows[rowIndex]
        cell.configure(row: row, index: rowIndex, dark: dark, suggested: row.item.id == state.suggestion?.targetID)
        return cell
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        !state.busy
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isUpdatingUI else { return }
        let nextIndex = tableView.selectedRow
        let nextID: UUID? = state.review.rows.indices.contains(nextIndex) ? state.review.rows[nextIndex].item.id : nil

        // 提交时仍使用 editingLabelItemID，切行后再把编辑框关联到下一份材料。
        selectedItemID = nextID
        commitField(labelField)
        updateSelectedInspector()
        applyInspectorEnabledStates()
    }

    // MARK: - 从外部拖入文件

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
        handleFileDrag(info, row: row, operation: operation, perform: false) ? .copy : []
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation operation: NSTableView.DropOperation) -> Bool {
        handleFileDrag(info, row: row, operation: operation, perform: true)
    }

    private func canDrop(count: Int, row: Int, operation: NSTableView.DropOperation) -> Bool {
        guard !state.busy, count > 0, window.attachedSheet == nil,
              (window.firstResponder as? NSTextView)?.hasMarkedText() != true else {
            return false
        }
        if operation == .on {
            return count == 1 && state.review.rows.indices.contains(row)
        }
        return (0...state.review.rows.count).contains(row)
    }

    private func handleFileDrag(_ info: NSDraggingInfo, row: Int, operation: NSTableView.DropOperation,
                                perform: Bool) -> Bool {
        guard !state.busy, info.draggingSourceOperationMask.contains(.copy),
              let items = info.draggingPasteboard.pasteboardItems,
              canDrop(count: items.count, row: row, operation: operation),
              items.allSatisfy({ $0.types.contains(.fileURL) }) else { return false }
        // 悬停时只核对类型和落点，放下时才取地址，整批保留拖入顺序。
        guard perform else { return true }
        guard let urls = info.draggingPasteboard.readObjects(
            forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]
        ) as? [URL], urls.count == items.count else { return false }
        return acceptFiles(urls, row: row, operation: operation)
    }

    private func acceptFiles(_ urls: [URL], row: Int, operation: NSTableView.DropOperation) -> Bool {
        guard canDrop(count: urls.count, row: row, operation: operation),
              urls.allSatisfy({ $0.isFileURL && !$0.hasDirectoryPath }) else { return false }
        let targetID = operation == .on ? state.review.rows[row].item.id : nil
        endTextEditingAndCommit()
        guard !state.busy else { return false }
        if let targetID {
            guard state.review.rows.contains(where: { $0.item.id == targetID }) else { return false }
            selectedItemID = targetID
            onAction(.replace(targetID, urls[0]))
        } else {
            pendingSelectAddedIDs = Set(state.review.rows.map(\.item.id))
            onAction(.insert(row, urls))
        }
        return true
    }

    // MARK: - 动作响应与文件选择

    @objc private func acceptSuggestionTapped() {
        respondToSuggestion(accept: true)
    }

    @objc private func dismissSuggestionTapped() {
        respondToSuggestion(accept: false)
    }

    private func respondToSuggestion(accept: Bool) {
        guard !state.busy, let suggestion = state.suggestion,
              (window.firstResponder as? NSTextView)?.hasMarkedText() != true else { return }
        endTextEditingAndCommit()
        // 提交材料名可能同步撤掉或切换建议，不能把旧确认套在下一个文件上。
        guard state.suggestion?.targetID == suggestion.targetID, state.suggestion?.sourceID == suggestion.sourceID else { return }
        if accept { selectedItemID = suggestion.targetID }
        onAction(accept ? .acceptSuggestion : .dismissSuggestion)
    }

    @objc private func addFilesTapped() {
        guard !state.busy else { return }
        endTextEditingAndCommit()
        let panel = makeFilePanel(multiple: true)
        panel.message = L10n.text("选择要加入交付清单的 PDF 或图片")
        panel.prompt = L10n.text("加入")
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, !self.state.busy, !panel.urls.isEmpty else { return }
            self.pendingSelectAddedIDs = Set(self.state.review.rows.map(\.item.id))
            self.onAction(.append(panel.urls))
        }
    }

    @objc private func addRequirementTapped() {
        guard !state.busy else { return }
        endTextEditingAndCommit()
        pendingSelectAddedIDs = Set(state.review.rows.map(\.item.id))
        onAction(.addRequirement)
    }

    @objc private func checkTapped() {
        guard !state.busy else { return }
        endTextEditingAndCommit()
        onAction(.check)
    }

    @objc private func splitTapped() {
        guard !state.busy, !state.review.rows.isEmpty else { return }
        endTextEditingAndCommit()
        onAction(.split)
    }

    @objc private func showMoreMenuTapped() {
        guard !state.busy else { return }
        endTextEditingAndCommit()
        let point = NSPoint(x: 0, y: moreButton.bounds.height + 4)
        moreMenu.popUp(positioning: nil, at: point, in: moreButton)
    }

    @objc private func resetFilesTapped() {
        guard !state.busy else { return }
        endTextEditingAndCommit()
        onAction(.resetFiles)
    }

    @objc private func clearTapped() {
        guard !state.busy else { return }
        endTextEditingAndCommit()
        onAction(.clear)
    }

    @objc private func requiredToggled() {
        guard !state.busy, let id = selectedItemID else { return }
        commitPendingEdits()
        onAction(.required(id, requiredCheckbox.state == .on))
    }

    @objc private func includeToggled() {
        guard !state.busy, let id = selectedItemID else { return }
        commitPendingEdits()
        onAction(.include(id, includeCheckbox.state == .on))
    }

    @objc private func replaceTapped() {
        guard !state.busy, let row = selectedRow else { return }
        endTextEditingAndCommit()
        let targetID = row.item.id
        let latestLabel = state.review.rows.first(where: { $0.item.id == targetID })?.item.label ?? row.item.label
        let panel = makeFilePanel(multiple: false)
        if let existing = row.item.url {
            panel.directoryURL = existing.deletingLastPathComponent()
            panel.message = L10n.text("为「%@」选择新版文件", latestLabel)
        } else {
            panel.message = L10n.text("为「%@」选择文件", latestLabel)
        }
        panel.prompt = L10n.text("选择")
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, !self.state.busy, let url = panel.url,
                  self.state.review.rows.contains(where: { $0.item.id == targetID }) else { return }
            self.onAction(.replace(targetID, url))
        }
    }

    @objc private func moveUpTapped() {
        handleMoveOffset(-1)
    }

    @objc private func moveDownTapped() {
        handleMoveOffset(1)
    }

    private static func makeIconButton(symbol: String, label: String, tip: String) -> NSButton {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: label) ?? NSImage()
        let button = NSButton(image: image, target: nil, action: nil)
        button.isBordered = false
        button.wantsLayer = true
        button.layer?.cornerRadius = 8
        button.layer?.cornerCurve = .continuous
        button.layer?.borderWidth = 1
        button.toolTip = tip
        button.setAccessibilityLabel(label)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.widthAnchor.constraint(equalToConstant: 30).isActive = true
        button.heightAnchor.constraint(equalToConstant: 30).isActive = true
        return button
    }

    private func handleMoveOffset(_ offset: Int) {
        // 只在本次换序的后台检查期间合并连按，其他忙碌状态不接受换序。
        if state.busy {
            guard state.exportProgress == nil, let target = moveTarget, target.id == selectedItemID,
                  state.review.rows.indices.contains(target.index + offset) else { return }
            moveTarget = (target.id, target.index + offset)
            return
        }
        guard let idx = selectedRowIndex, let id = selectedItemID else { return }
        let target = idx + offset
        guard state.review.rows.indices.contains(target) else { return }
        commitPendingEdits()
        moveTarget = (id, target)
        onAction(.move(id, offset))
    }

    private func continueMove(previousIndex: Int?) {
        guard let target = moveTarget else { return }
        guard !state.isError, target.id == selectedItemID, let index = selectedRowIndex,
              index != previousIndex, index != target.index, state.review.rows.indices.contains(target.index) else {
            moveTarget = nil
            return
        }
        onAction(.move(target.id, target.index > index ? 1 : -1))
    }

    @objc private func revealItemTapped() {
        guard let url = selectedRow?.item.url else { return }
        commitPendingEdits()
        onAction(.reveal(url))
    }

    @objc private func removeTapped() {
        guard !state.busy, let id = selectedItemID else { return }
        endTextEditingAndCommit(skipLabelFor: id)
        onAction(.remove(id))
    }

    @objc private func compressToggled() {
        guard !state.busy else { return }
        commitPendingEdits()
        let enabled = compressCheckbox.state == .on
        state.compress = enabled
        onAction(.compress(enabled))
    }

    @objc private func exportTapped() {
        guard !state.busy, state.review.canExport else { return }
        endTextEditingAndCommit()
        let plan: DeliveryPlan
        do {
            plan = try DeliveryPlan(state)
        } catch {
            state.message = Problem(error).reason
            state.isError = true
            updateExportPanel()
            return
        }
        let approved = state.review.rows.map(\.item.id)
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        if let dir = state.receipt?.url.deletingLastPathComponent() {
            panel.directoryURL = dir
        }
        panel.message = L10n.text("选择导出「%@」的目标文件夹", plan.fileName)
        panel.prompt = L10n.text("导出到此处")
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, !self.state.busy, self.state.review.canExport, let folder = panel.url else { return }
            guard self.state.review.rows.map(\.item.id) == approved else {
                self.state.message = L10n.text("选择文件夹期间清单有变化，请核对后重新导出")
                self.state.isError = true
                self.updateExportPanel()
                return
            }
            self.onAction(.export(folder))
        }
    }

    @objc private func cancelExportTapped() {
        guard state.exportProgress != nil, cancelExportButton.isEnabled else { return }
        cancelExportButton.isEnabled = false
        cancelExportButton.updateAppearance()
        onAction(.cancelExport)
    }

    @objc private func revealReceiptTapped() {
        guard let url = state.receipt?.url else { return }
        commitPendingEdits()
        onAction(.reveal(url))
    }

    @objc private func undoTapped() {
        guard !state.busy, state.canUndo else { return }
        endTextEditingAndCommit()
        onAction(.undo)
    }

    private func makeFilePanel(multiple: Bool) -> NSOpenPanel {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = multiple
        panel.allowedContentTypes = Self.supportedContentTypes
        return panel
    }

    private static let supportedContentTypes: [UTType] = {
        var types: [UTType] = [.pdf]
        var seen = Set<String>([UTType.pdf.identifier])
        for ext in MediaFileClassifier.readableImageExtensions.sorted() {
            if let type = UTType(filenameExtension: ext), seen.insert(type.identifier).inserted {
                types.append(type)
            }
        }
        return types
    }()
}

// MARK: - 棱光辅助视图

private final class DeliveryHostWindow: NSWindow {
    var onConfirmSuggestion: (() -> Bool)?

    override func sendEvent(_ event: NSEvent) {
        // 编辑器自行处理回车、中文选词；按住回车也只确认一项。
        if event.type == .keyDown, event.keyCode == 36 || event.keyCode == 76,
           !event.isARepeat, event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
           attachedSheet == nil, !(firstResponder is NSTextView), !(firstResponder is NSTextField),
           onConfirmSuggestion?() == true {
            return
        }
        super.sendEvent(event)
    }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

private final class DeliveryAppearanceView: NSView {
    var onAppearanceChange: (() -> Void)?
    private let headerTint = CAGradientLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        headerTint.startPoint = CGPoint(x: 0, y: 0.5)
        headerTint.endPoint = CGPoint(x: 1, y: 0.5)
        layer?.addSublayer(headerTint)
        updateBackdrop()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        headerTint.frame = CGRect(x: 0, y: max(0, bounds.height - 54), width: bounds.width, height: 54)
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBackdrop()
        onAppearanceChange?()
    }

    private func updateBackdrop() {
        let dark = PrismStyle.isDark(effectiveAppearance)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.backgroundColor = (dark ? PrismStyle.hex(0x161E2E) : PrismStyle.hex(0xF3F6FB)).cgColor
        headerTint.colors = [
            PrismStyle.cyan(dark: dark).withAlphaComponent(dark ? 0.14 : 0.08).cgColor,
            NSColor.clear.cgColor,
            NSColor.systemPurple.withAlphaComponent(dark ? 0.14 : 0.07).cgColor,
        ]
        CATransaction.commit()
    }
}

private class DeliveryCardView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 13
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func applyTheme(dark: Bool) {
        layer?.backgroundColor = (dark ? PrismStyle.hex(0x1E293D, alpha: 0.92) : NSColor.white.withAlphaComponent(0.86)).cgColor
        layer?.borderColor = PrismStyle.line(dark: dark).cgColor
    }
}

private final class DeliveryDropCard: DeliveryCardView {
    var onFileDrag: ((NSDraggingInfo, Bool) -> Bool)?

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        draggingUpdated(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let canDrop = onFileDrag?(sender, false) == true
        highlightDrop(canDrop)
        return canDrop ? .copy : []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        highlightDrop(false)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        highlightDrop(false)
        return onFileDrag?(sender, true) == true
    }

    private func highlightDrop(_ active: Bool) {
        let dark = PrismStyle.isDark(effectiveAppearance)
        layer?.borderWidth = active ? 2 : 1
        layer?.borderColor = (active ? PrismStyle.focus(dark: dark) : PrismStyle.line(dark: dark)).cgColor
    }
}

private final class DeliveryPillView: NSView {
    private let label = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.cornerCurve = .continuous

        label.font = .systemFont(ofSize: 10.5, weight: .semibold)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
        ])
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(text: String, foreground: NSColor, background: NSColor) {
        label.stringValue = text
        label.textColor = foreground
        layer?.backgroundColor = background.cgColor
    }
}

private final class DeliveryMetricTile: NSView {
    private let titleLabel: NSTextField
    private let valueLabel = NSTextField(labelWithString: "—")

    init(title: String) {
        titleLabel = NSTextField(labelWithString: title)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1

        titleLabel.font = .systemFont(ofSize: 11)
        valueLabel.font = PrismStyle.roundedFont(size: 14.5, weight: .semibold)
        valueLabel.lineBreakMode = .byTruncatingTail

        let stack = NSStackView(views: [titleLabel, valueLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func setValue(_ text: String) {
        valueLabel.stringValue = text
    }

    func applyTheme(dark: Bool) {
        layer?.backgroundColor = PrismStyle.wash(dark: dark).cgColor
        layer?.borderColor = PrismStyle.line(dark: dark).cgColor
        titleLabel.textColor = PrismStyle.muted(dark: dark)
        valueLabel.textColor = PrismStyle.ink(dark: dark)
    }
}

private final class DeliveryRowView: NSTableRowView {
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }

    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        let dark = PrismStyle.isDark(effectiveAppearance)
        let rect = bounds.insetBy(dx: 2, dy: 1)
        let path = NSBezierPath(roundedRect: rect, xRadius: 9, yRadius: 9)
        PrismStyle.mark(dark: dark).setFill()
        path.fill()
        PrismStyle.focus(dark: dark).withAlphaComponent(dark ? 0.55 : 0.45).setStroke()
        path.lineWidth = 1
        path.stroke()
    }
}

private final class DeliveryTableView: NSTableView {
    var onMoveOffset: ((Int) -> Void)?

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.option), event.keyCode == 126 {
            onMoveOffset?(-1)
            return
        }
        if flags.contains(.option), event.keyCode == 125 {
            onMoveOffset?(1)
            return
        }
        super.keyDown(with: event)
    }
}

private final class DeliveryRowCellView: NSTableCellView {
    static let columnID = NSUserInterfaceItemIdentifier("DeliveryRowColumn")
    static let reuseID = NSUserInterfaceItemIdentifier("DeliveryRowCell")

    private let orderLabel = NSTextField(labelWithString: "")
    private let nameLabel = NSTextField(labelWithString: "")
    private let requiredPill = DeliveryPillView()
    private let statePill = DeliveryPillView()
    private let pagesLabel = NSTextField(labelWithString: "")
    private let fileIcon = NSImageView()
    private let sourceLabel = NSTextField(labelWithString: "")
    private let noticeLabel = NSTextField(wrappingLabelWithString: "")
    private(set) var suggested = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = Self.reuseID

        let orderWidth: CGFloat = 26
        orderLabel.font = PrismStyle.roundedFont(size: 12, weight: .semibold)
        orderLabel.alignment = .center
        orderLabel.translatesAutoresizingMaskIntoConstraints = false
        orderLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        orderLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        orderLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: orderWidth).isActive = true

        nameLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        nameLabel.lineBreakMode = .byTruncatingMiddle
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        pagesLabel.font = PrismStyle.roundedFont(size: 11.5, weight: .medium)
        pagesLabel.alignment = .right
        pagesLabel.setContentHuggingPriority(.required, for: .horizontal)
        pagesLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let topSpacer = NSView()
        topSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let topRow = NSStackView(views: [orderLabel, nameLabel, requiredPill, statePill, topSpacer, pagesLabel])
        topRow.orientation = .horizontal
        topRow.alignment = .centerY
        topRow.spacing = 6

        fileIcon.translatesAutoresizingMaskIntoConstraints = false
        fileIcon.widthAnchor.constraint(equalToConstant: 14).isActive = true
        fileIcon.heightAnchor.constraint(equalToConstant: 14).isActive = true

        sourceLabel.font = .systemFont(ofSize: 11.5)
        sourceLabel.lineBreakMode = .byTruncatingMiddle
        sourceLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let detailInsets = NSEdgeInsets(top: 0, left: orderWidth + topRow.spacing, bottom: 0, right: 0)
        let sourceRow = NSStackView(views: [fileIcon, sourceLabel])
        sourceRow.orientation = .horizontal
        sourceRow.alignment = .centerY
        sourceRow.spacing = 5
        sourceRow.edgeInsets = detailInsets

        noticeLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let noticeWrap = NSStackView(views: [noticeLabel])
        noticeWrap.orientation = .horizontal
        noticeWrap.edgeInsets = detailInsets

        let stack = NSStackView(views: [topRow, sourceRow, noticeWrap])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 3
        // 核对提示缩短或消失时，复用中的行也要按内容收回高度。
        for part in [topRow, sourceRow, noticeWrap, stack] {
            part.setHuggingPriority(.required, for: .vertical)
        }
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            topRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            sourceRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            noticeWrap.widthAnchor.constraint(equalTo: stack.widthAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    static func sameContent(_ lhs: DeliveryRow, _ rhs: DeliveryRow) -> Bool {
        lhs.item.id == rhs.item.id && lhs.item.label == rhs.item.label
            && lhs.item.required == rhs.item.required && lhs.item.included == rhs.item.included
            && lhs.item.url == rhs.item.url && lhs.previousURL == rhs.previousURL
            && lhs.pages == rhs.pages && lhs.range == rhs.range
            && lhs.error == rhs.error && lhs.warning == rhs.warning && lhs.change == rhs.change
    }

    func configure(row: DeliveryRow, index: Int, dark: Bool, suggested: Bool) {
        let item = row.item
        if suggested || self.suggested {
            wantsLayer = true
            layer?.cornerRadius = 9
            layer?.backgroundColor = suggested ? PrismStyle.mark(dark: dark).cgColor : nil
            layer?.borderColor = PrismStyle.focus(dark: dark).cgColor
            layer?.borderWidth = suggested ? 2 : 0
            self.suggested = suggested
        }
        orderLabel.stringValue = "\(index + 1)"
        orderLabel.textColor = item.required && item.url == nil ? PrismStyle.amber(dark: dark) : PrismStyle.muted(dark: dark)

        nameLabel.stringValue = item.label.isEmpty ? L10n.text("未命名") : item.label
        nameLabel.toolTip = nameLabel.stringValue
        nameLabel.textColor = suggested ? PrismStyle.blue(dark: dark) : PrismStyle.ink(dark: dark)

        requiredPill.configure(
            text: item.required ? L10n.text("必填") : L10n.text("选填"),
            foreground: item.required ? PrismStyle.blue(dark: dark) : PrismStyle.muted(dark: dark),
            background: item.required
                ? PrismStyle.blue(dark: dark).withAlphaComponent(dark ? 0.20 : 0.12)
                : PrismStyle.wash(dark: dark)
        )

        if item.url == nil, item.required || suggested {
            statePill.isHidden = false
            statePill.configure(
                text: L10n.text("待补件"),
                foreground: PrismStyle.amber(dark: dark),
                background: PrismStyle.amber(dark: dark).withAlphaComponent(dark ? 0.22 : 0.13)
            )
        } else if item.url != nil, !item.included {
            statePill.isHidden = false
            statePill.configure(
                text: L10n.text("仅保留原件"),
                foreground: PrismStyle.muted(dark: dark),
                background: PrismStyle.wash(dark: dark)
            )
        } else {
            statePill.isHidden = true
        }

        pagesLabel.stringValue = Self.pageSummary(for: row)
        pagesLabel.textColor = row.change != nil ? PrismStyle.cyan(dark: dark)
            : item.included ? PrismStyle.muted(dark: dark) : PrismStyle.dim(dark: dark)

        if let url = item.url {
            let ext = url.pathExtension
            fileIcon.image = NSWorkspace.shared.icon(for: UTType(filenameExtension: ext) ?? .data)
            let sources = [row.previousURL, url].compactMap { $0 }
            sourceLabel.stringValue = sources.map { source in
                let folder = source.deletingLastPathComponent().lastPathComponent
                return folder.isEmpty ? source.lastPathComponent : "\(folder)/\(source.lastPathComponent)"
            }.joined(separator: " → ")
            sourceLabel.textColor = PrismStyle.muted(dark: dark)
            sourceLabel.toolTip = sources.map(\.path).joined(separator: "\n→ ")
        } else {
            fileIcon.image = MenuIconFactory.prismIcon("new", size: 14, dimmed: true, isDark: dark)
            sourceLabel.stringValue = L10n.text("尚未选择原件")
            sourceLabel.textColor = PrismStyle.dim(dark: dark)
            sourceLabel.toolTip = nil
        }

        // 核对问题与换版页码分行显示，避免警告挤掉原页码和新页码。
        let details = NSMutableAttributedString()
        func addLine(_ text: String?, color: NSColor, weight: NSFont.Weight) {
            guard let text, !text.isEmpty else { return }
            let line = details.length == 0 ? text : "\n" + text
            details.append(NSAttributedString(string: line, attributes: [
                .foregroundColor: color, .font: NSFont.systemFont(ofSize: 11.5, weight: weight),
            ]))
        }
        addLine(row.error, color: PrismStyle.warn(dark: dark), weight: .semibold)
        addLine(row.warning, color: PrismStyle.amber(dark: dark), weight: .regular)
        if let change = row.change, !change.isEmpty {
            addLine(L10n.text("换版：%@", change), color: PrismStyle.cyan(dark: dark), weight: .semibold)
        }
        noticeLabel.superview?.isHidden = details.length == 0
        noticeLabel.attributedStringValue = details
        noticeLabel.toolTip = details.length == 0 ? nil : details.string
    }

    private static func pageSummary(for row: DeliveryRow) -> String {
        guard row.item.included else { return L10n.text("不合并") }
        if let range = row.range {
            let rangeText = range.lowerBound == range.upperBound
                ? L10n.text("第 %@ 页", range.lowerBound)
                : L10n.text("第 %@–%@ 页", range.lowerBound, range.upperBound)
            return row.pages > 1 ? L10n.text("%@（%@ 页）", rangeText, row.pages) : rangeText
        }
        if row.pages > 0 { return L10n.text("%@ 页", row.pages) }
        return "—"
    }
}
