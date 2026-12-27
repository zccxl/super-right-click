import AppKit
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// 导出只负责生成和核验一个副本。撤销记录与界面反馈由主程序在发布成功后处理。
enum DeliveryExporter {
    private struct Compression {
        let quality: Double
        let longestSide: Int
    }

    /// 在插页前按原始顺序记录页面特征。相同纸张尺寸的文本页还要比对开头的文字。
    private struct PageCheck {
        let size: CGSize
        let rotation: Int
        let text: String
        let picture: CGPDFPage?

        init(_ page: PDFPage, checkText: Bool) {
            size = page.bounds(for: .mediaBox).size
            rotation = page.rotation
            text = checkText ? String((page.string ?? "").prefix(96)) : ""
            picture = text.isEmpty ? page.pageRef : nil
        }

        func matches(_ page: PDFPage, comparePicture: Bool) -> Bool {
            let actual = page.bounds(for: .mediaBox).size
            guard abs(actual.width - size.width) < 0.05, abs(actual.height - size.height) < 0.05,
                  page.rotation == rotation else { return false }
            if !text.isEmpty { return page.string?.hasPrefix(text) == true }
            guard comparePicture else { return true }
            guard let picture, let other = page.pageRef,
                  let before = sample(picture), let after = sample(other) else { return false }
            // 只拒绝整体色差明显的页。容许 JPEG 重编码和色彩空间转换带来的局部偏差。
            let difference = zip(before, after).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
            return difference <= before.count * 16
        }

        private func sample(_ page: CGPDFPage) -> [UInt8]? {
            let side = 16
            let rect = CGRect(x: 0, y: 0, width: side, height: side)
            var pixels = [UInt8](repeating: 255, count: side * side * 4)
            let rendered = pixels.withUnsafeMutableBytes { buffer in
                guard let context = CGContext(data: buffer.baseAddress, width: side, height: side,
                                              bitsPerComponent: 8, bytesPerRow: side * 4,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
                context.concatenate(page.getDrawingTransform(.mediaBox, rect: rect, rotate: 0, preserveAspectRatio: false))
                context.drawPDFPage(page)
                return true
            }
            return rendered ? pixels : nil
        }
    }

    static func export(_ inputs: [DeliveryInput], to destination: URL, parentIdentity: FileIdentity,
                       maxBytes: Int64?, compress: Bool, progress: (Double) -> Void) throws -> DeliveryExport {
        guard !inputs.isEmpty else { throw Problem(reason: L10n.text("请先添加交付材料")) }
        guard destination.isFileURL, MediaFileClassifier.isPDF(destination) else {
            throw Problem(reason: L10n.text("请使用 .pdf 文件名"))
        }
        let limit = maxBytes ?? Int64.max
        guard limit > 0 else { throw Problem(reason: L10n.text("体积上限须为正数，留空表示不限")) }
        try checkDestination(destination, parent: parentIdentity)

        // 每次从原件重新生成，只在实际超限后才降低图片质量。PDF 页始终直接插入。
        var attempts: [Compression?] = [nil]
        if compress, maxBytes != nil, inputs.contains(where: { MediaFileClassifier.isImage($0.url) }) {
            attempts += [Compression(quality: 0.85, longestSide: 2600),
                         Compression(quality: 0.72, longestSide: 2000),
                         Compression(quality: 0.55, longestSide: 1500)]
        }
        let folder = destination.deletingLastPathComponent()
        var smallest = Int64.max
        progress(0)
        for (index, compression) in attempts.enumerated() {
            let result: DeliveryExport? = try autoreleasepool {
                let output = PDFDocument()
                var checks: [PageCheck] = []
                for (offset, input) in inputs.enumerated() {
                    try checkVersion(input)
                    try autoreleasepool {
                        try append(input, to: output, checks: &checks, compression: compression)
                    }
                    let fraction = Double(offset + 1) / Double(inputs.count)
                    progress((Double(index) + 0.85 * fraction) / Double(attempts.count))
                }
                try checkDestination(destination, parent: parentIdentity)
                do {
                    return try FileOps.staged(in: folder) { temporary in
                        guard output.write(to: temporary) else {
                            throw Problem(reason: L10n.text("没能写入合并后的 PDF"))
                        }
                        let snapshot = try FileSnapshot(temporary, expected: nil)
                        let bytes = snapshot.identity.size
                        guard snapshot.identity.type == S_IFREG, bytes > 0 else {
                            throw Problem(reason: L10n.text("没能写入合并后的 PDF"))
                        }
                        try verify(temporary, pages: checks, comparePictures: bytes <= limit)
                        // PDFKit 可能在写出时才读取页面，发布前再确认所有输入和产物。
                        try inputs.forEach(checkVersion)
                        try snapshot.validate(temporary)
                        if bytes > limit {
                            smallest = min(smallest, bytes)
                            return nil
                        }
                        try FileOps.moveExclusive(from: temporary, to: destination, parentIdentity: parentIdentity)
                        guard let final = snapshot.relocated(to: destination) else {
                            throw Problem(reason: L10n.text("导出文件已变化，请检查「%@」", destination.path))
                        }
                        return DeliveryExport(output: FileOps.Output(url: destination, snapshot: final),
                                              pageCount: checks.count, bytes: bytes, compressed: compression != nil)
                    }
                } catch {
                    throw FileOps.explain(error, writingIn: folder)
                }
            }
            if let result {
                progress(1)
                return result
            }
        }
        throw Problem(reason: L10n.text("实际 %@ 字节，上限 %@ 字节，超出 %@ 字节。请调整材料或提高上限。",
                                       smallest, limit, smallest - limit))
    }

    private static func checkDestination(_ url: URL, parent: FileIdentity) throws {
        try FileOps.verifyParent(of: url, expected: parent)
        switch FileOps.Item(url, followLinks: false) {
        case .missing: return
        case .unknown: throw Problem(reason: L10n.text("无法核实「%@」", url.lastPathComponent))
        case .found:
            throw Problem(reason: L10n.text("那里已经有同名的文件「%@」了，没有覆盖", url.lastPathComponent))
        }
    }

    private static func checkVersion(_ input: DeliveryInput) throws {
        guard input.url.isFileURL, input.version.identity.type == S_IFREG,
              let current = try? FileIdentity.version(of: input.url),
              current.unchangedContent(comparedTo: input.version) else {
            throw Problem(reason: L10n.text("「%@」已变化或无法读取，请重新检查材料", input.url.lastPathComponent))
        }
    }

    private static func append(_ input: DeliveryInput, to output: PDFDocument, checks: inout [PageCheck],
                               compression: Compression?) throws {
        let url = input.url
        let name = url.lastPathComponent
        guard (try? url.resourceValues(forKeys: [.isAliasFileKey]))?.isAliasFile != true else {
            throw Problem(reason: L10n.text("这是替身或符号链接，请选择原件"))
        }
        if MediaFileClassifier.isPDF(url) {
            guard let document = PDFDocument(url: url) else {
                throw Problem(reason: L10n.text("「%@」打不开，可能已经损坏", name))
            }
            guard !document.isLocked, !document.isEncrypted else {
                throw Problem(reason: L10n.text("「%@」已加密，请先解锁另存", name))
            }
            guard document.pageCount > 0, document.pageCount == input.pages, let content = document.documentRef else {
                throw Problem(reason: L10n.text("「%@」的页数已变化，请重新检查材料", name))
            }
            for index in 0..<document.pageCount {
                guard content.page(at: index + 1) != nil, let page = document.page(at: index) else {
                    throw Problem(reason: L10n.text("读取 PDF 页面失败，没能合并"))
                }
                checks.append(PageCheck(page, checkText: true))
                output.insert(page, at: output.pageCount)
            }
        } else {
            guard MediaFileClassifier.isImage(url), input.pages == 1 else {
                throw Problem(reason: L10n.text("「%@」需要是 PDF 或单张静态图片", name))
            }
            let page = try imagePage(url, compression: compression)
            checks.append(PageCheck(page, checkText: false))
            output.insert(page, at: output.pageCount)
        }
    }

    private static func imagePage(_ url: URL, compression: Compression?) throws -> PDFPage {
        let failed = Problem(reason: L10n.text("「%@」解码失败", url.lastPathComponent))
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let data = try? Data(contentsOf: url),
              let source = CGImageSourceCreateWithData(data as CFData, options), CGImageSourceGetCount(source) > 0,
              let type = (CGImageSourceGetType(source) as String?).flatMap(UTType.init), type.conforms(to: .image),
              !data.withUnsafeBytes({ DeliveryInspector.isTruncated($0, type: type) }) else { throw failed }
        guard MediaFileClassifier.singleImageSkipReason(source) == nil else {
            throw Problem(reason: L10n.text("「%@」包含多页或动画，请先拆分为静态图片", url.lastPathComponent))
        }
        let index = CGImageSourceGetPrimaryImageIndex(source)
        guard let info = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int, width > 0,
              let height = info[kCGImagePropertyPixelHeight] as? Int, height > 0 else { throw failed }
        let orientation = info[kCGImagePropertyOrientation] as? Int ?? 1
        let rotated = (5...8).contains(orientation)
        var box = CGRect(x: 0, y: 0, width: rotated ? height : width, height: rotated ? width : height)
        let side = max(width, height)
        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: min(side, compression?.longestSide ?? side),
            kCGImageSourceShouldCacheImmediately: true
        ]
        // 无需转向或缩放时保留原图，Quartz 可以直接嵌入 JPEG，避免先解码再无损压缩膨胀体积。
        let decoded = compression == nil && orientation == 1
            ? CGImageSourceCreateImageAtIndex(source, index, options)
            : CGImageSourceCreateThumbnailAtIndex(source, index, thumbnailOptions as CFDictionary)
        guard let image = decoded else { throw failed }
        if let compression {
            // JPEG 无透明通道，先铺白底。缩小像素数时仍保持原有纸张尺寸。
            let pixels = CGRect(x: 0, y: 0, width: image.width, height: image.height)
            guard let bitmap = CGContext(data: nil, width: image.width, height: image.height,
                                         bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw failed }
            bitmap.setFillColor(gray: 1, alpha: 1)
            bitmap.fill(pixels)
            bitmap.draw(image, in: pixels)
            guard let opaque = bitmap.makeImage(),
                  let page = PDFPage(image: NSImage(cgImage: opaque, size: box.size),
                                     options: [.mediaBox: NSValue(rect: box), .upscaleIfSmaller: true,
                                               .compressionQuality: compression.quality]) else { throw failed }
            return page
        }

        // PDFPage(image:) 即使质量为 1 也会做 JPEG 编码。首轮由 Quartz 直接写入原像素。
        let pdfData = NSMutableData()
        guard let consumer = CGDataConsumer(data: pdfData),
              let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { throw failed }
        context.beginPDFPage(nil)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(box)
        context.draw(image, in: box)
        context.endPDFPage()
        context.closePDF()
        guard let page = PDFDocument(data: pdfData as Data)?.page(at: 0) else { throw failed }
        return page
    }

    /// 同尺寸无文字页需要额外比对。绘制小图也可能解码整张扫描件，大批量时均匀抽取最多 16 页。
    private static func pictureChecks(_ pages: [PageCheck]) -> Set<Int> {
        // macOS 14 的 CGSize 尚不支持直接作为字典键。
        struct PageSize: Hashable {
            let width: CGFloat
            let height: CGFloat
        }
        func size(_ index: Int) -> PageSize {
            let value = pages[index].size
            return PageSize(width: value.width, height: value.height)
        }
        let pictures = pages.indices.filter { pages[$0].text.isEmpty }
        let counts = Dictionary(grouping: pictures, by: size).mapValues(\.count)
        let candidates = pictures.filter { (counts[size($0)] ?? 0) > 1 }
        let limit = 16
        guard candidates.count > limit else { return Set(candidates) }
        return Set((0..<limit).map { candidates[$0 * (candidates.count - 1) / (limit - 1)] })
    }

    private static func verify(_ url: URL, pages: [PageCheck], comparePictures: Bool) throws {
        guard let document = PDFDocument(url: url), !document.isLocked, let content = document.documentRef,
              document.pageCount == pages.count, !pages.isEmpty else {
            throw Problem(reason: L10n.text("合并后的页数不对，已取消"))
        }
        let pictures = comparePictures ? pictureChecks(pages) : []
        for (index, expected) in pages.enumerated() {
            guard content.page(at: index + 1) != nil, let page = document.page(at: index),
                  expected.matches(page, comparePicture: pictures.contains(index)) else {
                throw Problem(reason: L10n.text("导出文件的第 %@ 页与材料不符，已取消", index + 1))
            }
        }
    }
}
