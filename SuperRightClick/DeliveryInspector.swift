import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// 交付清单的检查和换件比较。只有 inspect 读取原件，在后台调用。
enum DeliveryInspector {
    static func inspect(_ items: [DeliveryItem], previous: DeliveryReview?) -> DeliveryReview {
        var review = DeliveryReview()
        var fields = PDFFieldOwners()
        var conflicts: [Int: Int] = [:]
        for (index, item) in items.enumerated() {
            autoreleasepool {
                var row = DeliveryRow(item: item)
                do {
                    let content = try check(&row)
                    row.pages = content.pages
                    row.warning = content.warning
                    if let earlier = fields.register(content.fieldNames, at: index) {
                        conflicts[index] = earlier
                    }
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
        // 同一原件重复加入时优先说明文件重复。
        for (index, earlier) in conflicts where review.rows[index].error == nil {
            review.rows[index].error = L10n.text("和第 %@ 项有同名表单字段，合并可能改变填写内容，请改为单独保留原件", earlier + 1)
        }
        return compare(review, previous: previous)
    }

    /// 导出或撤销后基准会改变，只用两版清单里的快照重新比较。
    static func compare(_ review: DeliveryReview, previous: DeliveryReview?) -> DeliveryReview {
        var result = review
        result.rows = review.rows.map(\.withoutChanges)
        result.removedItems = []
        if let previous {
            markChanges(&result.rows, since: previous.rows)
            let ids = Set(result.rows.map(\.item.id))
            result.removedItems = previous.rows.compactMap { ids.contains($0.item.id) ? nil : $0.withoutChanges }
        }
        return result
    }

    // MARK: - 单项检查

    private struct Content {
        var pages = 0
        var isSigned = false
        var fieldNames = Set<String>()

        var warning: String? {
            isSigned ? L10n.text("含电子签名，合并后的副本无法再验证签名，请核对原件，或改为单独保留原件") : nil
        }
    }

    private static func check(_ row: inout DeliveryRow) throws -> Content {
        guard let url = row.item.url else {
            guard row.item.required else { return Content() }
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
        guard row.item.included else { return Content() }
        let isPDF = MediaFileClassifier.isPDF(url)
        guard found.identity.type == S_IFREG, isPDF || MediaFileClassifier.isImage(url) else {
            throw Problem(reason: L10n.text("只能合并 PDF 和图片，请换一份文件，或改为单独保留原件"))
        }

        if approved != nil, let known = cached(found, isPDF: isPDF) { return known }

        // 先读一个字节：分清没有权限和文件损坏，也让 iCloud 里的文件下载完，再记录版本
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        _ = try handle.read(upToCount: 1)
        let version = try FileIdentity.version(of: url)
        let content = Result { try isPDF ? readPDF(url) : readImage(url) }
        guard version.identity.unchangedContent(comparedTo: found.identity),
              try FileIdentity.version(of: url).unchangedContent(comparedTo: version) else {
            row.item.version = approved
            throw Problem(reason: L10n.text("检查时文件有变动，请重新检查"))
        }
        row.item.version = version
        let result = try content.get()
        // 还要计入集合中每个字符串和散列表槽位的开销，避免大表单撑满缓存。
        let fieldCost = result.fieldNames.reduce(0) { $0 + 48 + $1.utf8.count }
        cacheLock.lock()
        defer { cacheLock.unlock() }
        let key = ContentKey(version, isPDF: isPDF)
        if cache[key] == nil {
            if cache.count >= 10_000 || cachedFieldBytes + fieldCost > 16 * 1024 * 1024 {
                cache.removeAll()
                cachedFieldBytes = 0
            }
            cache[key] = result
            cachedFieldBytes += fieldCost
        }
        return result
    }

    /// 换序、改必填都会整份重查。版本相同时沿用页数、签名提醒和字段名，重新判断本次组合的冲突。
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
    private static var cache: [ContentKey: Content] = [:]
    private static var cachedFieldBytes = 0

    private static func cached(_ version: FileIdentity.Version, isPDF: Bool) -> Content? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return cache[ContentKey(version, isPDF: isPDF)]
    }

    private static func readPDF(_ url: URL) throws -> Content {
        guard let document = PDFDocument(url: url) else {
            throw Problem(reason: L10n.text("打不开或没有页面，请重新获取这份文件"))
        }
        // 只限制复制或编辑的 PDF 不用密码也能打开，但同样算加密，不替用户解除限制
        guard !document.isEncrypted, !document.isLocked else {
            throw Problem(reason: L10n.text("PDF 已加密，请解锁另存后再选用，或改为单独保留原件"))
        }
        let form = try PDFFormInfo(document, name: url.lastPathComponent)
        return Content(pages: document.pageCount, isSigned: form.isSigned, fieldNames: form.names)
    }

    private static func readImage(_ url: URL) throws -> Content {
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
        return Content(pages: 1)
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

    var withoutChanges: DeliveryRow {
        var row = self
        row.change = nil
        row.previousURL = nil
        return row
    }

    mutating func warn(_ text: String) {
        warning = [warning, text].compactMap { $0 }.joined(separator: L10n.text("；"))
    }
}

/// PDFKit 插页时会把不同原件的同名字段当成同一项。每份原件内的多个控件可以共用一个字段。
struct PDFFieldOwners {
    private var first: [String: Int] = [:]

    mutating func register(_ names: Set<String>, at index: Int) -> Int? {
        var conflict: Int?
        for name in names {
            if let earlier = first[name] {
                conflict = min(conflict ?? earlier, earlier)
            } else {
                first[name] = index
            }
        }
        return conflict
    }
}

/// 普通合并和交付清单共用。只读底层字典，不创建 PDFKit 页面、批注或外观图像。
struct PDFFormInfo {
    private(set) var names = Set<String>()
    private(set) var isSigned = false
    // 限制表单树和页面控件的总访问量，超限时中止，避免漏检后面的字段。
    private var remainingEntries = 20_000
    private var remainingNameBytes = 4 * 1024 * 1024
    private let invalid: Problem

    init(_ document: PDFDocument, name: String) throws {
        guard document.pageCount > 0, let pdf = document.documentRef, let catalog = pdf.catalog else {
            throw Problem(reason: L10n.text("打不开或没有页面，请重新获取这份文件"))
        }
        invalid = Problem(reason: L10n.text("无法完整检查「%@」的表单字段，请单独保留原件", name))
        if let form = try dictionary(catalog, "AcroForm"), let fields = try array(form, "Fields") {
            var visited = Set<CGPDFDictionaryRef>()
            try readFields(fields, prefix: nil, signature: false, depth: 0, visited: &visited)
        }
        // 有些控件只出现在页批注里，或 Parent 链和 Kids 树不一致。按页面实际引用另查一次。
        for number in 1...document.pageCount {
            // PDFKit 对缺失的页也会给出空白页，要看底层的页是否存在。
            guard let page = pdf.page(at: number)?.dictionary else {
                throw Problem(reason: L10n.text("第 %@ 页读不出来，文件可能已经损坏", number))
            }
            guard let annotations = try array(page, "Annots") else { continue }
            for index in 0..<CGPDFArrayGetCount(annotations) {
                let annotation = try entry(annotations, index)
                var type: UnsafePointer<CChar>?
                guard CGPDFDictionaryGetName(annotation, "Subtype", &type), let type,
                      String(cString: type) == "Widget" else { continue }
                guard remainingEntries > 0 else { throw invalid }
                remainingEntries -= 1
                if let name = try fieldName(annotation) { names.insert(name) }
            }
        }
    }

    private mutating func readFields(_ fields: CGPDFArrayRef, prefix: String?, signature: Bool, depth: Int,
                                     visited: inout Set<CGPDFDictionaryRef>) throws {
        let count = CGPDFArrayGetCount(fields)
        guard depth < 32, count <= remainingEntries else { throw invalid }
        remainingEntries -= count
        for index in 0..<count {
            let field = try entry(fields, index)
            guard visited.insert(field).inserted else { continue } // 重复或循环的 Kids 引用
            let name = try fieldName(field, prefix: prefix)
            var type: UnsafePointer<CChar>?
            let isSignature = CGPDFDictionaryGetName(field, "FT", &type)
                ? type.map { String(cString: $0) } == "Sig" : signature
            // 只认填了签名数据的签名栏，不判断签名是否有效。
            var value: CGPDFDictionaryRef?
            if isSignature, CGPDFDictionaryGetDictionary(field, "V", &value), let value,
               CGPDFDictionaryGetArray(value, "ByteRange", nil) { isSigned = true }
            if let kids = try array(field, "Kids"), CGPDFArrayGetCount(kids) > 0 {
                try readFields(kids, prefix: name, signature: isSignature, depth: depth + 1, visited: &visited)
            } else if let name {
                names.insert(name)
            }
        }
    }

    /// 缺少 T 的控件沿用父字段名。整条链都未命名时没有可关联的名称，显式空字符串仍是一个名称。
    private mutating func fieldName(_ field: CGPDFDictionaryRef, prefix: String? = nil, depth: Int = 0) throws -> String? {
        guard depth < 32 else { throw invalid }
        var prefix = prefix
        if prefix == nil, let parent = try dictionary(field, "Parent") {
            prefix = try fieldName(parent, depth: depth + 1)
        }
        var raw: CGPDFStringRef?
        guard CGPDFDictionaryGetString(field, "T", &raw), let raw else {
            if CGPDFDictionaryGetObject(field, "T", nil) { throw invalid }
            return prefix
        }
        guard CGPDFStringGetLength(raw) <= remainingNameBytes, let text = CGPDFStringCopyTextString(raw) else {
            throw invalid
        }
        let name = (prefix.map { $0 + "." } ?? "") + (text as String)
        remainingNameBytes -= name.utf8.count
        guard remainingNameBytes >= 0 else { throw invalid }
        return name
    }

    private func entry(_ array: CGPDFArrayRef, _ index: Int) throws -> CGPDFDictionaryRef {
        var entry: CGPDFDictionaryRef?
        guard CGPDFArrayGetDictionary(array, index, &entry), let entry else { throw invalid }
        return entry
    }

    private func array(_ source: CGPDFDictionaryRef, _ key: String) throws -> CGPDFArrayRef? {
        var result: CGPDFArrayRef?
        if CGPDFDictionaryGetArray(source, key, &result) { return result }
        if CGPDFDictionaryGetObject(source, key, nil) { throw invalid }
        return nil
    }

    private func dictionary(_ source: CGPDFDictionaryRef, _ key: String) throws -> CGPDFDictionaryRef? {
        var result: CGPDFDictionaryRef?
        if CGPDFDictionaryGetDictionary(source, key, &result) { return result }
        if CGPDFDictionaryGetObject(source, key, nil) { throw invalid }
        return nil
    }
}
