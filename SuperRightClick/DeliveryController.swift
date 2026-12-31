import AppKit

/// 同一进程的所有入口共用一份清单。状态只在主线程更新，检查和合成都使用值快照。
final class DeliveryController {
    static let shared = DeliveryController()

    private var state = DeliveryViewState()
    private var previousReceipt: DeliveryReceipt?
    private var exporting: DeliveryCancellation?
    private var waiting: [DeliveryItem] = []
    private var suggestedSources = Set<UUID>()
    private lazy var window = makeWindow()

    private func makeWindow() -> DeliveryWindow {
        DeliveryWindow { [weak self] action in self?.handle(action) }
    }

    var summary: String? {
        let review = state.review
        if state.busy { return L10n.text("处理中…") }
        guard !review.rows.isEmpty else { return nil }
        if review.missingCount > 0 { return L10n.text("缺 %@ 项", review.missingCount) }
        if review.rows.contains(where: { $0.error != nil }) { return L10n.text("待核对") }
        return L10n.text("%@ 项 · %@ 页", review.rows.count, review.pageCount)
    }

    var panelSummary: String? {
        summary.map { state.fileName + "  ·  " + $0 }
    }

    func open(_ urls: [URL], selected: [FileSelection]?) {
        // 忙碌时窗口可能还有待提交的输入，等空闲且重新打开时再替换旧语言的控件。
        if !state.busy && window.needsLanguageRefresh { window = makeWindow() }
        if urls.isEmpty {
            render()
        } else {
            // 另一个目录的右键请求可能恰好到达导出期间。先保留本次选区，导出完成再加入。
            waiting += newItems(urls, selected: selected)
            if !state.busy { check(state.review.items) }
        }
        window.show()
    }

    private func newItems(_ urls: [URL], selected: [FileSelection]? = nil) -> [DeliveryItem] {
        urls.enumerated().map { index, url in
            DeliveryItem(label: url.deletingPathExtension().lastPathComponent, url: url,
                         expected: selected?[index].identity)
        }
    }

    private func handle(_ action: DeliveryAction) {
        if state.busy {
            if case .cancelExport = action { exporting?.cancel() }
            return
        }
        // 文件名、上限、压缩开关等操作只改导出设置，无需复制整份材料。
        var items: [DeliveryItem]
        switch action {
        case .append(let urls):
            items = state.review.items + newItems(urls)
        case .insert(let index, let urls):
            guard !urls.isEmpty, (0...state.review.rows.count).contains(index) else { return }
            items = state.review.items
            items.insert(contentsOf: newItems(urls), at: index)
        case .acceptSuggestion:
            items = state.review.items
            guard let suggestion = state.suggestion,
                  let target = items.firstIndex(where: { $0.id == suggestion.targetID && $0.url == nil }),
                  let source = items.firstIndex(where: { $0.id == suggestion.sourceID }),
                  let url = items[source].url, let version = items[source].version else { return }
            items[target].url = url
            items[target].expected = items[source].expected
            items[target].version = version
            suggestedSources.remove(suggestion.sourceID)
            items.remove(at: source)
            return check(items, filling: suggestion)
        case .dismissSuggestion:
            if let current = state.suggestion { suggestedSources.remove(current.sourceID) }
            updateSuggestion()
            return render()
        case .fileName(let value):
            state.fileName = value
            return
        case .limitMB(let value):
            state.limitMB = value
            return
        case .compress(let value):
            state.compress = value
            return
        case .reveal(let url):
            NSWorkspace.shared.activateFileViewerSelecting([url])
            return
        case .addRequirement:
            items = state.review.items
            items.append(DeliveryItem(label: L10n.text("材料 %@", items.count + 1)))
        case .rename(let id, let text):
            guard let index = state.review.rows.firstIndex(where: { $0.item.id == id }) else { return }
            let label = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if label.isEmpty { return render() }
            state.review.rows[index].item.label = label
            SplitDeliveryController.shared.synchronize(state.review.items)
            if state.suggestion?.targetID == id {
                updateSuggestion()
                render()
            }
            return
        case .include(let id, let included):
            items = state.review.items
            guard let index = items.firstIndex(where: { $0.id == id }) else { return }
            items[index].included = included
        case .required(let id, let required):
            items = state.review.items
            guard let index = items.firstIndex(where: { $0.id == id }) else { return }
            items[index].required = required
        case .replace(let id, let url):
            items = state.review.items
            guard let index = items.firstIndex(where: { $0.id == id }) else { return }
            suggestedSources.remove(id)
            items[index].replace(with: url)
        case .move(let id, let offset):
            items = state.review.items
            guard offset == -1 || offset == 1, let index = items.firstIndex(where: { $0.id == id }),
                  items.indices.contains(index + offset) else { return }
            items.swapAt(index, index + offset)
        case .remove(let id):
            items = state.review.items
            items.removeAll { $0.id == id }
        case .resetFiles:
            items = state.review.items
            suggestedSources.removeAll()
            for index in items.indices { items[index].replace(with: nil) }
            state.receipt = nil
            previousReceipt = nil
        case .clear:
            suggestedSources.removeAll()
            state = DeliveryViewState()
            previousReceipt = nil
            SplitDeliveryController.shared.sourcesWillChange()
            SplitDeliveryController.shared.synchronize([])
            return render()
        case .split:
            guard !state.review.rows.isEmpty else { return }
            return SplitDeliveryController.shared.show(state.review.items)
        case .check, .cancelExport:
            items = state.review.items
        case .export(let folder):
            return export(to: folder)
        case .undo:
            return undo()
        }
        check(items)
    }

    private func updateSuggestion() {
        let suggestions = DeliverySuggestion.matches(in: state.review.rows, added: suggestedSources)
        suggestedSources = Set(suggestions.map(\.sourceID))
        state.suggestion = suggestions.first
    }

    private func check(_ existing: [DeliveryItem], priorError: String? = nil, filling suggestion: DeliverySuggestion? = nil) {
        let items = existing + waiting
        suggestedSources.formUnion(waiting.map(\.id))
        waiting.removeAll()
        let baseline = state.receipt
        SplitDeliveryController.shared.sourcesWillChange()
        begin(L10n.text("正在检查材料…"))
        DispatchQueue.global(qos: .userInitiated).async {
            let review = DeliveryInspector.inspect(items, previous: baseline?.review)
            DispatchQueue.main.async {
                // 其他入口可以在检查期间撤销上次导出，此时才需要重新计算差异。
                if baseline?.url == self.state.receipt?.url {
                    self.state.review = review
                } else {
                    self.state.review = DeliveryInspector.compare(review, previous: self.state.receipt?.review)
                }
                self.updateSuggestion()
                SplitDeliveryController.shared.synchronize(self.state.review.items, filling: suggestion)
                self.finish(priorError ?? "", isError: priorError != nil)
            }
        }
    }

    private func export(to folder: URL) {
        do {
            let plan = try DeliveryPlan(state)
            let cancellation = DeliveryCancellation()
            exporting = cancellation
            state.exportProgress = 0
            begin(L10n.text("正在核对并导出交付清单"))
            ActionServer.shared.exportDelivery(state, plan: plan, into: folder, cancellation: cancellation,
                onProgress: { [weak self] progress in
                    guard let self, self.exporting === cancellation else { return }
                    self.state.exportProgress = progress
                    self.window.updateExportProgress(progress)
                }) { review, result in
                self.exporting = nil
                self.state.exportProgress = nil
                switch result {
                case .failure(let problem):
                    self.state.review = DeliveryInspector.compare(review, previous: self.state.receipt?.review)
                    self.finish(problem.reason, isError: !cancellation.isCancelled)
                case .success(let receipt):
                    self.previousReceipt = self.state.receipt
                    self.state.receipt = receipt
                    self.state.review = DeliveryInspector.compare(review, previous: receipt.review)
                    self.state.fileName = plan.nextFileName
                    self.finish(self.resultMessage(receipt))
                }
            }
        } catch {
            finish(Problem(error).reason, isError: true)
        }
    }

    private func resultMessage(_ receipt: DeliveryReceipt) -> String {
        let name = receipt.url.lastPathComponent
        guard let old = previousReceipt else { return L10n.text("已导出「%@」", name) }
        let delta = receipt.bytes - old.bytes
        let size = ByteCountFormatter.string(fromByteCount: abs(delta), countStyle: .file)
        let sign = delta < 0 ? "−" : "+"
        return L10n.text("已另存「%@」 · %@ → %@ 页 · %@", name, old.pageCount, receipt.pageCount, sign + size)
    }

    private func undo() {
        guard let id = state.receipt?.undoID, state.canUndo,
              let token = UndoCenter.shared.retryToken(for: id) else { return render() }
        begin(L10n.text("正在撤销"))
        ActionServer.shared.performUndo(expectedID: token) { result in
            switch result {
            case .success(let message): self.finish(message)
            case .failure(let problem): self.finish(problem.reason, isError: true)
            }
        }
    }

    /// 菜单、浮层和清单窗口都能撤销，只有同一笔操作会使清单回到上一版。
    func didUndo(_ id: String) {
        guard state.receipt?.undoID == id else { return }
        let removed = state.receipt?.url.lastPathComponent
        state.receipt = previousReceipt
        previousReceipt = nil
        state.review = DeliveryInspector.compare(state.review, previous: state.receipt?.review)
        if let removed { state.fileName = removed }
        if !state.busy { finish(L10n.text("已撤销本次导出")) }
    }

    func refreshUndo() {
        guard !state.busy, state.receipt != nil, canUndo != state.canUndo else { return }
        render()
    }

    private var canUndo: Bool {
        guard let id = state.receipt?.undoID else { return false }
        return UndoCenter.shared.retryToken(for: id) != nil
    }

    private func begin(_ message: String) {
        state.busy = true
        state.message = message
        state.isError = false
        render()
    }

    private func finish(_ message: String = "", isError: Bool = false) {
        state.busy = false
        state.message = message
        state.isError = isError
        if !waiting.isEmpty {
            check(state.review.items, priorError: isError ? message : nil)
        } else {
            render()
        }
    }

    private func render() {
        state.canUndo = canUndo
        window.render(state)
    }
}
