import AppKit
import CryptoKit
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// 导出只负责生成和核验一个副本。撤销记录与界面反馈由主程序在发布成功后处理。
enum DeliveryExporter {
    private struct Compression {
        let quality: Double
        let longestSide: Int
    }

    /// beforePublish 抛出的错误说的是原件，不能套用「目标文件夹写不进去」的说明。
    private struct Refused: Error {
        let reason: Error
    }

    /// 在插页前按原始顺序记录页面特征。有文字的页比对开头的文字，其余比对所含图像的指纹。
    private struct PageCheck {
        /// 核验时要绘制的页。文档会留着绘制时读入的图像，所以文件里的页用到时再打开，画完就放掉。
        enum Picture {
            case photo(URL, Compression?)
            case file(URL, index: Int)
        }

        let size: CGSize
        let rotation: Int
        let text: String
        let picture: Picture?
        let digest: Set<SHA256.Digest>?
        /// 由这里生成的照片页，整页只有一张图
        let isPhoto: Bool

        init(_ page: PDFPage, source: CGPDFPage, picture: Picture, isPhoto: Bool) {
            size = page.bounds(for: .mediaBox).size
            rotation = page.rotation
            text = isPhoto ? "" : String((page.string ?? "").prefix(96))
            self.isPhoto = isPhoto
            self.picture = text.isEmpty ? picture : nil
            digest = text.isEmpty ? PageImages.digest(source) : nil
        }

        init(photo: URL, compression: Compression?, paper: CGSize, jpeg: Data) {
            size = paper
            rotation = 0
            text = ""
            isPhoto = true
            picture = .photo(photo, compression)
            digest = [SHA256.hash(data: jpeg)]
        }

        /// 照片只用在这一页时，指纹足以认定。原 PDF 的页可能还有线条和批注，多页也可能共用底图，仍要比对图样。
        func isSettled(_ uses: [Set<SHA256.Digest>: Int]) -> Bool {
            isPhoto && digest.map { uses[$0] == 1 } == true
        }

        /// source 和 picture 是成品里的同一页；picture 为 nil 时不比对图样。
        func matches(_ page: PDFPage, source: CGPDFPage, picture copy: Picture?,
                     uses: [Set<SHA256.Digest>: Int]) -> Bool {
            let actual = page.bounds(for: .mediaBox).size
            guard abs(actual.width - size.width) < 0.05, abs(actual.height - size.height) < 0.05,
                  page.rotation == rotation else { return false }
            if !text.isEmpty { return page.string?.hasPrefix(text) == true }
            guard let picture else { return false }
            if let digest, let found = PageImages.digest(source) {
                if found == digest { if isSettled(uses) { return true } }
                else if uses[found] != nil { return false }
            }
            guard let copy else { return true }
            // 两个任务分别打开原件和成品，各写一个结果。两次绘制都结束后再检查下一页。
            var before: [UInt8]?, after: [UInt8]?
            DispatchQueue.concurrentPerform(iterations: 2) { index in
                if index == 0 {
                    before = autoreleasepool { sample(picture) }
                } else {
                    after = autoreleasepool { sample(copy) }
                }
            }
            guard let before, let after else { return false }
            let difference = zip(before, after).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
            return difference <= before.count * 4
        }

        private func sample(_ picture: Picture) -> [UInt8]? {
            switch picture {
            case .photo(let url, let compression):
                guard let photo = try? DeliveryExporter.imagePage(url, compression: compression),
                      let page = photo.page()?.pageRef else { return nil }
                return sample(page)
            case .file(let url, let index):
                guard let document = CGPDFDocument(url as CFURL), let page = document.page(at: index + 1) else { return nil }
                return withExtendedLifetime(document) { sample(page) }
            }
        }

        /// 直接画成很小的图近似于隔点取色，文字边缘的细微差别会被放大。先画大一些，再逐格取平均。
        private func sample(_ page: CGPDFPage) -> [UInt8]? {
            let grid = 32, cell = 16, side = grid * cell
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
            guard rendered else { return nil }
            var sums = [Int](repeating: 0, count: grid * grid * 3)
            for y in 0..<side {
                for x in 0..<side {
                    let pixel = (y * side + x) * 4, target = (y / cell * grid + x / cell) * 3
                    for channel in 0..<3 { sums[target + channel] += Int(pixels[pixel + channel]) }
                }
            }
            return sums.map { UInt8($0 / (cell * cell)) }
        }
    }

    /// 页面所用图像的指纹。写出时 Quartz 会重排绘图指令，JPEG 数据则原样保留，同版式的扫描件也能分清。
    private enum PageImages {
        /// 没有图像或读不出时返回 nil。
        static func digest(_ page: CGPDFPage) -> Set<SHA256.Digest>? {
            // 资源可以从上级页面节点继承
            var node = page.dictionary
            for _ in 0..<32 {
                guard let current = node else { return nil }
                var resources: CGPDFDictionaryRef?
                if CGPDFDictionaryGetDictionary(current, "Resources", &resources), let resources {
                    var found: Set<SHA256.Digest> = []
                    return collect(resources, into: &found, depth: 0) && !found.isEmpty ? found : nil
                }
                var parent: CGPDFDictionaryRef?
                node = CGPDFDictionaryGetDictionary(current, "Parent", &parent) ? parent : nil
            }
            return nil
        }

        private static func collect(_ resources: CGPDFDictionaryRef, into found: inout Set<SHA256.Digest>, depth: Int) -> Bool {
            var objects: CGPDFDictionaryRef?
            guard CGPDFDictionaryGetDictionary(resources, "XObject", &objects), let objects else { return true }
            guard depth < 4 else { return false } // 损坏的文件可能循环引用
            var streams: [CGPDFStreamRef] = []
            CGPDFDictionaryApplyBlock(objects, { _, object, _ in
                var stream: CGPDFStreamRef?
                if CGPDFObjectGetValue(object, .stream, &stream), let stream { streams.append(stream) }
                return true
            }, nil)
            for stream in streams {
                guard let dictionary = CGPDFStreamGetDictionary(stream) else { return false }
                var kind: UnsafePointer<CChar>?
                var nested: CGPDFDictionaryRef?
                if CGPDFDictionaryGetName(dictionary, "Subtype", &kind), let kind, String(cString: kind) == "Image" {
                    let digest = autoreleasepool { () -> SHA256.Digest? in
                        var format = CGPDFDataFormat.raw
                        return (CGPDFStreamCopyData(stream, &format) as Data?).map { SHA256.hash(data: $0) }
                    }
                    guard let digest else { return false }
                    found.insert(digest)
                } else if CGPDFDictionaryGetDictionary(dictionary, "Resources", &nested), let nested {
                    guard collect(nested, into: &found, depth: depth + 1) else { return false }
                }
            }
            return true
        }
    }

    /// 两个回调都在当前线程同步执行。isCancelled 会按页反复调用；beforePublish 只在成品达标并核验后调用一次，
    /// 紧接着就发布，抛出错误则清理暂存文件，不留成品。
    static func export(_ inputs: [DeliveryInput], to destination: URL, parentIdentity: FileIdentity,
                       maxBytes: Int64?, compress: Bool, isCancelled: () -> Bool = { false },
                       beforePublish: () throws -> Void = {}, progress: (Double) -> Void) throws -> DeliveryExport {
        guard !inputs.isEmpty else { throw Problem(reason: L10n.text("请先添加交付材料")) }
        guard destination.isFileURL, MediaFileClassifier.isPDF(destination) else {
            throw Problem(reason: L10n.text("请使用 .pdf 文件名"))
        }
        let limit = maxBytes ?? Int64.max
        guard limit > 0 else { throw Problem(reason: L10n.text("体积上限须为正数，留空表示不限")) }
        func checkCancelled() throws {
            if isCancelled() { throw Problem(reason: L10n.text("已取消导出，没有生成文件")) }
        }
        try checkCancelled()
        try checkDestination(destination, parent: parentIdentity)

        // 每次从原件重新生成，只在实际超限后才降低图片质量。PDF 页始终直接插入。
        var attempts: [Compression?] = [nil]
        if compress, maxBytes != nil, inputs.contains(where: { MediaFileClassifier.isImage($0.url) }) {
            attempts += [Compression(quality: 0.85, longestSide: 2600),
                         Compression(quality: 0.72, longestSide: 2000),
                         Compression(quality: 0.55, longestSide: 1500)]
        }
        let folder = destination.deletingLastPathComponent()
        let photosOnly = inputs.allSatisfy { MediaFileClassifier.isImage($0.url) }
        let pageTotal = max(1, inputs.reduce(0) { $0 + $1.pages })
        // PDF 页每一档都相同，只读一次特征。
        var documentChecks: [Int: [PageCheck]] = [:]
        var smallest = Int64.max
        progress(0)
        for (index, compression) in attempts.enumerated() {
            func report(_ fraction: Double) {
                progress((Double(index) + fraction) / Double(attempts.count))
            }
            func writePages(to temporary: URL) throws -> [PageCheck]? {
                let output = PDFDocument()
                var photos: CGContext?
                if photosOnly {
                    try checkDestination(destination, parent: parentIdentity)
                    guard let context = CGContext(temporary as CFURL, mediaBox: nil, nil) else {
                        throw Problem(reason: L10n.text("没能写入合并后的 PDF"))
                    }
                    photos = context
                }
                defer { photos?.closePDF() }
                var checks: [PageCheck] = []
                var imageBytes: Int64 = 0
                var counted: Set<Set<SHA256.Digest>> = []
                for (offset, input) in inputs.enumerated() {
                    try checkCancelled()
                    try checkVersion(input)
                    try autoreleasepool {
                        if MediaFileClassifier.isPDF(input.url) {
                            let known = try appendDocument(input, to: output, known: documentChecks[offset]) { page in
                                try checkCancelled()
                                report(0.6 * Double(checks.count + page) / Double(pageTotal))
                            }
                            documentChecks[offset] = known
                            checks += known
                        } else {
                            let page = try appendImage(input, to: output, photos: photos, compression: compression)
                            checks.append(page.check)
                            // 内容相同的图像在成品里只存一份
                            if let digest = page.check.digest, counted.insert(digest).inserted { imageBytes += page.bytes }
                        }
                    }
                    report(0.6 * min(1, Double(checks.count) / Double(pageTotal)))
                    // 图片已经编码好，原样写进成品。单是图片就超限时，不必写完这一档再放弃。
                    if imageBytes > limit, index < attempts.count - 1 { return nil }
                }
                try checkDestination(destination, parent: parentIdentity)
                try checkCancelled()
                if photos == nil, !output.write(to: temporary) {
                    throw Problem(reason: L10n.text("没能写入合并后的 PDF"))
                }
                return checks
            }
            let result: DeliveryExport? = try autoreleasepool {
                do {
                    return try FileOps.staged(in: folder) { temporary in
                        // 写出时读入的图像会留在文档里，核验前释放。
                        guard let checks = try autoreleasepool(invoking: { try writePages(to: temporary) }) else { return nil }
                        try checkCancelled()
                        report(0.75)
                        let snapshot = try FileSnapshot(temporary, expected: nil)
                        let bytes = snapshot.identity.size
                        guard snapshot.identity.type == S_IFREG, bytes > 0 else {
                            throw Problem(reason: L10n.text("没能写入合并后的 PDF"))
                        }
                        // 超限的这一档不会发布，直接换下一档。
                        if bytes > limit {
                            try inputs.forEach(checkVersion)
                            smallest = min(smallest, bytes)
                            return nil
                        }
                        try verify(temporary, pages: checks) { page in
                            try checkCancelled()
                            report(0.75 + 0.24 * Double(page) / Double(checks.count))
                        }
                        // PDFKit 可能在写出时才读取页面，发布前再确认所有输入和产物。
                        try inputs.forEach(checkVersion)
                        try snapshot.validate(temporary)
                        try checkCancelled()
                        do { try beforePublish() } catch { throw Refused(reason: error) }
                        try FileOps.moveExclusive(from: temporary, to: destination, parentIdentity: parentIdentity)
                        guard let final = snapshot.relocated(to: destination) else {
                            throw Problem(reason: L10n.text("导出文件已变化，请检查「%@」", destination.path))
                        }
                        return DeliveryExport(output: FileOps.Output(url: destination, snapshot: final),
                                              pageCount: checks.count, bytes: bytes, compressed: compression != nil)
                    }
                } catch let refused as Refused {
                    throw refused.reason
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

    private static func checkOriginal(_ url: URL) throws {
        guard (try? url.resourceValues(forKeys: [.isAliasFileKey]))?.isAliasFile != true else {
            throw Problem(reason: L10n.text("这是替身或符号链接，请选择原件"))
        }
    }

    // MARK: - PDF 页

    private static func appendDocument(_ input: DeliveryInput, to output: PDFDocument, known: [PageCheck]?,
                                       eachPage: (Int) throws -> Void) throws -> [PageCheck] {
        let url = input.url
        let name = url.lastPathComponent
        try checkOriginal(url)
        guard let document = PDFDocument(url: url) else {
            throw Problem(reason: L10n.text("「%@」打不开，可能已经损坏", name))
        }
        guard !document.isLocked, !document.isEncrypted else {
            throw Problem(reason: L10n.text("「%@」已加密，请先解锁另存", name))
        }
        guard document.pageCount > 0, document.pageCount == input.pages, let content = document.documentRef else {
            throw Problem(reason: L10n.text("「%@」的页数已变化，请重新检查材料", name))
        }
        let checks = try known ?? pageChecks(url, content: content, count: document.pageCount, eachPage: eachPage)
        for index in 0..<document.pageCount {
            guard content.page(at: index + 1) != nil, let page = document.page(at: index) else {
                throw Problem(reason: L10n.text("读取 PDF 页面失败，没能合并"))
            }
            output.insert(page, at: output.pageCount)
            if index % 32 == 0 { try eachPage(document.pageCount) }
        }
        return checks
    }

    private static func pageChecks(_ url: URL, content: CGPDFDocument, count: Int,
                                   eachPage: (Int) throws -> Void) throws -> [PageCheck] {
        var checks: [PageCheck] = []
        checks.reserveCapacity(count)
        try readPages(url, count: count) { index, page in
            guard let source = content.page(at: index + 1) else {
                throw Problem(reason: L10n.text("读取 PDF 页面失败，没能合并"))
            }
            checks.append(PageCheck(page, source: source, picture: .file(url, index: index), isPhoto: false))
            try eachPage(index + 1)
        }
        return checks
    }

    /// PDFKit 读过文字的页会一直留着排版结果，长文档可达数百 MB。分段重新打开，读完一段就释放。
    private static func readPages(_ url: URL, count: Int, _ body: (Int, PDFPage) throws -> Void) throws {
        let step = max(32, count / 32)
        for start in stride(from: 0, to: count, by: step) {
            try autoreleasepool {
                guard let document = PDFDocument(url: url), !document.isLocked, document.pageCount == count else {
                    throw Problem(reason: L10n.text("读取 PDF 页面失败，没能合并"))
                }
                for index in start..<min(count, start + step) {
                    try autoreleasepool {
                        guard document.documentRef?.page(at: index + 1) != nil, let page = document.page(at: index) else {
                            throw Problem(reason: L10n.text("读取 PDF 页面失败，没能合并"))
                        }
                        try body(index, page)
                    }
                }
            }
        }
    }

    // MARK: - 图片页

    private static func appendImage(_ input: DeliveryInput, to output: PDFDocument, photos: CGContext?,
                                    compression: Compression?) throws -> (check: PageCheck, bytes: Int64) {
        let url = input.url
        try checkOriginal(url)
        guard MediaFileClassifier.isImage(url), input.pages == 1 else {
            throw Problem(reason: L10n.text("「%@」需要是 PDF 或单张静态图片", url.lastPathComponent))
        }
        let image = try imagePage(url, compression: compression)
        // 纯照片交付直接写到暂存 PDF，不让中间的单页文档和 JPEG 随页数累积。
        if let photos, let jpeg = image.jpeg {
            image.draw(in: photos)
            return (PageCheck(photo: url, compression: compression, paper: image.paper, jpeg: jpeg), Int64(jpeg.count))
        }
        guard let page = image.page(), let source = page.pageRef else {
            throw Problem(reason: L10n.text("「%@」解码失败", url.lastPathComponent))
        }
        let check = PageCheck(page, source: source, picture: .photo(url, compression), isPhoto: true)
        if let photos {
            // 无损图片需要先从单页 PDF 提取指纹，复用该页以免再次解码原图。
            var box = CGRect(origin: .zero, size: image.paper)
            photos.beginPage(mediaBox: &box)
            photos.drawPDFPage(source)
            photos.endPage()
        } else {
            output.insert(page, at: output.pageCount)
        }
        return (check, Int64(image.jpeg?.count ?? 0))
    }

    private static func imagePage(_ url: URL, compression: Compression?) throws -> Photo {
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
        let paper = CGSize(width: rotated ? height : width, height: rotated ? width : height)

        if let compression {
            let thumbnailOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: min(max(width, height), compression.longestSide),
                kCGImageSourceShouldCacheImmediately: true
            ]
            // 缩小像素数时仍保持原有纸张尺寸。每页只留编码后的字节，不把整张位图留到写盘。
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, thumbnailOptions as CFDictionary),
                  let jpeg = encodedJPEG(image, quality: compression.quality),
                  let encoded = jpegImage(jpeg) else { throw failed }
            return Photo(image: encoded, orientation: 1, paper: paper, jpeg: jpeg)
        }
        // JPEG 原样嵌入，只去掉附带信息，方向由页面坐标表示。
        if type == .jpeg, let clean = strippedJPEG(data), let image = jpegImage(clean),
           image.width == width, image.height == height {
            return Photo(image: image, orientation: orientation, paper: paper, jpeg: clean)
        }
        guard let image = CGImageSourceCreateImageAtIndex(source, index, options) else { throw failed }
        // PDF 不能直接放 HEIC、AVIF 等有损格式，展开成无损像素会膨胀许多倍，改存高质量 JPEG。
        if type == .jpeg || isLossy(type, data) {
            guard let jpeg = encodedJPEG(image, quality: 0.92), let encoded = jpegImage(jpeg) else { throw failed }
            return Photo(image: encoded, orientation: orientation, paper: paper, jpeg: jpeg)
        }
        return Photo(image: image, orientation: orientation, paper: paper, jpeg: nil)
    }

    private static func isLossy(_ type: UTType, _ data: Data) -> Bool {
        if type == .webP { return data.range(of: Data("VP8L".utf8)) == nil }
        return [UTType.heic, .heif].contains(type) || type.identifier == "public.avif"
    }

    /// JPEG 无透明通道，先铺白底。不带入原件的附带信息。
    private static func encodedJPEG(_ image: CGImage, quality: Double) -> Data? {
        autoreleasepool {
            let data = NSMutableData()
            guard let writer = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil),
                  let opaque = opaqueRGB(image) else { return nil }
            CGImageDestinationAddImage(writer, opaque, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            return CGImageDestinationFinalize(writer) ? data as Data : nil
        }
    }

    private static func opaqueRGB(_ image: CGImage) -> CGImage? {
        if image.bitsPerComponent == 8, image.colorSpace?.model == .rgb,
           image.colorSpace?.supportsOutput == true, !MediaOps.hasAlpha(image) { return image }
        let space = image.colorSpace.flatMap { $0.model == .rgb && $0.supportsOutput ? $0 : nil } ?? CGColorSpaceCreateDeviceRGB()
        let pixels = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        guard let bitmap = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                     bytesPerRow: 0, space: space,
                                     bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        bitmap.setFillColor(gray: 1, alpha: 1)
        bitmap.fill(pixels)
        bitmap.draw(image, in: pixels)
        return bitmap.makeImage()
    }

    private static func jpegImage(_ data: Data) -> CGImage? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        return CGImageSourceCreateWithData(data as CFData, options).flatMap { CGImageSourceCreateImageAtIndex($0, 0, options) }
    }

    /// Quartz 会把 JPEG 来源的图像原样写入，转向只改坐标，不重新编码。
    private struct Photo {
        let image: CGImage
        let orientation: Int
        let paper: CGSize
        let jpeg: Data?

        func page() -> PDFPage? {
            let data = NSMutableData()
            guard let consumer = CGDataConsumer(data: data),
                  let context = CGContext(consumer: consumer, mediaBox: nil, nil) else { return nil }
            draw(in: context)
            context.closePDF()
            return PDFDocument(data: data as Data)?.page(at: 0)
        }

        func draw(in context: CGContext) {
            var box = CGRect(origin: .zero, size: paper)
            context.beginPage(mediaBox: &box)
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(box)
            let (w, h) = (paper.width, paper.height)
            let turn: CGAffineTransform = switch orientation {
            case 2: CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: w, ty: 0)
            case 3: CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: w, ty: h)
            case 4: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: h)
            case 5: CGAffineTransform(a: 0, b: -1, c: -1, d: 0, tx: w, ty: h)
            case 6: CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: h)
            case 7: CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0)
            case 8: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: w, ty: 0)
            default: .identity
            }
            context.concatenate(turn)
            let swapped = (5...8).contains(orientation)
            context.draw(image, in: CGRect(x: 0, y: 0, width: swapped ? h : w, height: swapped ? w : h))
            context.endPage()
        }
    }

    /// 不重新编码，去掉 JPEG 里的拍摄位置、作者、说明、缩略图和附属图像，只留解码和颜色所需的段。
    /// 结构读不懂时返回 nil，由调用方重新编码。
    private static func strippedJPEG(_ data: Data) -> Data? {
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> Data? in
            guard let base = bytes.baseAddress, bytes.count > 4, bytes[0] == 0xFF, bytes[1] == 0xD8 else { return nil }
            var clean = Data(capacity: bytes.count)
            clean.append(contentsOf: [0xFF, 0xD8])
            var offset = 2
            while offset + 1 < bytes.count {
                guard bytes[offset] == 0xFF else { return nil }
                let marker = bytes[offset + 1]
                if marker == 0xFF { offset += 1; continue } // 填充字节
                if marker == 0xD9 { // 之后可能还有带自己拍摄信息的附属图像或视频
                    clean.append(contentsOf: [0xFF, 0xD9])
                    return clean
                }
                guard offset + 4 <= bytes.count else { return nil }
                let length = Int(bytes[offset + 2]) << 8 | Int(bytes[offset + 3])
                var end = offset + 2 + length
                guard marker >= 0xC0, !(0xD0...0xD8).contains(marker), length >= 2, end <= bytes.count else { return nil }
                if marker == 0xDA { // 图像数据到下一个真正的标记为止
                    while true {
                        guard end < bytes.count, let next = memchr(base + end, 0xFF, bytes.count - end) else { return nil }
                        end = UnsafeRawPointer(next) - base
                        guard end + 1 < bytes.count else { return nil }
                        let following = bytes[end + 1]
                        if following == 0 || (0xD0...0xD7).contains(following) { end += 2 } else { break }
                    }
                }
                func starts(_ tag: String) -> Bool { bytes[(offset + 4)..<(offset + 2 + length)].starts(with: tag.utf8) }
                let keep = switch marker {
                case 0xE0: starts("JFIF\0") && length == 16 // 更长的带有缩略图
                case 0xE2: starts("ICC_PROFILE\0")
                case 0xEE: starts("Adobe")
                case 0xE1...0xEF, 0xFE: false
                default: true
                }
                if keep { clean.append(contentsOf: bytes[offset..<end]) }
                offset = end
            }
            return nil
        }
    }

    // MARK: - 核验

    /// 同尺寸且单凭指纹不能认定的页需要绘制比对。绘制小图也可能解码整张扫描件，大批量时均匀抽取最多 16 页。
    private static func pictureChecks(_ pages: [PageCheck], uses: [Set<SHA256.Digest>: Int]) -> Set<Int> {
        // macOS 14 的 CGSize 尚不支持直接作为字典键。
        struct PageSize: Hashable {
            let width: CGFloat
            let height: CGFloat
        }
        func size(_ index: Int) -> PageSize {
            let value = pages[index].size
            return PageSize(width: value.width, height: value.height)
        }
        let pictures = pages.indices.filter { pages[$0].text.isEmpty && !pages[$0].isSettled(uses) }
        let counts = Dictionary(grouping: pictures, by: size).mapValues(\.count)
        let candidates = pictures.filter { (counts[size($0)] ?? 0) > 1 }
        let limit = 16
        guard candidates.count > limit else { return Set(candidates) }
        return Set((0..<limit).map { candidates[$0 * (candidates.count - 1) / (limit - 1)] })
    }

    private static func verify(_ url: URL, pages: [PageCheck], eachPage: (Int) throws -> Void) throws {
        guard let document = PDFDocument(url: url), !document.isLocked,
              document.pageCount == pages.count, !pages.isEmpty,
              let content = CGPDFDocument(url as CFURL), content.numberOfPages == pages.count else {
            throw Problem(reason: L10n.text("合并后的页数不对，已取消"))
        }
        let uses = Dictionary(pages.compactMap(\.digest).map { ($0, 1) }, uniquingKeysWith: +)
        let pictures = pictureChecks(pages, uses: uses)
        try readPages(url, count: pages.count) { index, page in
            guard let source = content.page(at: index + 1),
                  pages[index].matches(page, source: source,
                                       picture: pictures.contains(index) ? .file(url, index: index) : nil, uses: uses) else {
                throw Problem(reason: L10n.text("导出文件的第 %@ 页与材料不符，已取消", index + 1))
            }
            try eachPage(index + 1)
        }
    }

#if CORE_TESTS
    /// 供测试确认错页会被拒绝，和导出时用同一套核验。
    static func verify(_ copy: URL, against original: URL) throws {
        guard let content = CGPDFDocument(original as CFURL) else { throw Problem.gone }
        let pages = try pageChecks(original, content: content, count: content.numberOfPages) { _ in }
        try verify(copy, pages: pages) { _ in }
    }
#endif
}
