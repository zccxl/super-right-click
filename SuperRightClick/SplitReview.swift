import Foundation

/// 每个版本独立保留上次成功时的分配、原件快照和成品目录。
struct PartBaseline {
    let part: DeliveryPart
    let review: DeliveryReview
    let output: SplitOutput

    func matches(_ current: DeliveryPart, _ next: DeliveryReview) -> Bool {
        guard current == part, review.rows.count == next.rows.count else { return false }
        for (before, after) in zip(review.rows, next.rows) {
            guard before.item.id == after.item.id, before.item.url == after.item.url,
                  before.item.included == after.item.included else { return false }
            if before.item.url == nil { continue }
            guard let was = before.item.version, let now = after.item.version,
                  now.unchangedContent(comparedTo: was) else { return false }
        }
        return true
    }
}

extension PartReview {
    /// 文件名、上限和压缩开关只影响输出设置，可以直接复用已检查的原件。
    mutating func configure(_ part: DeliveryPart, previous: PartBaseline?) {
        guard part.assigned else { return }
        changed = lastURL == nil || previous?.matches(part, review) != true
        do {
            limit = try DeliveryPlan(DeliveryViewState(fileName: part.name, limitMB: part.limitMB)).maxBytes
            configurationError = nil
        } catch {
            limit = nil
            configurationError = Problem(error).reason
        }
    }
}

extension SplitDeliveryDraft {
    /// 换件保持原行的分配。删除的行从两份成品一起移除，新加入的行等待用户分配。
    mutating func synchronize(_ sources: [DeliveryItem], filling suggestion: DeliverySuggestion? = nil) {
        let ids = Set(sources.map(\.id))
        items = sources
        // 确认补件会把新文件并入原有空位。沿用空位的顺序，保留两行中任一行的内部限制。
        if let suggestion, restricted.contains(suggestion.sourceID) {
            restricted.insert(suggestion.targetID)
        }
        restricted.formIntersection(ids)
        for audience in DeliveryAudience.allCases {
            var part = self[audience]
            if let suggestion, !part.order.contains(suggestion.targetID),
               let index = part.order.firstIndex(of: suggestion.sourceID) {
                part.order[index] = suggestion.targetID
                if part.attachments.contains(suggestion.sourceID) { part.attachments.insert(suggestion.targetID) }
            }
            part.order.removeAll { !ids.contains($0) }
            part.attachments.formIntersection(ids)
            self[audience] = part
        }
        acknowledged = false
    }

    mutating func assign(_ id: UUID, to audience: DeliveryAudience, enabled: Bool) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        if enabled {
            guard !self[audience].order.contains(id) else { return }
            self[audience].order.append(id)
            if !item.included { self[audience].attachments.insert(id) }
        } else {
            self[audience].order.removeAll { $0 == id }
            self[audience].attachments.remove(id)
        }
    }
}

enum SplitReview {
    private struct Source: Hashable {
        let volume: dev_t
        let inode: ino_t

        init(_ identity: FileIdentity) {
            volume = identity.volume
            inode = identity.inode
        }
    }

    static func inspect(_ draft: SplitDeliveryDraft, previous: [DeliveryAudience: PartBaseline],
                        reusing privacyCheck: SplitPrivacy = SplitPrivacy()) -> SplitDeliveryState {
        var state = SplitDeliveryState(draft: draft, privacyCheck: privacyCheck)
        let items = Dictionary(uniqueKeysWithValues: draft.items.map { ($0.id, $0) })
        var restricted = Set<Source>()
        for item in draft.items where draft.restricted.contains(item.id) {
            if let original = item.version?.identity ?? item.expected { restricted.insert(Source(original)) }
            if let url = item.url, let actual = FileIdentity.capture(url) { restricted.insert(Source(actual)) }
        }

        for audience in DeliveryAudience.allCases {
            let part = draft[audience]
            let prior = previous[audience]
            var result = PartReview()
            if let output = prior?.output, (try? output.snapshot.validate(output.url)) != nil {
                result.lastURL = output.url
                result.lastBytes = output.bytes
            }
            guard part.assigned else {
                result.changed = false
                state.parts[audience] = result
                continue
            }

            let selected = part.order.compactMap { id -> DeliveryItem? in
                guard var item = items[id] else { return nil }
                item.included = !part.attachments.contains(id)
                return item
            }
            guard selected.count == part.order.count, Set(part.order).count == part.order.count else {
                result.materialIssues.append(L10n.text("材料分配已变化，请重新检查"))
                state.parts[audience] = result
                continue
            }

            let review = DeliveryInspector.inspect(selected, previous: prior?.review)
            result.review = review
            result.configure(part, previous: prior)
            result.estimate = SplitBudget.estimate(review)
            if review.pageCount == 0 {
                result.materialIssues.append(L10n.text("每个启用的版本至少需要一页合并材料"))
            }
            let privacy = state.privacyCheck.inspect(review.rows.compactMap { row in
                guard row.error == nil, row.item.version?.identity.type == S_IFREG else { return nil }
                return row.item
            })
            for row in review.rows {
                let item = row.item
                if let error = row.error {
                    result.materialIssues.append(L10n.text("「%@」：%@", item.label, error))
                }
                if audience == .external, draft.restricted.contains(item.id)
                    || item.version.map({ restricted.contains(Source($0.identity)) }) == true {
                    result.materialIssues.append(L10n.text("「%@」仅限内部，请从对外版移除", item.label))
                }
                if item.url == nil, row.error == nil {
                    result.materialIssues.append(L10n.text("请为「%@」补件或取消分配", item.label))
                }
                if !item.included, let version = item.version, version.identity.type != S_IFREG {
                    result.materialIssues.append(L10n.text("「%@」需要选择普通文件作为附件", item.label))
                }
                var notes = privacy[item.id] ?? []
                if let warning = row.warning, !notes.contains(warning) { notes.append(warning) }
                if !item.included, item.url != nil {
                    notes.append(L10n.text("附件按原样复制，可能保留下载地址和个人信息"))
                }
                guard !notes.isEmpty else { continue }
                result.privacy[item.id] = notes
                result.warnings.append(L10n.text("「%@」：%@", item.label, notes.joined(separator: L10n.text("；"))))
            }
            state.parts[audience] = result
        }
        return state
    }
}
