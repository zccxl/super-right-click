import Darwin
import Foundation

/// 单版的 PDF 和原样附件只写入私有目录。整批通过复核后才把总目录一次改名到可见位置。
enum SplitExporter {
    static func export(_ state: SplitDeliveryState, into folder: URL, parent: FileIdentity,
                       cancellation: DeliveryCancellation, progress: (Double) -> Void) throws -> SplitExport {
        guard state.canExport else { throw Problem(reason: L10n.text("请先检查分件设置并确认对外材料")) }
        let assigned = DeliveryAudience.allCases.filter { state.draft[$0].assigned }
        for audience in assigned {
            guard let review = state.parts[audience]?.review, review.canExport,
                  review.rows.contains(where: { $0.item.included && $0.pages > 0 }) else {
                throw Problem(reason: L10n.text("每个启用的版本至少需要一页合并材料"))
            }
        }
        let active = assigned.filter { state.parts[$0]?.changed == true }
        let name = L10n.text("分件交付")
        try checkCancellation(cancellation)
        try FileOps.verifyParent(of: folder.appendingPathComponent(name, isDirectory: true), expected: parent)
        try verifySources(state, active)
        return try FileOps.staged(in: folder) { root in
            let rootID = try makeDirectory(root)
            var pending: [DeliveryAudience: SplitOutput] = [:]
            for (index, audience) in active.enumerated() {
                try checkCancellation(cancellation)
                guard let part = state.parts[audience] else { throw Problem.gone }
                let directory = root.appendingPathComponent(audience.title, isDirectory: true)
                pending[audience] = try write(part, settings: state.draft[audience], into: directory,
                                              cancellation: cancellation) { fraction in
                    progress(0.98 * (Double(index) + fraction) / Double(active.count))
                }
            }
            try checkCancellation(cancellation)
            let snapshot = try FileSnapshot(root, expected: nil)
            guard snapshot.identity.sameFile(as: rootID),
                  Set(try FileManager.default.contentsOfDirectory(atPath: root.path)) == Set(active.map(\.title)) else {
                throw changed(root)
            }
            progress(0.99)
            try checkCancellation(cancellation)
            try verifySources(state, active)
            for (audience, output) in pending {
                try output.snapshot.validate(output.url)
                if let limit = state.parts[audience]?.limit, output.bytes > limit { throw tooLarge() }
            }
            try snapshot.validate(root)
            let destination = try FileOps.firstFreeName(name, "", in: folder) { url in
                try cancellation.beginPublication()
                try FileOps.moveExclusive(from: root, to: url, parentIdentity: parent)
            }
            let final = FileOps.Output(url: destination, snapshot: snapshot.relocated(to: destination))
            var outputs: [DeliveryAudience: SplitOutput] = [:]
            for (audience, item) in pending {
                let directory = destination.appendingPathComponent(audience.title, isDirectory: true)
                outputs[audience] = SplitOutput(url: directory, bytes: item.bytes, snapshot: item.snapshot)
            }
            progress(1)
            return SplitExport(folder: final, outputs: outputs)
        }
    }

    private static func verifySources(_ state: SplitDeliveryState, _ active: [DeliveryAudience]) throws {
        // 同一原件可能通过另一个路径、另一条硬链接或另一行被重复加入。
        var internalFiles: [dev_t: Set<ino_t>] = [:]
        if active.contains(.external) {
            let candidates = state.draft.items + (state.parts[.team]?.review.items ?? [])
            for item in candidates where state.draft.restricted.contains(item.id) {
                for identity in [item.expected, item.version?.identity, item.url.flatMap(FileIdentity.capture)].compactMap({ $0 }) {
                    internalFiles[identity.volume, default: []].insert(identity.inode)
                }
            }
        }
        for audience in active {
            guard let review = state.parts[audience]?.review,
                  review.rows.map({ $0.item.id }) == state.draft[audience].order else {
                throw Problem(reason: L10n.text("材料分配已变化，请重新检查"))
            }
            for row in review.rows {
                let item = row.item
                guard let url = item.url, url.isFileURL, let version = item.version,
                      version.identity.type == S_IFREG, !item.included || row.pages > 0,
                      let current = try? FileIdentity.version(of: url),
                      current.unchangedContent(comparedTo: version) else {
                    throw Problem(reason: L10n.text("「%@」已变化或无法读取，请重新检查材料", item.label))
                }
                if audience == .external,
                   state.draft.restricted.contains(item.id) ||
                   internalFiles[current.identity.volume]?.contains(current.identity.inode) == true {
                    throw Problem(reason: L10n.text("「%@」仅限内部，请从对外版移除", item.label))
                }
            }
        }
    }

    private static func write(_ part: PartReview, settings: DeliveryPart, into directory: URL,
                              cancellation: DeliveryCancellation, progress: (Double) -> Void) throws -> SplitOutput {
        let plan = try DeliveryPlan(DeliveryViewState(fileName: settings.name, limitMB: "", compress: settings.compress))
        let parent = try makeDirectory(directory)
        var inputs: [DeliveryInput] = []
        var attachments: [DeliveryInput] = []
        var remaining = part.limit ?? Int64.max
        for row in part.review.rows {
            guard let url = row.item.url, let version = row.item.version else { throw Problem.gone }
            let input = DeliveryInput(url: url, version: version, pages: row.pages)
            if row.item.included {
                inputs.append(input)
            } else {
                guard version.identity.size < remaining else { throw tooLarge() }
                remaining -= version.identity.size
                attachments.append(input)
            }
        }

        // 单版发布仍在临时总目录内，取消权保留到最后一次改名。
        let pdf = directory.appendingPathComponent(plan.fileName, isDirectory: false)
        let steps = Double(attachments.count + 1)
        let result = try DeliveryExporter.export(inputs, to: pdf, parentIdentity: parent,
                                                 maxBytes: part.limit == nil ? nil : remaining, compress: plan.compress,
                                                 isCancelled: { cancellation.isCancelled }) { progress($0 / steps) }
        guard let pdfSnapshot = result.output.snapshot else { throw changed(pdf) }
        var products = [pdf: pdfSnapshot]
        var bytes = result.bytes
        for (index, input) in attachments.enumerated() {
            try checkCancellation(cancellation)
            let split = FileOps.splitFileName(input.url.lastPathComponent)
            let url = try FileOps.firstFreeName(split.base, split.ext, in: directory) { destination in
                try FileOps.copyVerified(from: input.url, to: destination, original: input.version)
            }
            let copy = try FileSnapshot(url, expected: nil)
            guard copy.identity.type == S_IFREG, copy.identity.size == input.version.identity.size,
                  copy.identity.size <= Int64.max - bytes else { throw changed(url) }
            products[url] = copy
            bytes += copy.identity.size
            progress(Double(index + 2) / steps)
        }
        try checkCancellation(cancellation)
        let snapshot = try FileSnapshot(directory, expected: nil)
        guard snapshot.identity.sameFile(as: parent),
              Set(try FileManager.default.contentsOfDirectory(atPath: directory.path)) ==
              Set(products.keys.map(\.lastPathComponent)) else { throw changed(directory) }
        for (url, product) in products { try product.validate(url) }
        return SplitOutput(url: directory, bytes: bytes, snapshot: snapshot)
    }

    private static func makeDirectory(_ url: URL) throws -> FileIdentity {
        guard mkdir(url.path, 0o700) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return try FileIdentity.read(url)
    }

    private static func checkCancellation(_ cancellation: DeliveryCancellation) throws {
        if cancellation.isCancelled { throw Problem(reason: L10n.text("已取消导出，没有生成文件")) }
    }

    private static func changed(_ url: URL) -> Problem {
        Problem(reason: L10n.text("导出文件已变化，请检查「%@」", url.path))
    }

    private static func tooLarge() -> Problem {
        Problem(reason: L10n.text("附件和 PDF 的实际总大小超过分件上限，请调整材料或提高上限"))
    }
}
