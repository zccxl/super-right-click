import Foundation

extension TestCore {
    static func testSplitReview() throws {
        let fm = FileManager.default
        let folder = try makeDir("split-review")
        let target = try makeDir("split-target")
        let first = folder.appendingPathComponent("cover.pdf")
        let content = folder.appendingPathComponent("design.pdf")
        let replacement = folder.appendingPathComponent("design-v2.pdf")
        let quote = folder.appendingPathComponent("quote.pdf")
        let duplicate = folder.appendingPathComponent("other.pdf")
        try makePDF(first, pageWidths: [150])
        try makePDF(content, pageWidths: [190, 195])
        try makePDF(replacement, pageWidths: [192, 196, 198])
        try makePDF(quote, pageWidths: [180])
        try fm.linkItem(at: quote, to: duplicate)

        let shared = DeliveryItem(label: "封面", url: first)
        var design = DeliveryItem(label: "设计", url: content)
        let restricted = DeliveryItem(label: "报价", url: quote)
        let other = DeliveryItem(label: "同一原件", url: duplicate)
        var slot = DeliveryItem(label: "quote")
        var pending = SplitDeliveryDraft(items: [slot, shared, restricted])
        pending.restricted.insert(restricted.id)
        pending.external.order = [slot.id, shared.id]
        pending.team.order = [shared.id, restricted.id]
        pending.team.attachments.insert(restricted.id)
        let suggestion = DeliverySuggestion(targetID: slot.id, sourceID: restricted.id,
                                            fileName: quote.lastPathComponent, label: slot.label)
        slot.replace(with: quote)
        pending.synchronize([slot, shared], filling: suggestion)
        try check(pending.restricted == [slot.id] && !SplitReview.inspect(pending, previous: [:]).canExport,
                  "确认补件后保留原文件的内部限制，阻止已分配给对外版的空位带出原件")
        try check(pending.external.order == [slot.id, shared.id] && pending.team.order == [shared.id, slot.id]
                  && pending.team.attachments == [slot.id], "确认补件保留既有顺序与内部附件分配")

        var draft = SplitDeliveryDraft(items: [shared, design, restricted, other])
        draft.restricted = [restricted.id]
        for audience in DeliveryAudience.allCases { draft.assign(shared.id, to: audience, enabled: true) }
        draft.assign(design.id, to: .external, enabled: true)
        draft.assign(restricted.id, to: .team, enabled: true)
        for id in [restricted.id, other.id] {
            draft.assign(id, to: .external, enabled: true)
            try check(!SplitReview.inspect(draft, previous: [:]).canExport, "拦截内部原件及其硬链接")
            draft.assign(id, to: .external, enabled: false)
        }
        draft.external.attachments = [design.id]
        let flagged = SplitReview.inspect(draft, previous: [:])
        try check(flagged.needsAcknowledgment && !flagged.canExport, "对外原件提醒必须确认")
        var mixed = draft
        mixed.assign(design.id, to: .team, enabled: true)
        let differing = SplitReview.inspect(mixed, previous: [:], reusing: flagged.privacyCheck)
        try check(differing.parts[.external]?.privacy[design.id] != nil && differing.parts[.team]?.privacy[design.id] == nil,
                  "同一份材料在对外版做附件、内部版合并，分别显示提醒")
        mixed.assign(other.id, to: .external, enabled: true)
        let blocked = SplitReview.inspect(mixed, previous: [:], reusing: differing.privacyCheck)
        try check(blocked.parts[.external]?.issues.contains { $0.contains("仅限内部") } == true,
                  "复用扫描结果时仍核对内部材料的硬链接")
        draft.acknowledged = true
        let approved = SplitReview.inspect(draft, previous: [:])
        try check(approved.canExport, "确认后可以附送")
        let package = try SplitExporter.export(approved, into: target, parent: FileIdentity.read(target),
                                               cancellation: DeliveryCancellation()) { _ in }
        let external = try unwrap(package.outputs[.external], "含原件的对外版")
        let approvedReview = try unwrap(approved.parts[.external], "已确认的对外材料")
        let prior = PartBaseline(part: draft.external, review: approvedReview.review, output: external)
        draft.acknowledged = false
        var teamOnly = SplitReview.inspect(draft, previous: [.external: prior])
        try check(teamOnly.canExport && !teamOnly.needsAcknowledgment, "只更新内部版无需再确认对外附件")
        var settings = draft.external
        settings.limitMB = "-1"
        teamOnly.parts[.external]?.configure(settings, previous: prior)
        try check(teamOnly.parts[.external]?.configurationError != nil && !teamOnly.canExport, "立即检查体积输入")
        settings.limitMB = "2"
        teamOnly.parts[.external]?.configure(settings, previous: prior)
        try check(teamOnly.parts[.external]?.limit == 2_000_000 && teamOnly.needsAcknowledgment,
                  "修改上限后重新导出对外版需要确认")
        teamOnly.parts[.external]?.configure(draft.external, previous: prior)
        try check(teamOnly.canExport && !teamOnly.needsAcknowledgment, "恢复设置后继续沿用对外版")
        draft.external.attachments = []
        let initial = SplitReview.inspect(draft, previous: [:])
        try check(initial.canExport, "两个普通 PDF 版本可导出")
        try check(initial.parts[.external]?.review.pageCount == 3 && initial.parts[.team]?.review.pageCount == 2,
                  "共用封面，两份清单页数独立")
        let result = try SplitExporter.export(initial, into: target, parent: FileIdentity.read(target),
                                              cancellation: DeliveryCancellation()) { _ in }
        var history: [DeliveryAudience: PartBaseline] = [:]
        for (audience, output) in result.outputs {
            let part = try unwrap(initial.parts[audience], "获得预检基准")
            history[audience] = PartBaseline(part: draft[audience], review: part.review, output: output)
        }
        try check(!SplitReview.inspect(draft, previous: history).canExport, "原样重复导出无须重做")
        design.replace(with: replacement)
        draft.synchronize([shared, design, restricted])
        let revised = SplitReview.inspect(draft, previous: history)
        try check(revised.canExport && revised.parts[.team]?.changed == false, "只标出换件影响的版本")
        let next = try SplitExporter.export(revised, into: target, parent: FileIdentity.read(target),
                                            cancellation: DeliveryCancellation()) { _ in }
        try check(next.outputs.count == 1 && next.outputs[.external] != nil, "只导出对外版")
        let internalURL = try unwrap(result.outputs[.team]?.url, "保留历史目录")
        try write(internalURL.appendingPathComponent("added.txt"), "changed")
        try check(SplitReview.inspect(draft, previous: history).parts[.team]?.changed == true,
                  "成品目录有变动时不可沿用旧检查")
        draft.synchronize([shared])
        try check(draft.restricted.isEmpty && draft.team.order == [shared.id] && draft.external.order == [shared.id],
                  "删除材料同步清理两份清单")
    }
}
