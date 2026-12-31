import AppKit

/// 与交付清单共用材料 ID。两份输出各自维护顺序、附件和最后一次成功的基准。
final class SplitDeliveryController {
    static let shared = SplitDeliveryController()

    private var state = SplitDeliveryState()
    private var window: SplitDeliveryWindow?
    private let checks = DispatchQueue(label: "com.zxl.superrightclick.split-review", qos: .userInitiated)
    private var scheduled: DispatchWorkItem?
    private var revision = UUID()
    private var cancellation: DeliveryCancellation?
    private var history: [DeliveryAudience: PartBaseline] = [:]
    private var previous: [DeliveryAudience: PartBaseline] = [:]
    private var undoID: String?
    private var refreshingSources = false

    func show(_ items: [DeliveryItem]) {
        if window == nil {
            window = SplitDeliveryWindow { [weak self] action in self?.handle(action) }
            window?.onClose = { [weak self] in self?.closeWindow() }
        }
        if state.busy { render() } else { synchronize(items) }
        window?.show()
    }

    private func closeWindow() {
        window = nil
        scheduled?.cancel()
        scheduled = nil
        revision = UUID()
        state.checking = false
        state.parts.removeAll()
        state.privacyCheck = SplitPrivacy()
    }

    func sourcesWillChange() {
        guard window != nil || state.busy else { return }
        refreshingSources = true
        scheduled?.cancel()
        revision = UUID()
        cancellation?.cancel()
        state.checking = true
        render()
    }

    func synchronize(_ items: [DeliveryItem], filling suggestion: DeliverySuggestion? = nil) {
        guard window != nil || !state.draft.items.isEmpty else { return }
        refreshingSources = false
        state.draft.synchronize(items, filling: suggestion)
        if items.isEmpty || items.allSatisfy({ $0.url == nil }) {
            history.removeAll()
            previous.removeAll()
            undoID = nil
        }
        if !state.busy { refresh() }
    }

    private func handle(_ action: SplitDeliveryAction) {
        if case .cancel = action {
            cancellation?.cancel()
            return
        }
        guard !state.busy else { return }
        if case .configure(let audience, let name, let limit, let compress) = action {
            var part = state.draft[audience]
            part.name = name
            part.limitMB = limit
            part.compress = compress
            state.draft[audience] = part
            if !state.checking {
                state.parts[audience]?.configure(part, previous: history[audience])
                state.message = ""
                state.isError = false
                window?.render(state, settingsOnly: true)
            }
            return
        }
        guard !refreshingSources else { return }
        switch action {
        case .assign(let id, let audience, let enabled):
            state.draft.assign(id, to: audience, enabled: enabled)
        case .restrict(let id, let restricted):
            if restricted { state.draft.restricted.insert(id) }
            else { state.draft.restricted.remove(id) }
        case .attach(let id, let audience, let attached):
            guard state.draft[audience].order.contains(id) else { return }
            if attached { state.draft[audience].attachments.insert(id) }
            else { state.draft[audience].attachments.remove(id) }
        case .move(let id, let audience, let offset):
            guard offset == 1 || offset == -1, let index = state.draft[audience].order.firstIndex(of: id),
                  state.draft[audience].order.indices.contains(index + offset) else { return }
            state.draft[audience].order.swapAt(index, index + offset)
        case .acknowledge(let confirmed):
            guard !state.checking else { return }
            state.draft.acknowledged = confirmed
            return render()
        case .check: return refresh()
        case .export(let folder): return export(to: folder)
        case .cancel, .configure: return
        case .reveal(let url):
            NSWorkspace.shared.activateFileViewerSelecting([url])
            return
        case .undo: return undo()
        }
        // 只调整分配、顺序或内部限制时仍逐个核对文件版本，省去对同一原件的重复扫描。
        refresh(reusePrivacy: true)
    }

    /// 连续勾选只保留最后一次待检查的快照。过期的检查不能覆盖后续输入。
    private func refresh(message: String = "", error: Bool = false, reusePrivacy: Bool = false) {
        guard window != nil else { return }
        scheduled?.cancel()
        let startImmediately = reusePrivacy && !state.checking
        if !reusePrivacy { state.privacyCheck = SplitPrivacy() }
        let id = UUID()
        revision = id
        state.checking = true
        state.draft.acknowledged = false
        state.isError = false
        state.message = L10n.text("正在检查材料…")
        render()
        guard !refreshingSources else { return }
        let draft = state.draft
        let baseline = history
        let privacyCheck = state.privacyCheck
        let job = DispatchWorkItem {
            let result = SplitReview.inspect(draft, previous: baseline, reusing: privacyCheck)
            DispatchQueue.main.async {
                guard self.revision == id else { return }
                self.scheduled = nil
                // 检查期间编辑输出设置无需重读文件，完成时套用当下的输入。
                let current = self.state.draft
                self.state = result
                for audience in DeliveryAudience.allCases where current[audience] != draft[audience] {
                    self.state.draft[audience] = current[audience]
                    self.state.parts[audience]?.configure(current[audience], previous: baseline[audience])
                }
                self.state.message = message
                self.state.isError = error
                self.render()
            }
        }
        scheduled = job
        if startImmediately {
            checks.async(execute: job)
        } else {
            checks.asyncAfter(deadline: .now() + 0.08, execute: job)
        }
    }

    private func export(to folder: URL) {
        guard state.canExport else { return }
        let snapshot = state
        let cancel = DeliveryCancellation()
        cancellation = cancel
        state.busy = true
        state.progress = 0
        state.message = L10n.text("正在导出分件…")
        state.isError = false
        render()

        ActionServer.shared.inBackgroundWithProgress(state.message, onProgress: { [weak self] fraction in
            guard let self, self.cancellation === cancel else { return }
            self.state.progress = fraction
            self.render()
        }) { progress in
            Result {
                let parent = try FileIdentity.read(folder)
                return try SplitExporter.export(snapshot, into: folder, parent: parent,
                                                cancellation: cancel, progress: progress)
            }
        } then: { result in
            self.cancellation = nil
            self.state.busy = false
            self.state.progress = nil
            switch result {
            case .success(let export):
                self.didExport(export, snapshot: snapshot)
            case .failure(let error):
                self.refresh(message: Problem(error).reason, error: !cancel.isCancelled)
            }
        }
    }

    private func didExport(_ export: SplitExport, snapshot: SplitDeliveryState) {
        previous = history
        for (audience, output) in export.outputs {
            guard let part = snapshot.parts[audience] else { continue }
            history[audience] = PartBaseline(part: snapshot.draft[audience], review: part.review, output: output)
        }
        undoID = export.folder.undoItem.map {
            UndoCenter.shared.record(.products(kind: .delivery, title: L10n.text("分件交付"), items: [$0]))
        }
        let titles = DeliveryAudience.allCases.filter { export.outputs[$0] != nil }.map(\.title)
        let message = L10n.text("已导出%@到「%@」", titles.joined(separator: L10n.text("，")), export.folder.url.lastPathComponent)
        state.draft.acknowledged = false
        refresh(message: message)
    }

    private func undo() {
        guard let undoID, let token = UndoCenter.shared.retryToken(for: undoID) else { return render() }
        scheduled?.cancel()
        revision = UUID()
        state.busy = true
        state.message = L10n.text("正在撤销")
        render()
        ActionServer.shared.performUndo(expectedID: token) { result in
            self.state.busy = false
            switch result {
            case .failure(let problem): self.refresh(message: problem.reason, error: true)
            case .success(let message): self.refresh(message: message)
            }
        }
    }

    func didUndo(_ recordID: String) {
        guard undoID == recordID else { return }
        history = previous
        previous.removeAll()
        undoID = nil
        if !state.busy { refresh(message: L10n.text("已撤销本次导出")) }
    }

    private var canUndo: Bool {
        guard let undoID else { return false }
        return UndoCenter.shared.retryToken(for: undoID) != nil
    }

    func refreshUndo() {
        guard window != nil, state.canUndo != canUndo else { return }
        render()
    }

    private func render() {
        state.canUndo = canUndo
        var viewState = state
        viewState.busy = state.busy || refreshingSources
        window?.render(viewState)
    }
}
