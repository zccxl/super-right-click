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
        try testDeliveryPhotoPages()
        try testDeliveryPhotoPrivacy()
        try testDeliveryPageOrder()
        try testDeliveryCancel()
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

    // MARK: - 照片

    /// 竖拍的白底文字照片，两张版式相同，只有编号不同
    private static func makeDeliveryScan(_ number: Int, width: Int = 2400, height: Int = 3200) throws -> CGImage {
        let context = try unwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                           space: CGColorSpaceCreateDeviceRGB(),
                                           bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue), "文字照片")
        context.setFillColor(gray: 0.97, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let font = NSFont.systemFont(ofSize: CGFloat(height) / 75)
        for row in 0..<60 {
            context.textPosition = CGPoint(x: width / 12, y: height * (row + 6) / 72)
            let text = NSAttributedString(string: "合同条款 \(number) sample contract paragraph 123456", attributes: [.font: font])
            CTLineDraw(CTLineCreateWithAttributedString(text), context)
        }
        return try unwrap(context.makeImage(), "文字照片")
    }

    /// 四角颜色不同，任何一种方向弄错都看得出来
    private static func makeDeliveryCorners() throws -> CGImage {
        let context = try unwrap(CGContext(data: nil, width: 640, height: 480, bitsPerComponent: 8, bytesPerRow: 0,
                                           space: CGColorSpaceCreateDeviceRGB(),
                                           bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue), "四角图")
        let colors: [(CGFloat, CGFloat, CGFloat)] = [(1, 0, 0), (0, 1, 0), (0, 0, 1), (1, 1, 0)]
        for (index, color) in colors.enumerated() {
            context.setFillColor(red: color.0, green: color.1, blue: color.2, alpha: 1)
            context.fill(CGRect(x: index % 2 * 320, y: index / 2 * 240, width: 320, height: 240))
        }
        return try unwrap(context.makeImage(), "四角图")
    }

    private static func deliveryCorners(_ size: CGSize, draw: (CGContext) -> Void) throws -> [UInt8] {
        let width = Int(size.width), height = Int(size.height)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        try pixels.withUnsafeMutableBytes { buffer in
            draw(try unwrap(CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue), "取样"))
        }
        return [(1, 1), (3, 1), (1, 3), (3, 3)].flatMap { x, y -> [UInt8] in
            let start = (height * y / 4 * width + width * x / 4) * 4
            return pixels[start..<start + 3].map { $0 > 127 ? 1 : 0 }
        }
    }

    private static func testDeliveryPhotoPages() throws {
        let folder = try makeDir("交付照片")
        let parent = try FileIdentity.read(folder)
        func export(_ urls: [URL], limit: Int64?) throws -> DeliveryExport {
            try DeliveryExporter.export(urls.map { try deliveryInput($0) },
                                        to: folder.appendingPathComponent(UUID().uuidString + ".pdf"),
                                        parentIdentity: parent, maxBytes: limit, compress: true) { _ in }
        }

        let scans = try (1...2).map { number in
            let url = folder.appendingPathComponent("合同\(number).jpg")
            try writeImage(makeDeliveryScan(number), to: url, type: .jpeg, quality: 0.85)
            return url
        }
        let total = scans.reduce(0) { $0 + fileSize($1) }
        let small = try export(scans, limit: total * 6 / 10)
        try check(small.compressed && small.bytes <= total * 6 / 10, "竖拍白底文字照片压缩后不误判错页")
        try checkEqual(small.pageCount, 2)
        let twin = folder.appendingPathComponent("合同副本.jpg")
        try FileManager.default.copyItem(at: scans[0], to: twin)
        let twins = try export([scans[0], twin], limit: fileSize(scans[0]) * 3 / 2)
        try check(!twins.compressed && twins.pageCount == 2, "相同图像只存一份，不提前放弃原画质")

        let corners = try makeDeliveryCorners()
        var directions: [URL] = []
        var expected: [(CGSize, [UInt8])] = []
        for orientation in 1...8 {
            let url = folder.appendingPathComponent("方向\(orientation).jpg")
            try writeImage(corners, to: url, type: .jpeg, quality: 0.9, orientation: orientation)
            let source = try unwrap(CGImageSourceCreateWithURL(url as CFURL, nil), "方向图")
            let upright = try unwrap(CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 640
            ] as CFDictionary), "系统转正")
            let size = CGSize(width: upright.width, height: upright.height)
            let result = try export([url], limit: nil)
            let page = try unwrap(CGPDFDocument(result.output.url as CFURL)?.page(at: 1), "方向页")
            try checkEqual(page.getBoxRect(.mediaBox).size, size, "方向 \(orientation) 的纸张")
            let colors = try deliveryCorners(size) { $0.draw(upright, in: CGRect(origin: .zero, size: size)) }
            try checkEqual(try deliveryCorners(size) { $0.drawPDFPage(page) }, colors, "方向 \(orientation) 与系统一致")
            try check(result.bytes < fileSize(url) + 20_000, "方向 \(orientation) 不展开成无损像素")
            directions.append(url)
            expected.append((size, colors))
        }
        // 清理方向标记后这些照片的 JPEG 相同，但每一页的纸张与坐标变换仍应独立。
        let series = try export(directions, limit: nil)
        let document = try unwrap(CGPDFDocument(series.output.url as CFURL), "连续照片")
        try checkEqual(document.numberOfPages, expected.count)
        for (index, entry) in expected.enumerated() {
            let page = try unwrap(document.page(at: index + 1), "连续照片页")
            try checkEqual(page.getBoxRect(.mediaBox).size, entry.0, "每页独立纸张")
            try checkEqual(try deliveryCorners(entry.0) { $0.drawPDFPage(page) }, entry.1, "每页独立方向")
        }

        let heic = folder.appendingPathComponent("照片.heic")
        do { try writeImage(makeDeliveryScan(3), to: heic, type: .heic, quality: 0.8, orientation: 6) } catch { return } // 此机不能编码 HEIC
        let photo = try export([heic], limit: nil)
        try check(photo.bytes < 2400 * 3200, "HEIC 不展开成无损像素")
        try checkEqual(pdfPageWidths(photo.output.url), [3200], "HEIC 方向")
    }

    private static func testDeliveryPhotoPrivacy() throws {
        let folder = try makeDir("交付隐私")
        let photo = folder.appendingPathComponent("照片.jpg")
        let marks = ["SRC_AUTHOR_MARK", "SRC_NOTE_MARK", "SRC_CAPTION_MARK", "SRC_TAIL_MARK"]
        let data = NSMutableData()
        let writer = try unwrap(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil), "照片")
        CGImageDestinationAddImage(writer, makeNoiseImage(width: 480, height: 320, opaque: true), [
            kCGImageDestinationLossyCompressionQuality: 0.9, kCGImagePropertyOrientation: 6,
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 31.2, kCGImagePropertyGPSLatitudeRef: "N",
                                            kCGImagePropertyGPSLongitude: 121.4, kCGImagePropertyGPSLongitudeRef: "E"],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFArtist: marks[0]],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: marks[1]],
            kCGImagePropertyIPTCDictionary: [kCGImagePropertyIPTCCaptionAbstract: marks[2]]
        ] as [CFString: Any] as CFDictionary)
        try check(CGImageDestinationFinalize(writer), "写入照片")
        // 手机会在正片之后附加缩略图或视频，里面也可能有位置
        try (data as Data + Data(marks[3].utf8)).write(to: photo)
        let original = try Data(contentsOf: photo)
        for mark in marks { try check(original.range(of: Data(mark.utf8)) != nil, "样本带有 \(mark)") }

        let url = folder.appendingPathComponent("成品.pdf")
        let result = try DeliveryExporter.export([deliveryInput(photo)], to: url, parentIdentity: FileIdentity.read(folder),
                                                 maxBytes: nil, compress: false) { _ in }
        try check(!result.compressed, "清理信息不算压缩")
        let pdf = try Data(contentsOf: url)
        for mark in marks + ["Exif\0", "http://ns.adobe.com/xap", "Photoshop 3.0"] {
            try check(pdf.range(of: Data(mark.utf8)) == nil, "成品不含 \(mark)")
        }
        try checkEqual(pdfPageWidths(url), [320], "清理后方向不丢")
        // 取出嵌入的 JPEG，解码结果应和原件逐像素相同
        let start = try unwrap(pdf.range(of: Data([0xFF, 0xD8, 0xFF])), "嵌入的 JPEG").lowerBound
        func pixels(_ data: Data) throws -> Data {
            let source = try unwrap(CGImageSourceCreateWithData(data as CFData, nil), "解码")
            try check(CGImageSourceCopyPropertiesAtIndex(source, 0, nil).map { ($0 as NSDictionary)[kCGImagePropertyGPSDictionary] == nil } == true
                      || data == original, "没有位置")
            return try unwrap(CGImageSourceCreateImageAtIndex(source, 0, nil)?.dataProvider?.data, "像素") as Data
        }
        try checkEqual(try pixels(Data(pdf[start...])), try pixels(original), "无损清理")
        try checkEqual(try Data(contentsOf: photo), original, "原件保留全部信息")
    }

    // MARK: - 页序与取消

    private static func testDeliveryPageOrder() throws {
        let folder = try makeDir("交付页序")
        let scans = try (1...3).map { number -> URL in
            let photo = folder.appendingPathComponent("\(number).jpg")
            try writeImage(makeDeliveryScan(number, width: 900, height: 1200), to: photo, type: .jpeg, quality: 0.85)
            return photo
        }
        try checkEqual(Set(try scans.map { try Data(contentsOf: $0) }).count, 3, "三张同版式扫描件应有不同内容")
        // 每次从原图生成指定页序，避免复制已脱离源文档的 PDFPage。
        func save(_ order: [Int], _ name: String) throws -> URL {
            let url = folder.appendingPathComponent(name)
            let inputs = try order.map { try deliveryInput(scans[$0]) }
            _ = try DeliveryExporter.export(inputs, to: url, parentIdentity: FileIdentity.read(folder),
                                            maxBytes: nil, compress: false) { _ in }
            return url
        }
        let original = try save([0, 1, 2], "原序.pdf")
        try DeliveryExporter.verify(save([0, 1, 2], "同序.pdf"), against: original)
        for (order, name) in [([1, 0, 2], "对调"), ([0, 1, 1], "重复"), ([0, 1], "缺页")] {
            let copy = try save(order, name + ".pdf")
            do { try DeliveryExporter.verify(copy, against: original) } catch is Problem { continue }
            throw TestError(message: "版式相同的扫描件\(name)后应当拒绝")
        }
    }

    private static func testDeliveryCancel() throws {
        let folder = try makeDir("交付取消")
        let target = try makeDir("取消目标")
        let parent = try FileIdentity.read(target)
        let destination = target.appendingPathComponent("成品.pdf")
        let document = folder.appendingPathComponent("长文.pdf")
        let image = folder.appendingPathComponent("图.png")
        try makePDF(document, pageWidths: Array(repeating: 120, count: 40))
        try writeImage(makeNoiseImage(width: 240, height: 160), to: image, type: .png)
        var asked = 0
        _ = try deliveryFailure {
            try DeliveryExporter.export([deliveryInput(document, pages: 40)], to: destination, parentIdentity: parent,
                                        maxBytes: nil, compress: false, isCancelled: { asked += 1; return asked > 20 }) { _ in }
        }
        try check(asked == 21, "长文档读到一半就能取消")
        try makePDF(document, pageWidths: [120, 130])
        let inputs = try [deliveryInput(document, pages: 2), deliveryInput(image)]
        func entries() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: target.path) }

        let photo = folder.appendingPathComponent("照片.jpg")
        try writeImage(makeDeliveryCorners(), to: photo, type: .jpeg)
        var cancelPhotos = false
        _ = try deliveryFailure {
            try DeliveryExporter.export([deliveryInput(photo), deliveryInput(image)], to: destination,
                                        parentIdentity: parent, maxBytes: nil, compress: false,
                                        isCancelled: { cancelPhotos }) { if $0 > 0 { cancelPhotos = true } }
        }
        try check(cancelPhotos && (try entries()).isEmpty, "照片写到一半取消，清理暂存文件")

        // 数出整个过程的检查次数，再依次停在每一处
        var total = 0
        var published = 0
        let limit: Int64 = 60_000
        _ = try DeliveryExporter.export(inputs, to: destination, parentIdentity: parent, maxBytes: limit, compress: true,
                                        isCancelled: { total += 1; return false },
                                        beforePublish: {
            published += 1
            try check(!FileManager.default.fileExists(atPath: destination.path), "回调时尚未发布")
            try checkEqual(hiddenRenameTemps(in: target).count, 1, "回调时成品已写好")
        }, progress: { _ in })
        try checkEqual(published, 1, "多档尝试只在发布前回调一次")
        try check(total > 12, "逐项、逐档和写盘前后都检查取消")
        try FileManager.default.removeItem(at: destination)
        for stop in 1...total {
            var count = 0
            let problem = try deliveryFailure {
                try DeliveryExporter.export(inputs, to: destination, parentIdentity: parent, maxBytes: limit, compress: true,
                                            isCancelled: { count += 1; return count >= stop },
                                            beforePublish: { throw TestError(message: "取消后不应发布") }, progress: { _ in })
            }
            try checkEqual(problem.reason, L10n.text("已取消导出，没有生成文件"))
            try checkEqual(try entries(), [], "第 \(stop) 处取消不留文件")
        }

        // 回调的错误说的是原件，不能换成目标文件夹的说明
        for refusal in [Problem.gone, .noPermission] {
            let problem = try deliveryFailure {
                try DeliveryExporter.export(inputs, to: destination, parentIdentity: parent, maxBytes: nil, compress: false,
                                            beforePublish: { throw refusal }) { _ in }
            }
            try checkEqual(problem, refusal, "回调错误原样传出")
            try checkEqual(try entries(), [], "拒绝发布不留文件")
        }
        _ = try deliveryFailure {
            try DeliveryExporter.export(inputs, to: destination, parentIdentity: parent, maxBytes: 100, compress: true,
                                        beforePublish: { throw TestError(message: "超限不应走到发布") }) { _ in }
        }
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
