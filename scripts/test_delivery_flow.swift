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
        let originals = [form, revised, photo]
        let data = try originals.map { try Data(contentsOf: $0) }
        let parent = try FileIdentity.read(folder)
        var state = DeliveryViewState()
        for name in ["", "../file", ".pdf", "a:b", "bad\nfile", String(repeating: "文", count: 90)] {
            state.fileName = name
            try check((try? DeliveryPlan(state)) == nil, "拒绝错误输出名")
        }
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
        let saved = try Data(contentsOf: v1.url)
        try checkEqual(v1.pageCount, 3)
        try checkEqual(v1.bytes, Int64(saved.count))
        try checkEqual(Array(pdfPageWidths(v1.url).prefix(2)), pdfPageWidths(form))
        try check((try? first.export(state.review, into: folder, parent: parent) { _ in }) == nil, "拒绝覆盖第一版")

        state.fileName = first.nextFileName
        let second = try DeliveryPlan(state)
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
        _ = try undo.undo(expectedID: id).get()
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
