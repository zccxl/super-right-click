import Foundation
import ImageIO
import UniformTypeIdentifiers

extension TestCore {
    static func testMediaFixes() throws {
        try testImageSequences()
        try testSampledEstimates()
        try testPDFPreflight()
        try testNumberedRetry()
        try testRenameChainRetry()
        try testRenameResultPaths()
    }

    private static func testImageSequences() throws {
        let dir = try makeDir("image-sequences")
        let small = makeNoiseImage(width: 64, height: 48, opaque: true)
        let large = makeNoiseImage(width: 96, height: 80, opaque: true)
        func pair(_ name: String, type: UTType, options: [CFString: Any] = [:],
                  frame: [CFString: Any] = [:]) throws -> URL {
            let url = dir.appendingPathComponent(name)
            let destination = try unwrap(CGImageDestinationCreateWithURL(
                url as CFURL, type.identifier as CFString, 2, options as CFDictionary), name)
            CGImageDestinationAddImage(destination, small, frame as CFDictionary)
            CGImageDestinationAddImage(destination, frame.isEmpty ? large : small, frame as CFDictionary)
            try check(CGImageDestinationFinalize(destination), "写入 \(name)")
            let source = try unwrap(CGImageSourceCreateWithURL(url as CFURL, nil), name)
            try checkEqual(CGImageSourceGetCount(source), 2, name)
            return url
        }
        let tiff = try pair("pages.tiff", type: .tiff)
        let gif = try pair("animation.gif", type: .gif,
                           frame: [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.2]])
        let apng = try pair("animation.png", type: .png,
                            frame: [kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGDelayTime: 0.2]])
        let photo = try pair("photo.heic", type: .heic, options: [kCGImagePropertyPrimaryImage: 1])
        let still = dir.appendingPathComponent("single.tif")
        try writeImage(small, to: still, type: .tiff)
        let sequences = [tiff, gif, apng]
        let originals = try sequences.map { try Data(contentsOf: $0) }
        let compressed = MediaOps.convertImages(sequences, request: .init(preset: .compressStandard))
        try check(compressed.products.isEmpty && compressed.failed.isEmpty && compressed.undoID == nil,
                  "全为多页和动画时不生成图片或撤销记录")
        try checkEqual(compressed.skipped.map(\.source), sequences)
        try checkContains(compressed.skipped[0].reason, "2 页")
        try checkContains(compressed.skipped[1].reason, "2 帧")
        let estimates = MediaOps.estimates(sequences, presets: [.jpg], quality: 0.85)
        let preview = try unwrap(estimates[.jpg], "多帧预览")
        try checkEqual(preview.map(\.sourceURL), sequences)
        for (estimate, skip) in zip(preview, compressed.skipped) {
            try checkContains(estimate.outputName, skip.reason)
            try checkEqual(estimate.savedBytes, 0, "跳过不计节省空间")
        }
        var progress: [Int] = []
        let converted = MediaOps.convertImages(sequences + [photo, still], request: .init(preset: .jpg)) { count, _ in
            progress.append(count)
        }
        try checkEqual(progress, [1, 2, 3, 4, 5])
        try checkEqual(converted.skipped.map(\.source), sequences)
        try checkEqual(converted.products.count, 2, "保留普通 HEIC 照片和单页 TIFF")
        let source = try unwrap(CGImageSourceCreateWithURL(photo as CFURL, nil), "多图 HEIC")
        let expectedWidth = CGImageSourceGetPrimaryImageIndex(source) == 1 ? large.width : small.width
        try checkEqual(imagePixelSize(converted.products[0]).0, expectedWidth, "按 HEIC 主图索引导出")
        try checkEqual(try sequences.map { try Data(contentsOf: $0) }, originals)
        UndoCenter.shared.clear()
    }

    private static func testSampledEstimates() throws {
        let dir = try makeDir("sampled-estimates")
        let png = dir.appendingPathComponent("color.png")
        let transparent = dir.appendingPathComponent("alpha.png")
        let jpeg = dir.appendingPathComponent("large.jpg")
        try writeImage(makeNoiseImage(width: 120, height: 90, opaque: true), to: png, type: .png)
        try writeImage(makeAlphaImage(), to: transparent, type: .png)
        try writeImage(makeNoiseImage(width: 320, height: 240, opaque: true), to: jpeg, type: .jpeg)
        let types = [png, transparent, jpeg]
        let urls = try (0..<48).map { index in
            let source = types[index % types.count]
            let copy = dir.appendingPathComponent("image-\(index).\(source.pathExtension)")
            try FileManager.default.copyItem(at: source, to: copy)
            return copy
        }
        MediaOps.releaseThumbnails()
        defer { MediaOps.releaseThumbnails() }
        let presets: [ImageProcessPreset] = [.jpg, .compressStandard]
        let batch = MediaOps.estimates(urls, presets: presets, quality: 0.85)
        try check((types.count...MediaOps.imageSampleLimit).contains(MediaOps.cachedThumbnailCount),
                  "首轮仅解码分层样本")
        let references = MediaOps.estimates(types, presets: presets, quality: 0.85)
        try check(batch[.compressStandard]?[1].outputName.hasSuffix(".heic") == true, "透明图保留透明通道")
        for preset in presets {
            let items = try unwrap(batch[preset], "抽样估算")
            let samples = try unwrap(references[preset], "逐张估算")
            try checkEqual(items.map(\.sourceURL), urls)
            for (index, item) in items.enumerated() {
                let reference = samples[index % types.count]
                try checkEqual(item.originalBytes, reference.originalBytes)
                try checkEqual(item.estimatedBytes, reference.estimatedBytes)
                try checkEqual((item.outputName as NSString).pathExtension,
                               (reference.outputName as NSString).pathExtension)
            }
        }
        var cancelled: Bool?
        Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            let result = MediaOps.estimates(urls, presets: presets, quality: 0.5)
            DispatchQueue.main.async { cancelled = result.isEmpty }
        }
        try check(waitForMain(timeout: 3) { cancelled != nil } && cancelled == true, "取消估算")
    }

    private static func testPDFPreflight() throws {
        let dir = try makeDir("pdf-preflight")
        let good = dir.appendingPathComponent("good.pdf")
        let bad = dir.appendingPathComponent("broken.pdf")
        let locked = dir.appendingPathComponent("locked.pdf")
        try makePDF(good, pageWidths: [90, 120])
        try makeEncryptedPDF(locked)
        try write(bad, "invalid")
        var result: [PDFItemInfo] = []
        MediaOps.inspectPDFs([bad, good, locked]) { result = $0 }
        try check(waitForMain(timeout: 5) { result.count == 3 }, "PDF 预检回调")
        try checkEqual(result.map(\.url), [bad, good, locked])
        try checkEqual(result.map(\.isMergeable), [false, true, false])
        try checkEqual(result.map(\.pageCount), [0, 2, 0])
        try checkEqual(result.map(\.isLocked), [false, false, true])
    }

    private static func finishRename(_ result: FileOps.RenameExecutionResult,
                                     request: BatchRenameExecuteRequest, session: inout BatchRenameSession) {
        let payload = BatchRenameFinishPayload(requestID: request.requestID, succeededCount: result.succeeded.count,
            failedItems: result.failed.map {
                .init(fileName: $0.source.lastPathComponent, reason: $0.problem.reason, sourcePath: $0.source.path)
            })
        let destinations = Dictionary(uniqueKeysWithValues: result.succeeded.map { ($0.source.path, $0.destination.path) })
        session.finish(payload, rules: request.rules, completedPaths: result.succeeded.map { $0.source.path },
                       destinations: destinations)
    }

    private static func testNumberedRetry() throws {
        let dir = try makeDir("numbered-retry")
        let urls = ["a.txt", "b.txt", "c.txt", "d.txt"].map { dir.appendingPathComponent($0) }
        for url in urls { try write(url, url.lastPathComponent) }
        let files = urls.compactMap(FileSelection.init)
        let sources = BatchRenamePlan.Sources(urls: urls)
        let rules = BatchRenameRules(numberEnabled: true)
        var session = BatchRenameSession()
        session.updatePreview(session.preview(sources: sources, rules: rules))
        let first = session.request(files: files, rules: rules)
        let plan = first.makePlan()
        let occupied = [plan.items[1].destinationURL, plan.items[3].destinationURL]
        for url in occupied { try write(url, "external") }
        let result = FileOps.executeBatchRename(plan, selection: first.files)
        finishRename(result, request: first, session: &session)
        try checkEqual(session.completedDestinations.count, 2)
        var undone = session
        undone.didUndo(requestID: "other", paths: [urls[0].path])
        try checkEqual(undone.completedDestinations.count, 2, "只处理本窗口的撤销")
        undone.didUndo(requestID: first.requestID, paths: [urls[0].path])
        try checkEqual(undone.completedDestinations.count, 1, "撤销后更新累计数量")
        try checkEqual(undone.request(files: files, rules: rules).files, [files[1], files[3]],
                       "只重试失败项，保留已主动撤销的文件")
        try checkEqual(session.plan.items.map(\.newName), ["b_02.txt", "d_04.txt"])

        var edited = rules
        edited.prefix = "X-"
        session.updatePreview(session.preview(sources: sources, rules: edited))
        try checkEqual(session.rows.map(\.newName), ["a_01.txt", "X-b_02.txt", "c_03.txt", "X-d_04.txt"])
        let revised = session.request(files: files, rules: edited)
        try checkEqual(revised.makePlan().items.map(\.newName), ["X-b_02.txt", "X-d_04.txt"])
        session.updatePreview(session.preview(sources: sources, rules: rules))
        let request = session.request(files: files, rules: rules)
        let retry = try JSONDecoder().decode(BatchRenameExecuteRequest.self, from: JSONEncoder().encode(request))
        try checkEqual(retry.files, [files[1], files[3]], "始终沿用初选身份")
        try FileManager.default.removeItem(at: occupied[0])
        let second = FileOps.executeBatchRename(retry.makePlan(), selection: retry.files)
        finishRename(second, request: retry, session: &session)
        try checkEqual(session.plan.items.map(\.newName), ["d_04.txt"], "残留冲突只影响本组")
        try checkEqual(try read(occupied[0]), "b.txt")
        try checkEqual(try read(occupied[1]), "external")

        try FileManager.default.removeItem(at: occupied[1])
        let saved = dir.appendingPathComponent("saved")
        try FileManager.default.moveItem(at: urls[3], to: saved)
        try write(urls[3], "replacement")
        let last = session.request(files: files, rules: rules)
        let blocked = FileOps.executeBatchRename(last.makePlan(), selection: last.files)
        try checkEqual(blocked.failed.count, 1, "重试拒绝同名替换件")
        try checkEqual(try read(urls[3]), "replacement")
        try FileManager.default.removeItem(at: urls[3])
        try FileManager.default.moveItem(at: saved, to: urls[3])
        let final = FileOps.executeBatchRename(last.makePlan(), selection: last.files)
        finishRename(final, request: last, session: &session)
        try check(session.isFinished && session.completedDestinations.count == 4, "累计逐项结果")
        try check(session.request(files: files, rules: rules).files.isEmpty, "已完成项不可重新提交")
    }

    private static func testRenameChainRetry() throws {
        let dir = try makeDir("chain-retry")
        let urls = ["a", "X-a", "b", "X-b"].map { dir.appendingPathComponent($0) }
        for url in urls { try write(url, url.lastPathComponent) }
        let files = urls.compactMap(FileSelection.init)
        let rules = BatchRenameRules(prefix: "X-")
        var session = BatchRenameSession()
        session.updatePreview(BatchRenamePlan.build(urls: urls, rules: rules))
        let first = session.request(files: files, rules: rules)
        let plan = first.makePlan()
        let blocker = dir.appendingPathComponent("X-X-b")
        try write(blocker, "external")
        let result = FileOps.executeBatchRename(plan, selection: first.files)
        finishRename(result, request: first, session: &session)
        try checkEqual(session.completedDestinations[urls[0].path], urls[1].path, "原名被另一个成功项复用")
        try checkEqual(session.completedDestinations[urls[1].path], dir.appendingPathComponent("X-X-a").path)
        try checkEqual(session.failures.count, 2, "保留整条失败链")
        try FileManager.default.removeItem(at: blocker)
        let retry = session.request(files: files, rules: rules)
        try checkEqual(retry.files, Array(files.suffix(2)))
        let second = FileOps.executeBatchRename(retry.makePlan(), selection: retry.files)
        finishRename(second, request: retry, session: &session)
        try check(session.isFinished, "失败链整组重试")
        for item in plan.items { try checkEqual(try read(item.destinationURL), item.originalName) }
    }

    private static func testRenameResultPaths() throws {
        let dirs = try ["one", "two", "three"].map(makeDir)
        let urls = dirs.map { $0.appendingPathComponent("copy.txt") }
        for url in urls { try write(url, "same name") }
        let rules = BatchRenameRules(prefix: "X-")
        var session = BatchRenameSession()
        session.updatePreview(BatchRenamePlan.build(urls: urls, rules: rules))
        let payload = BatchRenameFinishPayload(requestID: "test", succeededCount: 1, failedItems: [
            .init(fileName: "copy.txt", reason: "third", sourcePath: urls[2].path),
            .init(fileName: "copy.txt", reason: "first", sourcePath: urls[0].path),
        ])
        var incomplete = session
        incomplete.finish(payload, rules: rules, completedPaths: nil, destinations: nil)
        try check(incomplete.resultError != nil && !incomplete.plan.canExecute, "结果不全时禁止按同名推断重试")
        let actual = dirs[1].appendingPathComponent("actual.txt").path
        session.finish(payload, rules: rules, completedPaths: [urls[1].path], destinations: [urls[1].path: actual])
        try checkEqual(session.completedDestinations[urls[1].path], actual, "使用实际落点")
        try checkEqual(session.failures, [urls[0].path: "first", urls[2].path: "third"])
    }
}
