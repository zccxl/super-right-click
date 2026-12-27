import AppKit
import CoreText
import ImageIO
import PDFKit
import UniformTypeIdentifiers

extension TestCore {
    static func testDeliveryExport() throws {
        let folder = try makeDir("交付导出")
        let parent = try FileIdentity.read(folder)
        let first = folder.appendingPathComponent("附件.pdf")
        let image = folder.appendingPathComponent("图片.png")
        let last = folder.appendingPathComponent("正文.pdf")
        try makePDF(first, pageWidths: [88, 99])
        try writeImage(makeNoiseImage(width: 480, height: 320), to: image, type: .png)
        try makeDeliveryTextPDF(last)
        let inputs = try [deliveryInput(first, pages: 2), deliveryInput(image), deliveryInput(last)]
        let originals = try inputs.map { try Data(contentsOf: $0.url) }
        let previousUndo = UndoCenter.shared.current?.id
        let destination = folder.appendingPathComponent("按原顺序.pdf")
        var progress: [Double] = []
        let full = try DeliveryExporter.export(inputs, to: destination, parentIdentity: parent,
                                               maxBytes: 10_000_000, compress: true) { progress.append($0) }
        try check(!full.compressed, "未超限时优先保留原画质")
        try check(progress.first == 0 && progress.last == 1 && progress == progress.sorted(), "进度单调且完整")
        let limit = full.bytes * 2 / 3
        let smaller = try DeliveryExporter.export(inputs, to: folder.appendingPathComponent("小.pdf"),
                                                  parentIdentity: parent, maxBytes: limit, compress: true) { _ in }
        try check(smaller.compressed && smaller.bytes <= limit, "只压缩图片页并按实际字节达标")
        for result in [full, smaller] {
            let url = result.output.url
            try checkEqual(result.pageCount, 4)
            try checkEqual(result.bytes, fileSize(url))
            try checkEqual(pdfPageWidths(url), [88, 99, 480, 115], "混排页序")
            let lastPage = try unwrap(PDFDocument(url: url)?.page(at: 3), "最后一页")
            try checkContains(lastPage.string ?? "", "Searchable", "原 PDF 文字仍可搜索")
            try unwrap(result.output.snapshot, "最终文件的撤销快照").validate(url)
        }

        let failed = folder.appendingPathComponent("超限.pdf")
        for (batch, compress) in [(inputs, false), (inputs, true), ([inputs[0]], true)] {
            let problem = try deliveryFailure {
                try DeliveryExporter.export(batch, to: failed, parentIdentity: parent,
                                            maxBytes: 100, compress: compress) { _ in }
            }
            let numbers = problem.reason.split { !$0.isNumber }.compactMap { Int64($0) }
            try checkEqual(numbers.count, 3, "超限提示列出实际字节、上限与差额")
            try check(numbers[0] > 100 && numbers[1] == 100 && numbers[2] == numbers[0] - 100, "超限差额")
            if !compress { try check(numbers[0] > limit, "未授权压缩时保持原画质") }
            try check(!FileManager.default.fileExists(atPath: failed.path), "超限不发布")
            try check(hiddenRenameTemps(in: folder).isEmpty, "尝试结束清理暂存文件")
        }
        try checkEqual(UndoCenter.shared.current?.id, previousUndo, "内核不登记中间产物")
        let undo = UndoCenter()
        let recycled = testTrash.appendingPathComponent(UUID().uuidString)
        undo.trashHandler = { url in
            try FileManager.default.moveItem(at: url, to: recycled)
            return recycled
        }
        let item = try unwrap(full.output.undoItem, "交付撤销项")
        let id = undo.record(.products(kind: .delivery, title: "交付", items: [item]))
        _ = try undo.undo(expectedID: id).get()
        try check(!FileManager.default.fileExists(atPath: destination.path), "撤销移走指定成品")
        try checkEqual(fileSize(recycled), full.bytes)
        try checkEqual(fileSize(smaller.output.url), smaller.bytes, "另一成品不受影响")
        try checkEqual(try inputs.map { try Data(contentsOf: $0.url) }, originals, "交付、压缩和撤销均保护原件")
        try testDeliveryExportImages()
        try testDeliveryExportConflicts()
    }

    private static func testDeliveryExportImages() throws {
        let folder = try makeDir("交付图片")
        let alpha = folder.appendingPathComponent("透明.png")
        let turned = folder.appendingPathComponent("旋转.jpg")
        let text = folder.appendingPathComponent("分隔.pdf")
        let blue = folder.appendingPathComponent("蓝色.png")
        try writeImage(makeAlphaImage(), to: alpha, type: .png)
        try writeImage(makeNoiseImage(width: 2800, height: 140, opaque: true),
                       to: turned, type: .jpeg, quality: 0.95, orientation: 6)
        try makeDeliveryTextPDF(text)
        let solid = try unwrap(CGContext(data: nil, width: 100, height: 100, bitsPerComponent: 8, bytesPerRow: 400,
                                         space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue), "同尺寸蓝色图")
        solid.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        solid.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
        try writeImage(unwrap(solid.makeImage(), "蓝色图"), to: blue, type: .png)
        let inputs = try [deliveryInput(turned), deliveryInput(alpha), deliveryInput(text), deliveryInput(blue)]
        var limit: Int64?
        for name in ["清晰.pdf", "缩小.pdf"] {
            let url = folder.appendingPathComponent(name)
            let result = try DeliveryExporter.export(inputs, to: url, parentIdentity: FileIdentity.read(folder),
                                                     maxBytes: limit, compress: true) { _ in }
            try checkEqual(result.compressed, limit != nil)
            limit = result.bytes * 2 / 3
            let pdf = try unwrap(CGPDFDocument(url as CFURL), "图片页")
            let first = try unwrap(pdf.page(at: 1), "EXIF 旋转页")
            try checkEqual(first.getBoxRect(.mediaBox).size, CGSize(width: 140, height: 2800), "朝向与纸张大小")
            try checkEqual(pdfPageWidths(url), [140, 100, 115, 100], "同尺寸异色图片与文字页混排")
            let second = try renderedDeliveryPage(pdf, number: 2)
            let fourth = try renderedDeliveryPage(pdf, number: 4)
            try check(second.prefix(4).allSatisfy { $0 > 245 }, "透明角落铺白底")
            let center = (50 * 100 + 50) * 4
            try check(second[center] > 220 && second[center + 2] < 35, "第二页是红色主体")
            try check(fourth[center + 2] > 220 && fourth[center] < 35, "第四页是蓝色主体")
        }
    }

    private static func renderedDeliveryPage(_ pdf: CGPDFDocument, number: Int) throws -> [UInt8] {
        let page = try unwrap(pdf.page(at: number), "图片页")
        var pixels = [UInt8](repeating: 0, count: 100 * 100 * 4)
        try pixels.withUnsafeMutableBytes { buffer in
            let context = try unwrap(CGContext(data: buffer.baseAddress, width: 100, height: 100, bitsPerComponent: 8,
                                               bytesPerRow: 400, space: CGColorSpaceCreateDeviceRGB(),
                                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), "绘制图片页")
            context.drawPDFPage(page)
        }
        return pixels
    }

    private static func testDeliveryExportConflicts() throws {
        let fm = FileManager.default
        let folder = try makeDir("交付校验")
        let source = folder.appendingPathComponent("原件.pdf")
        let target = try makeDir("交付目标")
        let parent = try FileIdentity.read(target)
        let destination = target.appendingPathComponent("成品.pdf")
        try makePDF(source, pageWidths: [120])
        let input = try deliveryInput(source)
        func reject(_ batch: [DeliveryInput], progress: (Double) -> Void = { _ in }) throws {
            _ = try deliveryFailure {
                try DeliveryExporter.export(batch, to: destination, parentIdentity: parent,
                                            maxBytes: nil, compress: false, progress: progress)
            }
            try check(hiddenRenameTemps(in: target).isEmpty, "拒绝导出后无残留")
        }

        try write(destination, "已有文件")
        try reject([input])
        try checkEqual(try read(destination), "已有文件", "拒绝覆盖同名目标")
        try fm.removeItem(at: destination)
        try reject([input]) { if $0 > 0 { try? write(destination, "导出期间出现") } }
        try checkEqual(try read(destination), "导出期间出现", "保留导出中新增的同名文件")
        try fm.removeItem(at: destination)
        try fm.createSymbolicLink(at: destination, withDestinationURL: target.appendingPathComponent("空缺"))
        try reject([input])
        try checkEqual(try FileIdentity.read(destination).type, S_IFLNK, "悬空链接也算同名")
        try fm.removeItem(at: destination)
        try reject([])
        try reject([deliveryInput(source, pages: 2)])
        let locked = folder.appendingPathComponent("locked.pdf")
        try makeEncryptedPDF(locked)
        try reject([deliveryInput(locked)])
        let disguised = folder.appendingPathComponent("伪装.png")
        try fm.copyItem(at: source, to: disguised)
        try reject([deliveryInput(disguised)])
        let multi = folder.appendingPathComponent("多页.tiff")
        let writer = try unwrap(CGImageDestinationCreateWithURL(multi as CFURL, UTType.tiff.identifier as CFString,
                                                                2, nil), "多页 TIFF")
        for _ in 0..<2 { CGImageDestinationAddImage(writer, makeAlphaImage(), nil) }
        try check(CGImageDestinationFinalize(writer), "多页 TIFF 写入")
        try reject([deliveryInput(multi)])

        let replacement = folder.appendingPathComponent("新版.pdf")
        try makePDF(replacement, pageWidths: [135])
        let newData = try Data(contentsOf: replacement)
        var replaced = false
        try reject([input]) { fraction in
            if fraction > 0, !replaced {
                replaced = (try? newData.write(to: source, options: .atomic)) != nil
            }
        }
        try check(replaced, "导出期间替换来源")
        try reject([input])
        try checkEqual(try Data(contentsOf: source), newData, "保留同名换入的原件")
        let current = try deliveryInput(source)
        let moved = folder.appendingPathComponent("原目标")
        try fm.moveItem(at: target, to: moved)
        try fm.createDirectory(at: target, withIntermediateDirectories: false)
        try reject([current])
        try fm.removeItem(at: target)
        try fm.createSymbolicLink(at: target, withDestinationURL: moved)
        try reject([current])
        try check(try fm.contentsOfDirectory(atPath: moved.path).isEmpty, "拒绝写入换过的目录或符号链接")
    }

    private static func deliveryFailure(_ action: () throws -> DeliveryExport) throws -> Problem {
        do {
            _ = try action()
            throw TestError(message: "本应拒绝导出")
        } catch let problem as Problem {
            return problem
        }
    }

    private static func deliveryInput(_ url: URL, pages: Int = 1) throws -> DeliveryInput {
        try DeliveryInput(url: url, version: FileIdentity.version(of: url), pages: pages)
    }

    private static func makeDeliveryTextPDF(_ url: URL) throws {
        var box = CGRect(x: 0, y: 0, width: 115, height: 115)
        let context = try unwrap(CGContext(url as CFURL, mediaBox: &box, nil), "文字 PDF")
        context.beginPDFPage(nil)
        context.textPosition = CGPoint(x: 5, y: 50)
        let text = NSAttributedString(string: "Searchable", attributes: [.font: NSFont.systemFont(ofSize: 12)])
        CTLineDraw(CTLineCreateWithAttributedString(text), context)
        context.endPDFPage()
        context.closePDF()
    }
}
