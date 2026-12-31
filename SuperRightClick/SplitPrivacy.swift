import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 发出前提醒材料里可能带有的位置、作者、批注等信息。只读原件，在后台调用；提示只说类别，不显示具体内容。
struct SplitPrivacy {
    // 同一材料可以在一版合并、另一版作为附件，两个结果各自按文件版本核对。
    private struct Key: Hashable {
        let id: UUID
        let included: Bool
    }
    private let chinese = L10n.isChinese
    private var checked: [Key: (url: URL, version: FileIdentity.Version, notes: [String])] = [:]

    /// 只返回有提示的材料。included 为 true 时按合并后仍会留下的内容提示，为 false 时按原样带出的整个文件提示。
    mutating func inspect(_ items: [DeliveryItem]) -> [UUID: [String]] {
        if chinese != L10n.isChinese { self = SplitPrivacy() }
        var result: [UUID: [String]] = [:]
        for item in items {
            guard let url = item.url else { continue }
            let key = Key(id: item.id, included: item.included)
            let notes: [String]
            if let prior = checked[key], prior.url == url,
               item.version?.unchangedContent(comparedTo: prior.version) == true {
                notes = prior.notes
            } else {
                notes = autoreleasepool { item.included ? Self.mergedNotes(url) : Self.separateNotes(url) }
                if let version = item.version { checked[key] = (url, version, notes) }
            }
            if !notes.isEmpty { result[item.id] = notes }
        }
        return result
    }

    /// 图片合并时只写入画面，附带信息由导出器去掉。PDF 的作者和内嵌文件不会带入，批注、表单和页内照片会保留。
    private static func mergedNotes(_ url: URL) -> [String] {
        guard MediaFileClassifier.isPDF(url) else { return [] }
        guard let traits = PDFTraits(url) else { return [unreadable] }
        var notes: [String] = []
        if traits.hasComments { notes.append(L10n.text("批注合并后仍会保留，可能含批注人和修改意见")) }
        if traits.hasFormValues { notes.append(L10n.text("表单里已填的内容合并后仍会保留")) }
        if traits.isSigned { notes.append(L10n.text("含电子签名，合并后签名图样可能仍会显示")) }
        if traits.photos.hasLocation { notes.append(L10n.text("PDF 里的照片可能带有拍摄位置，合并后仍会保留")) }
        if traits.photos.hasCredits { notes.append(L10n.text("PDF 里的照片可能带有作者或说明，合并后仍会保留")) }
        if traits.isIncomplete { notes.append(incomplete) }
        return notes
    }

    private static func separateNotes(_ url: URL) -> [String] {
        var notes: [String] = []
        if MediaFileClassifier.isPDF(url) {
            guard let traits = PDFTraits(url) else { return [unreadable] }
            if traits.hasCredits { notes.append(L10n.text("PDF 带有作者、说明或关键词，会随原件带出")) }
            if traits.hasComments { notes.append(L10n.text("PDF 带有批注，会随原件带出")) }
            if traits.hasFormValues { notes.append(L10n.text("PDF 表单里已填的内容会随原件带出")) }
            if traits.isSigned { notes.append(L10n.text("含电子签名，签名人信息会随原件带出")) }
            if traits.hasFiles { notes.append(L10n.text("PDF 里内嵌了其他文件，请打开核对")) }
            if traits.photos.hasLocation { notes.append(L10n.text("PDF 里的照片可能带有拍摄位置，会随原件带出")) }
            if traits.photos.hasCredits { notes.append(L10n.text("PDF 里的照片可能带有作者或说明，会随原件带出")) }
            if traits.isIncomplete { notes.append(incomplete) }
        } else if MediaFileClassifier.isImage(url) {
            let options = [kCGImageSourceShouldCache: false] as CFDictionary
            guard let source = CGImageSourceCreateWithURL(url as CFURL, options),
                  let traits = PhotoTraits(source) else { return [unreadable] }
            if traits.hasLocation { notes.append(L10n.text("照片带有拍摄位置，会随原件带出")) }
            if traits.hasCredits { notes.append(L10n.text("照片带有作者、版权或说明，会随原件带出")) }
        } else {
            guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .contentTypeKey]) else { return [unreadable] }
            if values.isDirectory == true {
                notes.append(L10n.text("没有检查文件夹里的内容，请人工核对"))
            } else if values.contentType.map({ $0.conforms(to: .text) && !$0.conforms(to: .rtf) }) != true {
                notes.append(L10n.text("查不到这类文件是否带有作者、批注或修订记录，请人工核对"))
            }
        }
        if hasFinderComment(url) { notes.append(L10n.text("带有访达注释，会随原件带出")) }
        return notes
    }

    private static var unreadable: String { L10n.text("读不出附带信息，请人工核对") }
    private static var incomplete: String { L10n.text("没能查完整份 PDF，请人工核对") }

    private static func hasFinderComment(_ url: URL) -> Bool {
        let name = "com.apple.metadata:kMDItemFinderComment"
        return url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return false }
            let size = getxattr(path, name, nil, 0, 0, 0)
            guard size > 0 else { return false }
            var data = Data(count: size)
            let read = data.withUnsafeMutableBytes { getxattr(path, name, $0.baseAddress, size, 0, 0) }
            guard read == size else { return true }
            let value = try? PropertyListSerialization.propertyList(from: data, format: nil)
            return (value as? String)?.isEmpty != true
        }
    }
}

// MARK: - 照片

/// 相机型号、拍摄时间等几乎每张照片都有，不算在内。
private struct PhotoTraits {
    private(set) var hasLocation = false
    private(set) var hasCredits = false

    init() {}

    /// 读不出任何一帧的信息时返回 nil。
    init?(_ source: CGImageSource) {
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { return nil }
        for index in 0..<count where !(hasLocation && hasCredits) {
            let isReadable = autoreleasepool { () -> Bool in
                guard let info = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
                      info[kCGImagePropertyPixelWidth] != nil else { return false }
                if let gps = info[kCGImagePropertyGPSDictionary] as? [CFString: Any],
                   gps[kCGImagePropertyGPSLatitude] != nil || gps[kCGImagePropertyGPSDestLatitude] != nil { hasLocation = true }
                // EXIF、IPTC 和 XMP 在这里统一成 XMP 的写法
                if let metadata = CGImageSourceCopyMetadataAtIndex(source, index, nil) { read(metadata) }
                return true
            }
            guard isReadable else { return nil }
        }
    }

    mutating func read(_ metadata: CGImageMetadata) {
        func has(_ paths: [String]) -> Bool {
            paths.contains { path in
                CGImageMetadataCopyTagWithPath(metadata, nil, path as CFString)
                    .flatMap(CGImageMetadataTagCopyValue).map(Self.isMeaningful) == true
            }
        }
        if has(["exif:GPSLatitude", "exif:GPSDestLatitude", "Iptc4xmpCore:Location", "photoshop:City",
                "Iptc4xmpExt:LocationCreated", "Iptc4xmpExt:LocationShown"]) { hasLocation = true }
        if has(["dc:creator", "tiff:Artist", "dc:rights", "tiff:Copyright", "dc:description", "tiff:ImageDescription",
                "exif:UserComment", "dc:subject", "photoshop:CaptionWriter", "aux:OwnerName", "exifEX:CameraOwnerName",
                "Iptc4xmpExt:PersonInImage", "mwg-rs:Regions/mwg-rs:RegionList[0]/mwg-rs:Name"]) { hasCredits = true }
    }

    mutating func formUnion(_ other: PhotoTraits) {
        hasLocation = hasLocation || other.hasLocation
        hasCredits = hasCredits || other.hasCredits
    }

    /// 截图和部分相机会自动写入固定的说明，不必提醒。
    private static func isMeaningful(_ value: CFTypeRef) -> Bool {
        if let text = value as? String {
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
            return !text.isEmpty && !["Screenshot", "OLYMPUS DIGITAL CAMERA", "SONY DSC"].contains(text)
        }
        func nested(_ item: Any) -> Bool {
            let item = item as CFTypeRef
            guard CFGetTypeID(item) == CGImageMetadataTagGetTypeID() else { return isMeaningful(item) }
            return CGImageMetadataTagCopyValue(item as! CGImageMetadataTag).map(isMeaningful) == true
        }
        if let items = value as? [Any] { return items.contains(where: nested) }
        if let items = value as? [String: Any] { return items.values.contains(where: nested) }
        return true
    }
}

// MARK: - PDF

/// 只读底层字典，不创建 PDFKit 页面、批注或外观图像。
private struct PDFTraits {
    private(set) var hasCredits = false
    private(set) var hasComments = false
    private(set) var hasFormValues = false
    private(set) var isSigned = false
    private(set) var hasFiles = false
    private(set) var photos = PhotoTraits()
    /// 加密、损坏或条目过多，没有查完
    private(set) var isIncomplete = false
    private var remainingEntries = 100_000

    init?(_ url: URL) {
        guard let document = CGPDFDocument(url as CFURL), document.numberOfPages > 0 || !document.isUnlocked else { return nil }
        // 加密文件里的照片数据不能直接查看
        isIncomplete = document.isEncrypted
        guard document.isUnlocked else { return }
        if let info = document.info {
            hasCredits = ["Author", "Subject", "Keywords"].contains { Self.hasText(info, $0) }
        }
        if let catalog = document.catalog { readCatalog(catalog) }
        for number in 1...document.numberOfPages {
            guard takeEntry() else { break }
            autoreleasepool {
                guard let page = document.page(at: number)?.dictionary else { isIncomplete = true; return }
                readAnnotations(page)
            }
        }
        if !document.isEncrypted { readPhotos(url) }
    }

    private mutating func readCatalog(_ catalog: CGPDFDictionaryRef) {
        var stream: CGPDFStreamRef?
        var format = CGPDFDataFormat.raw
        if CGPDFDictionaryGetStream(catalog, "Metadata", &stream), let stream,
           let data = CGPDFStreamCopyData(stream, &format), let metadata = CGImageMetadataCreateFromXMPData(data) {
            var described = PhotoTraits()
            described.read(metadata)
            hasCredits = hasCredits || described.hasCredits
        }
        if let names = Self.dictionary(catalog, "Names"), let files = Self.dictionary(names, "EmbeddedFiles") {
            hasFiles = ["Names", "Kids"].contains { Self.array(files, $0).map(CGPDFArrayGetCount) ?? 0 > 0 }
        }
        if let form = Self.dictionary(catalog, "AcroForm"), let fields = Self.array(form, "Fields") {
            readFields(fields, isSignature: false, depth: 0)
        }
    }

    private mutating func readFields(_ fields: CGPDFArrayRef, isSignature: Bool, depth: Int) {
        guard depth < 32 else { isIncomplete = true; return }
        for index in 0..<CGPDFArrayGetCount(fields) {
            guard takeEntry() else { return }
            var field: CGPDFDictionaryRef?
            guard CGPDFArrayGetDictionary(fields, index, &field), let field else { isIncomplete = true; continue }
            let isSignature = Self.name(field, "FT").map { $0 == "Sig" } ?? isSignature
            readValue(field, isSignature: isSignature)
            if let kids = Self.array(field, "Kids") { readFields(kids, isSignature: isSignature, depth: depth + 1) }
        }
    }

    private mutating func readAnnotations(_ page: CGPDFDictionaryRef) {
        guard let annotations = Self.array(page, "Annots") else { return }
        for index in 0..<CGPDFArrayGetCount(annotations) {
            guard takeEntry() else { return }
            var annotation: CGPDFDictionaryRef?
            guard CGPDFArrayGetDictionary(annotations, index, &annotation), let annotation,
                  let type = Self.name(annotation, "Subtype") else { continue }
            switch type {
            case "Widget": // 有些控件不在表单树里，沿父字段再查一次
                var field: CGPDFDictionaryRef? = annotation
                var chain: [CGPDFDictionaryRef] = []
                while let current = field, chain.count < 32 {
                    chain.append(current)
                    field = Self.dictionary(current, "Parent")
                }
                if field != nil { isIncomplete = true }
                let isSignature = chain.lazy.compactMap { Self.name($0, "FT") }.first == "Sig"
                for field in chain { readValue(field, isSignature: isSignature) }
            case "FileAttachment":
                hasFiles = true
                hasComments = true
            case "Text", "FreeText", "Line", "Square", "Circle", "Polygon", "PolyLine", "Highlight", "Underline",
                 "Squiggly", "StrikeOut", "Stamp", "Caret", "Ink", "Sound", "Redact":
                hasComments = true
            default: // 链接、弹出框、印刷标记等
                break
            }
        }
    }

    /// 空白表单和未勾选的选项不算已填。PDFKit 合并时会把填写值也存成默认值，不能靠比较默认值排除。
    private mutating func readValue(_ field: CGPDFDictionaryRef, isSignature: Bool) {
        if isSignature {
            if let value = Self.dictionary(field, "V"), Self.array(value, "ByteRange") != nil { isSigned = true }
            return
        }
        guard !hasFormValues else { return }
        var stream: CGPDFStreamRef?
        if let choice = Self.name(field, "V") {
            hasFormValues = choice != "Off"
        } else if let text = Self.text(field, "V") {
            hasFormValues = !text.isEmpty
        } else if let choices = Self.array(field, "V") {
            hasFormValues = CGPDFArrayGetCount(choices) > 0
        } else {
            hasFormValues = CGPDFDictionaryGetStream(field, "V", &stream)
        }
    }

    /// JPEG 在 PDF 里一般原样存放，直接从文件里找出每张的开头来读，不必逐页取出整张图。
    /// 分块读取，不映射文件，避免检查途中原件被截短而崩溃。
    private mutating func readPhotos(_ url: URL) {
        let chunk = 4 << 20, header = 1 << 20
        let descriptor = open(url.path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { isIncomplete = true; return }
        defer { close(descriptor) }
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: chunk + header, alignment: 16)
        defer { buffer.deallocate() }
        let mark: [UInt8] = [0xFF, 0xD8, 0xFF]
        var position: off_t = 0
        while !(photos.hasLocation && photos.hasCredits) {
            var count = 0
            while count < chunk + header {
                let read = pread(descriptor, buffer + count, chunk + header - count, position + off_t(count))
                if read < 0, errno == EINTR { continue }
                guard read >= 0 else { isIncomplete = true; return }
                if read == 0 { break }
                count += read
            }
            // 多读的部分留给开头落在本块末尾的照片，下一块从那里继续
            let isLast = count < chunk + header
            let end = isLast ? count : chunk
            var offset = 0
            while offset < end, let found = memmem(buffer + offset, count - offset, mark, mark.count) {
                let start = UnsafeRawPointer(found) - UnsafeRawPointer(buffer)
                guard start < end else { break }
                guard takeEntry() else { return }
                autoreleasepool {
                    let bytes = (buffer + start).assumingMemoryBound(to: UInt8.self)
                    guard let data = CFDataCreateWithBytesNoCopy(nil, bytes, min(header, count - start), kCFAllocatorNull),
                          let source = CGImageSourceCreateWithData(data, [kCGImageSourceShouldCache: false] as CFDictionary),
                          let found = PhotoTraits(source) else { return }
                    photos.formUnion(found)
                }
                offset = start + mark.count
            }
            if isLast { return }
            position += off_t(chunk)
        }
    }

    private mutating func takeEntry() -> Bool {
        guard remainingEntries > 0 else { isIncomplete = true; return false }
        remainingEntries -= 1
        return true
    }

    private static func dictionary(_ source: CGPDFDictionaryRef, _ key: String) -> CGPDFDictionaryRef? {
        var result: CGPDFDictionaryRef?
        return CGPDFDictionaryGetDictionary(source, key, &result) ? result : nil
    }

    private static func array(_ source: CGPDFDictionaryRef, _ key: String) -> CGPDFArrayRef? {
        var result: CGPDFArrayRef?
        return CGPDFDictionaryGetArray(source, key, &result) ? result : nil
    }

    private static func name(_ source: CGPDFDictionaryRef, _ key: String) -> String? {
        var result: UnsafePointer<CChar>?
        return CGPDFDictionaryGetName(source, key, &result) ? result.map { String(cString: $0) } : nil
    }

    private static func text(_ source: CGPDFDictionaryRef, _ key: String) -> String? {
        var result: CGPDFStringRef?
        guard CGPDFDictionaryGetString(source, key, &result), let result else { return nil }
        return CGPDFStringCopyTextString(result) as String?
    }

    private static func hasText(_ source: CGPDFDictionaryRef, _ key: String) -> Bool {
        text(source, key)?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }
}

// MARK: - 体积

enum SplitBudget {
    /// 未压缩图片时，合并 PDF 与独立附件的合计字节估计。只按文件大小和格式推算，实际上限仍由导出时检查。
    static func estimate(_ review: DeliveryReview) -> Int64 {
        var total: Int64 = 0
        var pages: Int64 = 0
        for row in review.rows {
            guard let url = row.item.url, let identity = row.item.version?.identity,
                  identity.type == S_IFREG else { continue }
            let bytes: Int64
            if !row.item.included {
                bytes = identity.size
            } else {
                guard row.pages > 0 else { continue }
                pages = sum(pages, Int64(row.pages))
                let projected = Double(identity.size) * growth(url)
                bytes = Int64(exactly: projected.rounded(.down)) ?? .max
            }
            total = sum(total, bytes)
        }
        // 每页的页面对象和目录项
        guard pages <= (Int64.max - 1_000) / 500 else { return .max }
        return pages == 0 ? total : sum(total, 1_000 + pages * 500)
    }

    /// 合并时 PDF 和 JPEG 基本保持原大小。HEIC 等转成高质量 JPEG 会变大，无损图片按 PDF 的方式重新压缩。
    private static func growth(_ url: URL) -> Double {
        switch url.pathExtension.lowercased() {
        case "heic", "heif", "heics", "avif", "webp": return 2.5
        case "png", "apng", "gif": return 1.4
        case "tiff", "tif", "bmp": return 0.6
        default: return 1
        }
    }

    private static func sum(_ first: Int64, _ second: Int64) -> Int64 {
        let (value, overflow) = first.addingReportingOverflow(second)
        return overflow ? .max : value
    }
}
