import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// 交付清单的检查和换件比较。会读取文件内容，只在后台调用，不改动原件。
enum DeliveryInspector {
    static func inspect(_ items: [DeliveryItem], previous: DeliveryReview?) -> DeliveryReview {
        var review = DeliveryReview()
        for item in items {
            autoreleasepool {
                var row = DeliveryRow(item: item)
                do {
                    try check(&row)
                } catch {
                    let problem = Problem(error)
                    row.error = problem.reason
                    if problem.isGone, item.required { review.missingCount += 1 }
                }
                review.rows.append(row)
            }
        }
        for index in review.rows.indices where review.rows[index].pages > 0 {
            let first = review.pageCount + 1
            review.pageCount += review.rows[index].pages
            review.rows[index].range = first...review.pageCount
            review.totalBytes += review.rows[index].size
        }
        compareSources(&review.rows)
        if let previous { markChanges(&review.rows, since: previous.rows) }
        return review
    }

    // MARK: - 单项检查

    private static func check(_ row: inout DeliveryRow) throws {
        guard let url = row.item.url else {
            guard row.item.required else { return }
            throw Problem(reason: L10n.text("缺少必需材料"), isGone: true)
        }
        let found = try FileIdentity.version(of: url)
        if let expected = row.item.expected, !found.identity.unchangedContent(comparedTo: expected) {
            throw Problem(reason: L10n.text("文件和选中时不一样了，请重新选择"))
        }
        let approved = row.item.version
        if let approved, !found.unchangedContent(comparedTo: approved) {
            // 只有 ctime 变了，多半是打开过或加了标签。仍由用户确认，但不说成内容被改
            throw Problem(reason: found.identity.unchangedContent(comparedTo: approved.identity)
                ? L10n.text("文件属性有变动（打开或加标签也会触发），请重新选择确认")
                : L10n.text("文件加入清单后有改动，请重新选择"))
        }
        row.item.version = found
        guard (try? url.resourceValues(forKeys: [.isAliasFileKey]))?.isAliasFile != true else {
            throw Problem(reason: L10n.text("这是替身或符号链接，请选择原件"))
        }
        guard row.item.included else { return }
        guard found.identity.type == S_IFREG, MediaFileClassifier.isPDF(url) || MediaFileClassifier.isImage(url) else {
            throw Problem(reason: L10n.text("只能合并 PDF 和图片，请换一份文件，或改为单独保留原件"))
        }

        if approved != nil, let known = cached(found, isPDF: MediaFileClassifier.isPDF(url)) {
            (row.pages, row.warning) = known
            return
        }

        // 先读一个字节：分清没有权限和文件损坏，也让 iCloud 里的文件下载完，再记录版本
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        _ = try handle.read(upToCount: 1)
        let version = try FileIdentity.version(of: url)
        let content = Result { try MediaFileClassifier.isPDF(url) ? readPDF(url) : readImage(url) }
        guard version.identity.unchangedContent(comparedTo: found.identity),
              try FileIdentity.version(of: url).unchangedContent(comparedTo: version) else {
            row.item.version = approved
            throw Problem(reason: L10n.text("检查时文件有变动，请重新检查"))
        }
        row.item.version = version
        let result = try content.get()
        (row.pages, row.warning) = result
        cacheLock.lock()
        if cache.count >= 10_000 { cache.removeAll() }
        cache[ContentKey(version, isPDF: MediaFileClassifier.isPDF(url))] = result
        cacheLock.unlock()
    }

    /// 换序、改必填都会整份重查。文件一点没变时沿用读出的页数，不再解码。
    private struct ContentKey: Hashable {
        let source: Source
        let size, mtimeSec, mtimeNsec: Int64
        let ctimeSec, ctimeNsec: Int
        let isPDF: Bool

        init(_ version: FileIdentity.Version, isPDF: Bool) {
            source = Source(version.identity)
            (size, mtimeSec, mtimeNsec) = (version.identity.size, version.identity.mtimeSec, version.identity.mtimeNsec)
            (ctimeSec, ctimeNsec) = (version.changed.tv_sec, version.changed.tv_nsec)
            self.isPDF = isPDF
        }
    }

    private static let cacheLock = NSLock()
    private static var cache: [ContentKey: (pages: Int, warning: String?)] = [:]

    private static func cached(_ version: FileIdentity.Version, isPDF: Bool) -> (pages: Int, warning: String?)? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return cache[ContentKey(version, isPDF: isPDF)]
    }

    private static func readPDF(_ url: URL) throws -> (pages: Int, warning: String?) {
        guard let document = PDFDocument(url: url) else {
            throw Problem(reason: L10n.text("打不开或没有页面，请重新获取这份文件"))
        }
        // 只限制复制或编辑的 PDF 不用密码也能打开，但同样算加密，不替用户解除限制
        guard !document.isEncrypted, !document.isLocked else {
            throw Problem(reason: L10n.text("PDF 已加密，请解锁另存后再选用，或改为单独保留原件"))
        }
        guard document.pageCount > 0, let content = document.documentRef else {
            throw Problem(reason: L10n.text("打不开或没有页面，请重新获取这份文件"))
        }
        // PDFKit 对缺失的页也会给出空白页，要看底层的页是否存在
        for number in 1...document.pageCount where content.page(at: number) == nil {
            throw Problem(reason: L10n.text("第 %@ 页读不出来，文件可能已经损坏", number))
        }
        return (document.pageCount, isSigned(content)
            ? L10n.text("含电子签名，合并后的副本无法再验证签名，请核对原件，或改为单独保留原件") : nil)
    }

    /// 只认填了签名数据的签名栏，空白签名栏不算。不判断签名是否有效。
    private static func isSigned(_ document: CGPDFDocument) -> Bool {
        var form: CGPDFDictionaryRef?
        var fields: CGPDFArrayRef?
        guard let catalog = document.catalog, CGPDFDictionaryGetDictionary(catalog, "AcroForm", &form), let form,
              CGPDFDictionaryGetArray(form, "Fields", &fields), let fields else { return false }
        var remaining = 20_000 // 损坏的表单可能循环引用
        func containsSignature(_ fields: CGPDFArrayRef, inherited: Bool, depth: Int) -> Bool {
            guard depth < 32 else { return false }
            for index in 0..<CGPDFArrayGetCount(fields) {
                remaining -= 1
                guard remaining > 0 else { return false }
                var field: CGPDFDictionaryRef?
                guard CGPDFArrayGetDictionary(fields, index, &field), let field else { continue }
                var type: UnsafePointer<CChar>?
                let isSignature = CGPDFDictionaryGetName(field, "FT", &type)
                    ? type.map { String(cString: $0) } == "Sig" : inherited
                var value: CGPDFDictionaryRef?
                var signedBytes: CGPDFArrayRef?
                if isSignature, CGPDFDictionaryGetDictionary(field, "V", &value), let value,
                   CGPDFDictionaryGetArray(value, "ByteRange", &signedBytes) { return true }
                var kids: CGPDFArrayRef?
                if CGPDFDictionaryGetArray(field, "Kids", &kids), let kids,
                   containsSignature(kids, inherited: isSignature, depth: depth + 1) { return true }
            }
            return false
        }
        return containsSignature(fields, inherited: false, depth: 0)
    }

    private static func readImage(_ url: URL) throws -> (pages: Int, warning: String?) {
        let data = try Data(contentsOf: url)
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options), CGImageSourceGetCount(source) > 0,
              let type = (CGImageSourceGetType(source) as String?).flatMap(UTType.init), type.conforms(to: .image),
              CGImageSourceCreateThumbnailAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: 64,
              ] as CFDictionary) != nil else {
            throw Problem(reason: L10n.text("图片打不开，可能已经损坏"))
        }
        if MediaFileClassifier.singleImageSkipReason(source) != nil {
            throw Problem(reason: L10n.text("含 %@ 页或帧，合并只会保留一页，请先转成 PDF，或改为单独保留原件",
                                            CGImageSourceGetCount(source)))
        }
        guard !data.withUnsafeBytes({ isTruncated($0, type: type) }) else {
            throw Problem(reason: L10n.text("图片不完整，可能没有下载完，请重新获取"))
        }
        return (1, nil)
    }

    /// 系统会把没下载完的图片当成完整图片，缺的部分留空。这里按格式核对结尾，其他格式由系统拒绝。
    /// 长度来自文件，可能是任意值，一律先和剩余字节数比较，再往前移动。
    static func isTruncated(_ bytes: UnsafeRawBufferPointer, type: UTType) -> Bool {
        func number(at offset: Int, count: Int) -> Int? {
            guard offset >= 0, offset + count <= bytes.count else { return nil }
            return bytes[offset..<offset + count].reduce(0) { $0 << 8 | Int($1) }
        }
        switch type {
        case .png:
            var offset = 8
            while let length = number(at: offset, count: 4), let name = number(at: offset + 4, count: 4) {
                guard length <= bytes.count - offset - 12 else { return true }
                if name == 0x4945_4E44 { return false } // IEND
                offset += 12 + length
            }
            return true
        case .jpeg:
            var offset = 2
            while let marker = number(at: offset, count: 2) {
                switch marker {
                case 0xFFD9: return false
                case 0xFF01, 0xFFD0...0xFFD8: offset += 2
                case 0xFF02...0xFFFE:
                    guard let length = number(at: offset + 2, count: 2) else { return true }
                    offset += 2 + length
                default: // 图像数据或填充字节，跳到下一个 0xFF
                    offset += 1
                    guard let base = bytes.baseAddress,
                          let next = memchr(base + offset, 0xFF, bytes.count - offset) else { return true }
                    offset = UnsafeRawPointer(next) - base
                }
            }
            return true
        case .webP:
            guard let size = number(at: 4, count: 4) else { return true }
            return Int(UInt32(size).byteSwapped) + 8 > bytes.count
        case .bmp:
            guard let size = number(at: 2, count: 4) else { return true }
            return Int(UInt32(size).byteSwapped) > bytes.count
        default:
            guard number(at: 4, count: 4) == 0x6674_7970 else { return false } // ftyp：HEIC、AVIF
            var offset = 0
            while offset < bytes.count {
                guard var length = number(at: offset, count: 4) else { return true }
                if length == 0 { return false } // 一直到文件末尾
                if length == 1 { // 8 字节长度。读入内存的图片到不了 4GB，高位不为零就是坏数据
                    guard number(at: offset + 8, count: 4) == 0,
                          let low = number(at: offset + 12, count: 4) else { return true }
                    length = low
                }
                guard length >= 8, length <= bytes.count - offset else { return true }
                offset += length
            }
            return false
        }
    }

    // MARK: - 项目之间

    /// 同一个 inode 就是同一个文件，不论路径写法或硬链接
    private struct Source: Hashable {
        let volume: dev_t
        let inode: ino_t
        let birthSec, birthNsec: Int64

        init(_ identity: FileIdentity) {
            (volume, inode) = (identity.volume, identity.inode)
            (birthSec, birthNsec) = (identity.birthSec, identity.birthNsec)
        }
    }

    private static func compareSources(_ rows: inout [DeliveryRow]) {
        let sources = rows.map { row in row.item.version.map { Source($0.identity) } }
        let names = rows.map { $0.item.url?.lastPathComponent.precomposedStringWithCanonicalMapping.lowercased() ?? "" }
        var first: [Source: Int] = [:]
        var firstMerged: [Source: Int] = [:]
        var owners: [String: Set<Source>] = [:]
        var namesakes: [String: [Int]] = [:] // 每个不同文件只记第一次出现的行
        for index in rows.indices {
            guard let source = sources[index] else { continue }
            if owners[names[index], default: []].insert(source).inserted {
                namesakes[names[index], default: []].append(index)
            }
            let merged = rows[index].item.included ? firstMerged[source] : nil
            if let earlier = merged ?? first[source] {
                let isSamePath = rows[earlier].item.url?.standardizedFileURL.path
                    == rows[index].item.url?.standardizedFileURL.path
                let text = isSamePath ? L10n.text("和第 %@ 项重复，是同一个文件", earlier + 1)
                    : L10n.text("和第 %@ 项重复，是同一个文件的另一个名字", earlier + 1)
                // 一份合并、一份单独保留是合理用法，只提醒
                if merged != nil {
                    rows[index].error = rows[index].error ?? text
                } else {
                    rows[index].warn(text)
                }
            } else {
                first[source] = index
            }
            if rows[index].item.included, merged == nil { firstMerged[source] = index }
        }
        for index in rows.indices {
            guard let source = sources[index], let group = namesakes[names[index]], group.count > 1 else { continue }
            let shown = group.lazy.filter { sources[$0] != source }.prefix(3).map { String($0 + 1) }
                .joined(separator: L10n.text("、"))
            rows[index].warn(group.count <= 4 ? L10n.text("和第 %@ 项同名但不是同一个文件，请核对来源", shown)
                : L10n.text("和第 %@ 项等 %@ 个文件同名但不是同一个文件，请核对来源", shown, group.count - 1))
        }
    }

    // MARK: - 和上一版比较

    private static func markChanges(_ rows: inout [DeliveryRow], since oldRows: [DeliveryRow]) {
        let old = Dictionary(oldRows.map { ($0.item.id, $0) }, uniquingKeysWith: { first, _ in first })
        let was = settledRanges(oldRows)
        let now = settledRanges(rows)
        for index in rows.indices {
            let id = rows[index].item.id
            if let before = old[id]?.item.url, let current = rows[index].item.url,
               !before.path.utf8.elementsEqual(current.path.utf8) {
                rows[index].previousURL = before
            }
            rows[index].change = change(rows[index], from: old[id], was: was[id], now: now[id])
        }
    }

    /// 前面有一项缺件或读不出页数时，后面的页码还会变，不拿来比较。
    private static func settledRanges(_ rows: [DeliveryRow]) -> [UUID: ClosedRange<Int>] {
        var ranges: [UUID: ClosedRange<Int>] = [:]
        for row in rows {
            if row.item.included, row.error != nil, row.pages == 0 { break }
            ranges[row.item.id] = row.range
        }
        return ranges
    }

    private static func change(_ row: DeliveryRow, from old: DeliveryRow?,
                               was: ClosedRange<Int>?, now: ClosedRange<Int>?) -> String? {
        guard row.error == nil || row.pages > 0 else { return nil }
        var moved: String?
        if let was, let now, was != now {
            moved = L10n.text("原第 %@ 页，现第 %@ 页", label(was), label(now))
        }
        var parts: [String?] = []
        if row.pages > 0, old?.pages ?? 0 == 0 {
            parts = [L10n.text("新加入"), now.map { L10n.text("第 %@ 页", label($0)) }]
        } else if row.pages == 0, let old, old.pages > 0 {
            parts = [row.item.url == nil ? L10n.text("已移出") : L10n.text("改为单独保留"),
                     was.map { L10n.text("原第 %@ 页", label($0)) }]
        } else if let old, let before = old.item.version, let after = row.item.version,
                  !after.unchangedContent(comparedTo: before) {
            let difference = row.size - old.size
            let bytes = ByteCountFormatter.string(fromByteCount: abs(difference), countStyle: .file)
            parts = [L10n.text("已换件"),
                     row.pages == 0 ? nil : row.pages == old.pages ? L10n.text("仍是 %@ 页", row.pages)
                         : L10n.text("从 %@ 页变为 %@ 页", old.pages, row.pages),
                     difference == 0 ? L10n.text("体积不变")
                         : difference > 0 ? L10n.text("增加 %@", bytes) : L10n.text("减少 %@", bytes),
                     moved ?? now.map { L10n.text("第 %@ 页", label($0)) }]
        } else {
            return moved
        }
        return parts.compactMap { $0 }.joined(separator: " · ")
    }

    private static func label(_ range: ClosedRange<Int>) -> String {
        range.count == 1 ? "\(range.lowerBound)" : "\(range.lowerBound)–\(range.upperBound)"
    }
}

private extension DeliveryRow {
    var size: Int64 { item.version?.identity.size ?? 0 }

    mutating func warn(_ text: String) {
        warning = [warning, text].compactMap { $0 }.joined(separator: L10n.text("；"))
    }
}
