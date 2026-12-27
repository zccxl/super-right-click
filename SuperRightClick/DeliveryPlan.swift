import Foundation

/// 以十进制 MB 和实际文件字节比较。空上限表示只检查文件本身。
struct DeliveryPlan {
    let fileName: String
    let maxBytes: Int64?
    let compress: Bool

    init(_ state: DeliveryViewState) throws {
        let trimmed = state.fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmed.lowercased().hasSuffix(".pdf") ? trimmed : trimmed + ".pdf"
        guard !name.hasPrefix("."), !name.contains("/"), !name.contains(":"),
              name.rangeOfCharacter(from: .controlCharacters) == nil, name.utf8.count <= 255 else {
            throw Problem(reason: L10n.text("请填写有效的 PDF 文件名，不含路径或隐藏文件前缀"))
        }
        fileName = name
        compress = state.compress
        let limit = state.limitMB.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
        if limit.isEmpty {
            maxBytes = nil
        } else {
            guard limit.allSatisfy({ $0 == "." || ($0.isASCII && $0.isNumber) }),
                  let mb = Double(limit), let bytes = Int64(exactly: (mb * 1_000_000).rounded(.down)),
                  bytes > 0 else {
                throw Problem(reason: L10n.text("体积上限须为正数，留空表示不限"))
            }
            maxBytes = bytes
        }
    }

    /// 提议下一版名称，实际发布仍以独占创建为准。
    var nextFileName: String {
        var base = String(fileName.dropLast(4))
        var number = 2
        if let marker = base.range(of: "-v", options: .backwards),
           let previous = Int(base[marker.upperBound...]), previous > 0, previous < Int.max {
            base.removeSubrange(marker.lowerBound...)
            number = previous + 1
        }
        let suffix = "-v\(number).pdf"
        while base.utf8.count + suffix.utf8.count > 255 { base.removeLast() }
        return base + suffix
    }

    func export(_ review: DeliveryReview, into folder: URL, parent: FileIdentity,
                cancellation: DeliveryCancellation = DeliveryCancellation(),
                progress: (Double) -> Void) throws -> DeliveryExport {
        guard review.canExport else {
            throw Problem(reason: L10n.text("请先处理清单中的缺件或错误，并至少合并一项材料"))
        }
        let inputs = try review.rows.compactMap { row -> DeliveryInput? in
            let item = row.item
            guard item.included, let url = item.url else { return nil }
            guard let version = item.version, row.pages > 0 else {
                throw Problem(reason: L10n.text("请重新检查「%@」", item.label))
            }
            return DeliveryInput(url: url, version: version, pages: row.pages)
        }
        let destination = folder.appendingPathComponent(fileName, isDirectory: false)
        return try DeliveryExporter.export(
            inputs, to: destination, parentIdentity: parent, maxBytes: maxBytes, compress: compress,
            isCancelled: { cancellation.isCancelled },
            beforePublish: {
                // 独立附件不在合并输入中，但仍是回执中承诺的必需材料。
                for row in review.rows where row.item.required && !row.item.included {
                    guard let url = row.item.url, let approved = row.item.version,
                          let current = try? FileIdentity.version(of: url),
                          current.unchangedContent(comparedTo: approved) else {
                        throw Problem(reason: L10n.text("必需附件「%@」缺失或有变动，请重新检查", row.item.label))
                    }
                }
                try cancellation.beginPublication()
            }, progress: progress)
    }
}

/// 发布前接受取消。取消和最终发布互斥，避免文件已落盘却报告已取消。
final class DeliveryCancellation {
    private let lock = NSLock()
    private var cancelled = false
    private var publishing = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        if !publishing { cancelled = true }
        lock.unlock()
    }

    func beginPublication() throws {
        lock.lock()
        defer { lock.unlock() }
        if cancelled { throw Problem(reason: L10n.text("已取消导出")) }
        publishing = true
    }
}

extension DeliveryItem {
    /// 替换原件保持材料名、是否必填和顺序。解除旧绑定后，只有下一次检查能建立新版本。
    mutating func replace(with source: URL?) {
        url = source
        version = nil
        expected = nil
    }
}

extension DeliveryReview {
    var items: [DeliveryItem] { rows.map(\.item) }

    /// 只将当前这份 PDF 交给撤销中心。记录里的上一个版本仍供下一轮换件比较。
    func receipt(for result: DeliveryExport, undo: UndoCenter) -> DeliveryReceipt {
        let url = result.output.url
        let id = result.output.undoItem.map { product in
            undo.record(.products(kind: .delivery, title: L10n.text("导出「%@」", url.lastPathComponent),
                                  items: [product]))
        }
        return DeliveryReceipt(url: url, pageCount: result.pageCount, bytes: result.bytes,
                               compressed: result.compressed, undoID: id, review: self)
    }
}
