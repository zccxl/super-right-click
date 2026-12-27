import Foundation
import UniformTypeIdentifiers

extension TestCore {
    static func testDeliveryFlow() throws {
        let folder = try makeDir("delivery-output")
        let form = try makeDir("forms").appendingPathComponent("表格.pdf")
        let revised = try makeDir("revision").appendingPathComponent("表格.pdf")
        let photo = try makeDir("photos").appendingPathComponent("证件.png")
        try makePDF(form, pageWidths: [201, 203])
        try makePDF(revised, pageWidths: [211, 213, 215])
        try writeImage(makeAlphaImage(), to: photo, type: .png)
        let placeholder = DeliveryItem(label: "表格")
        let incoming = DeliveryItem(label: "表格", url: form)
        let otherSource = DeliveryItem(label: "表格", url: revised)
        func suggested(_ items: [DeliveryItem]) -> [DeliverySuggestion] {
            let rows = DeliveryInspector.inspect(items, previous: nil).rows
            return DeliverySuggestion.matches(in: rows, added: [incoming.id, otherSource.id])
        }
        let suggestion = suggested([placeholder, incoming])
        try check(suggestion.first?.targetID == placeholder.id && suggestion.first?.sourceID == incoming.id,
                  "按文件名匹配一个空缺")
        try check(suggested([placeholder, incoming, otherSource]).isEmpty, "多份候选时不替用户选择")
        try check(suggested([placeholder, DeliveryItem(label: "表格"), incoming]).isEmpty, "多个空位时不误补")
        let originals = [form, revised, photo]
        let data = try originals.map { try Data(contentsOf: $0) }
        let parent = try FileIdentity.read(folder)
        var state = DeliveryViewState()
        for name in ["", "../file", ".pdf", "a:b", "bad\nfile", String(repeating: "文", count: 90)] {
            state.fileName = name
            try check((try? DeliveryPlan(state)) == nil, "拒绝错误输出名")
        }
        state.fileName = String(repeating: "文", count: 83) + "ab.pdf"
        state.fileName = try DeliveryPlan(state).nextFileName
        try check(try DeliveryPlan(state).fileName.hasSuffix("-v2.pdf"), "长文件名自动留出版本号空间")
        state.fileName = "申请材料"
        for limit in ["0", "-2", "nan", "4.2.1", "1e30", "0.0000001"] {
            state.limitMB = limit
            try check((try? DeliveryPlan(state)) == nil, "拒绝无效上限")
        }
        state.limitMB = ""
        try check(try DeliveryPlan(state).maxBytes == nil, "留空为不限")
        state.limitMB = "5,25"
        let first = try DeliveryPlan(state)
        try checkEqual(first.maxBytes, 5_250_000)
        try checkEqual(first.fileName, "申请材料.pdf")
        try checkEqual(first.nextFileName, "申请材料-v2.pdf")

        let empty = DeliveryItem(label: "申请表")
        var items = [empty, DeliveryItem(label: "照片", url: photo)]
        state.review = DeliveryInspector.inspect(items, previous: nil)
        try check(!state.review.canExport, "缺件不能导出")
        items[0].replace(with: form)
        state.review = DeliveryInspector.inspect(items, previous: nil)
        try check(state.review.canExport, "合并图像与 PDF")
        let output = try first.export(state.review, into: folder, parent: parent) { _ in }
        let undo = UndoCenter.shared
        defer { undo.clear() }
        let v1 = state.review.receipt(for: output, undo: undo)
        let one = DeliveryInspector.inspect([state.review.items[0]], previous: v1.review)
        try checkEqual(one.removedItems.map(\.item.id), [state.review.items[1].id], "末尾移除项也纳入比较")
        try checkEqual(one.removedItems.first?.range, 3...3)
        let clean = DeliveryInspector.compare(one, previous: one)
        try check(clean.removedItems.isEmpty && clean.rows.allSatisfy { $0.change == nil }, "导出重置比较基线")
        let saved = try Data(contentsOf: v1.url)
        try checkEqual(v1.pageCount, 3)
        try checkEqual(v1.bytes, Int64(saved.count))
        try checkEqual(Array(pdfPageWidths(v1.url).prefix(2)), pdfPageWidths(form))
        try check((try? first.export(state.review, into: folder, parent: parent) { _ in }) == nil, "拒绝覆盖第一版")

        state.fileName = first.nextFileName
        let second = try DeliveryPlan(state)
        var attachments = state.review.items
        attachments[1].included = false
        let checked = DeliveryInspector.inspect(attachments, previous: nil)
        let moved = folder.appendingPathComponent("moved.png")
        var didMove = false
        let interrupted = try? second.export(checked, into: folder, parent: parent) { _ in
            if !didMove {
                didMove = (try? FileManager.default.moveItem(at: photo, to: moved)) != nil
            }
        }
        try check(didMove && interrupted == nil, "发布前发现必需的独立附件已移走")
        try FileManager.default.moveItem(at: moved, to: photo)
        attachments[1].replace(with: photo)
        attachments[1].included = true
        state.review = DeliveryInspector.inspect(attachments, previous: nil)
        let cancelled = DeliveryCancellation()
        let aborted = try? second.export(state.review, into: folder, parent: parent,
                                         cancellation: cancelled) { _ in cancelled.cancel() }
        try check(aborted == nil && !FileManager.default.fileExists(atPath: folder.appendingPathComponent(second.fileName).path),
                  "取消或附件失效不发布成品")
        try checkEqual(second.nextFileName, "申请材料-v3.pdf")
        items = state.review.items
        items[0].replace(with: revised)
        state.review = DeliveryInspector.inspect(items, previous: v1.review)
        try checkEqual(state.review.rows.first?.item.id, empty.id)
        try checkEqual(state.review.rows.first?.previousURL, form, "保留换件前的来源")
        try checkEqual(state.review.rows.last?.range, 4...4)
        try check(state.review.rows.first?.change != nil, "换件定位到原材料")
        let updated = try second.export(state.review, into: folder, parent: parent) { _ in }
        let v2 = state.review.receipt(for: updated, undo: undo)
        try checkEqual(v2.pageCount, 4)
        try checkEqual(Array(pdfPageWidths(v2.url).prefix(3)), pdfPageWidths(revised))
        try checkEqual(v2.url.lastPathComponent, "申请材料-v2.pdf")
        let id = try unwrap(v2.undoID, "第二版可撤销")
        let recycle = undo.trashHandler
        defer { undo.trashHandler = recycle }
        undo.trashHandler = { _ in throw POSIXError(.EACCES) }
        try check((try? undo.undo(expectedID: id).get()) == nil, "模拟首次回收权限不足")
        undo.trashHandler = recycle
        let retry = try unwrap(undo.retryToken(for: id), "回执仍可找到重试入口")
        try check(retry != id && undo.recordID(forToken: retry) == id, "撤销记录稳定、重试令牌更新")
        _ = try undo.undo(expectedID: retry).get()
        try check(!FileManager.default.fileExists(atPath: v2.url.path), "仅回收第二版")
        try checkEqual(try Data(contentsOf: v1.url), saved, "保留第一版")

        let again = try second.export(state.review, into: folder, parent: parent) { _ in }
        let edited = state.review.receipt(for: again, undo: undo)
        let changed = Data("用户修改".utf8)
        try changed.write(to: edited.url)
        let token = try unwrap(edited.undoID, "编辑保护")
        try check((try? undo.undo(expectedID: token).get()) == nil, "阻止撤销外部编辑过的产物")
        try checkEqual(try Data(contentsOf: edited.url), changed)
        try checkEqual(try originals.map { try Data(contentsOf: $0) }, data, "三份原件逐字节一致")
    }
}
