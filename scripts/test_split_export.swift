import Foundation

extension TestCore {
    static func testSplitExport() throws {
        let fm = FileManager.default
        let target = try makeDir("split-output")
        let parent = try FileIdentity.read(target)
        let first = try makeDir("split-pdf").appendingPathComponent("first.pdf")
        let second = try makeDir("split-pdf").appendingPathComponent("second.pdf")
        let privateFile = try makeDir("split-private").appendingPathComponent("private.pdf")
        let a = try makeDir("split-one").appendingPathComponent("proof.txt")
        let b = try makeDir("split-two").appendingPathComponent("proof.txt")
        try makePDF(first, pageWidths: [130, 140])
        try makePDF(second, pageWidths: [120])
        try fm.linkItem(at: first, to: privateFile)
        try write(a, "original A")
        try write(b, "original B")
        let one = DeliveryItem(label: "one", url: first)
        let two = DeliveryItem(label: "two", url: second)
        let fileA = DeliveryItem(label: "A", included: false, url: a)
        let fileB = DeliveryItem(label: "B", included: false, url: b)
        let alias = DeliveryItem(label: "private", url: privateFile)
        var state = SplitDeliveryState()
        state.draft = SplitDeliveryDraft(items: [one, two, fileA, fileB, alias])
        state.draft.acknowledged = true
        let external = DeliveryInspector.inspect([two, fileA, one, fileB], previous: nil)
        let team = DeliveryInspector.inspect([one], previous: nil)
        state.draft.external.order = external.items.map(\.id)
        state.draft.external.attachments = [fileA.id, fileB.id]
        state.draft.external.name = "public"
        state.draft.team.order = [one.id]
        state.draft.team.name = "team.pdf"
        state.parts[.external] = PartReview(review: external, limit: 1_000_000)
        state.parts[.team] = PartReview(review: team, limit: 1_000_000)

        func export(_ value: SplitDeliveryState, cancellation: DeliveryCancellation = DeliveryCancellation(),
                    progress: (Double) -> Void = { _ in }) throws -> SplitExport {
            try SplitExporter.export(value, into: target, parent: parent, cancellation: cancellation, progress: progress)
        }
        func reject(_ value: SplitDeliveryState, cancellation: DeliveryCancellation = DeliveryCancellation(),
                    progress: (Double) -> Void = { _ in }) throws {
            let before = try fm.contentsOfDirectory(atPath: target.path).sorted()
            let result = try? export(value, cancellation: cancellation, progress: progress)
            try check(result == nil, "应拒绝分件导出")
            try checkEqual(try fm.contentsOfDirectory(atPath: target.path).sorted(), before, "失败不遗留半批或临时目录")
        }
        for restricted in [one.id, alias.id] {
            var blocked = state
            blocked.draft.restricted.insert(restricted)
            try reject(blocked)
        }
        var invalid = state
        invalid.parts[.external]?.limit = 20
        try reject(invalid)
        invalid.parts[.external]?.limit = 21
        try reject(invalid)
        invalid = state
        invalid.parts[.team]?.review.pageCount = 0
        try reject(invalid)
        invalid = state
        invalid.parts[.team]?.limit = 1
        try reject(invalid)
        invalid = state
        invalid.parts[.external]?.warnings = ["privacy"]
        invalid.draft.acknowledged = false
        try reject(invalid)
        let token = DeliveryCancellation()
        try reject(state, cancellation: token) { if $0 >= 0.5 { token.cancel() } }

        let batch = try export(state)
        let outside = try unwrap(batch.outputs[.external], "对外目录")
        let inside = try unwrap(batch.outputs[.team], "内部目录")
        let pdf = outside.url.appendingPathComponent("public.pdf")
        let saved = try Data(contentsOf: pdf)
        try checkEqual(pdfPageWidths(pdf), pdfPageWidths(second) + pdfPageWidths(first), "遵守分件页序")
        try checkEqual(try read(outside.url.appendingPathComponent("proof.txt")), "original A")
        try checkEqual(try read(outside.url.appendingPathComponent("proof 2.txt")), "original B")
        try checkEqual(outside.bytes, Int64(saved.count + 20))
        try checkEqual(inside.bytes, try FileIdentity.read(inside.url.appendingPathComponent("team.pdf")).size)
        let snapshot = try unwrap(batch.folder.snapshot, "整批可撤销")
        try snapshot.validate(batch.folder.url)
        try outside.snapshot.validate(outside.url)
        var revision = state
        revision.parts[.external]?.changed = false
        let next = try export(revision)
        try check(next.outputs[.external] == nil && next.outputs[.team] != nil, "只输出变动版")
        try checkEqual(next.folder.url.lastPathComponent, batch.folder.url.lastPathComponent + " 2")
        revision.parts[.team]?.changed = false
        try reject(revision)

        var editedOutput = false
        try reject(state) { value in
            guard value >= 0.99, !editedOutput,
                  let paths = try? fm.contentsOfDirectory(atPath: target.path),
                  let root = paths.first(where: { $0.hasPrefix(".超右临时-") }) else { return }
            let staged = target.appendingPathComponent(root).appendingPathComponent(DeliveryAudience.external.title)
            editedOutput = (try? write(staged.appendingPathComponent("proof.txt"), "changed")) != nil
        }
        try check(editedOutput, "发布前最后一次核验输出")
        var touched = false
        try reject(state) { value in
            if value >= 0.99 && !touched { touched = (try? write(b, "late save")) != nil }
        }
        try check(touched, "发布前最后一次复核附件")
        try checkEqual(try Data(contentsOf: pdf), saved, "保留上版")
        try snapshot.validate(batch.folder.url)
    }
}
