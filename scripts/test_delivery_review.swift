import AppKit
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// 交付清单的检查和换件比较，样本都是临时目录里的真实文件。
extension TestCore {
    static func testDeliveryReview() throws {
        try testDeliveryPages()
        try testDeliveryMissing()
        try testDeliveryIdentity()
        try testDeliveryDocuments()
        try testDeliveryImages()
        try testDeliveryTruncation()
        try testDeliveryDuplicates()
        try testDeliveryChanges()
    }

    // MARK: - 辅助

    private static func inspect(_ items: [DeliveryItem], since previous: DeliveryReview? = nil) -> DeliveryReview {
        DeliveryInspector.inspect(items, previous: previous)
    }

    private static func item(_ url: URL?, _ label: String = "材料", required: Bool = true,
                             included: Bool = true) -> DeliveryItem {
        DeliveryItem(label: label, required: required, included: included, url: url)
    }

    private static func inspectOne(_ url: URL?, included: Bool = true) -> DeliveryRow {
        inspect([item(url, included: included)]).rows[0]
    }

    /// 和窗口的换件动作一致：换路径，清掉旧的版本和选中时的身份
    private static func replace(_ item: inout DeliveryItem, with url: URL?) {
        item.url = url
        item.version = nil
        item.expected = nil
    }

    /// 手写对象的最小 PDF，用来造签名栏、零页和缺页
    private static func rawPDF(_ url: URL, form: String = "", pages: String = "[3 0 R]", count: Int = 1,
                               more: [String] = []) throws {
        let objects = ["<< /Type /Catalog /Pages 2 0 R \(form) >>", "<< /Type /Pages /Kids \(pages) /Count \(count) >>",
                       "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 300] >>"] + more
        var text = "%PDF-1.7\n"
        var table = ""
        for (index, object) in objects.enumerated() {
            table += String(format: "%010d 00000 n \n", text.utf8.count)
            text += "\(index + 1) 0 obj\n\(object)\nendobj\n"
        }
        let start = text.utf8.count
        text += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n\(table)"
        text += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(start)\n%%EOF\n"
        try write(url, text)
    }

    // MARK: - 页码、总量和缺件

    private static func testDeliveryPages() throws {
        let dir = try makeDir("delivery-pages")
        let form = dir.appendingPathComponent("申请表.PDF"), score = dir.appendingPathComponent("成绩单.pdf")
        let photo = dir.appendingPathComponent("证书.jpg"), signed = dir.appendingPathComponent("合同.docx")
        try makePDF(form, pageWidths: [100, 110])
        try makePDF(score, pageWidths: [120])
        try writeImage(makeNoiseImage(width: 80, height: 60, opaque: true), to: photo, type: .jpeg)
        try write(signed, "原件单独提交")
        let files = [form, score, photo, signed]
        let before = try files.map { (try Data(contentsOf: $0), try unwrap(FileIdentity.capture($0), "身份")) }

        let review = inspect([item(form), item(score), item(nil, required: false), item(photo),
                              item(signed, included: false)])
        try checkEqual(review.rows.map(\.range), [1...2, 3...3, nil, 4...4, nil], "按顺序排页码")
        try checkEqual(review.pageCount, 4)
        try checkEqual(review.totalBytes, [form, score, photo].map(fileSize).reduce(0, +), "只计入合并的文件")
        try check(review.canExport && review.missingCount == 0, "可以导出")
        try check(review.rows.allSatisfy { $0.error == nil && $0.warning == nil && $0.change == nil }, "首次检查没有变动")
        for (row, url) in zip(review.rows.filter { $0.item.url != nil }, files) {
            try checkEqual(row.item.version?.identity, FileIdentity.capture(url), "存回版本 \(url.lastPathComponent)")
        }
        for (url, old) in zip(files, before) {
            try check(try Data(contentsOf: url) == old.0 && FileIdentity.capture(url) == old.1, "原件不变")
        }
        try check(!inspect([]).canExport && !inspect([item(signed, included: false)]).canExport, "没有页面不能导出")
    }

    private static func testDeliveryMissing() throws {
        let dir = try makeDir("delivery-missing")
        let good = dir.appendingPathComponent("a.pdf"), gone = dir.appendingPathComponent("gone.pdf")
        try makePDF(good, pageWidths: [100])
        let review = inspect([item(nil), item(nil, included: false), item(nil, required: false), item(gone),
                              item(gone, required: false), item(good)])
        try checkEqual(review.missingCount, 3, "必需项没有文件才算缺件")
        try checkEqual(review.rows.map { $0.error != nil }, [true, true, false, true, true, false])
        try checkEqual(review.rows[0].error, "缺少必需材料")
        try checkEqual(review.rows[3].error, Problem.gone.reason)
        try check(!review.canExport && review.pageCount == 1, "缺件时不能导出")
        try checkEqual(inspectOne(gone, included: false).error, Problem.gone.reason, "单独保留的原件也要存在")
    }

    // MARK: - 文件身份

    private static func testDeliveryIdentity() throws {
        let dir = try makeDir("delivery-identity")
        let file = dir.appendingPathComponent("a.pdf")
        try makePDF(file, pageWidths: [100])
        var selected = item(file)
        selected.expected = FileIdentity.capture(file)
        try check(inspect([selected]).canExport, "与选中时一致")

        var checked = inspect([item(file)]).rows[0].item
        let again = inspect([checked]).rows[0]
        try check(again.error == nil && again.pages == 1, "再次检查仍一致")
        // 同一个文件换了扩展名，不能沿用按 PDF 读出的结果
        let renamed = dir.appendingPathComponent("a.png")
        try FileManager.default.linkItem(at: file, to: renamed)
        var disguised = item(renamed)
        disguised.version = inspect([item(file)]).rows[0].item.version // 先按 PDF 读一次，存下结果
        try checkContains(inspect([disguised]).rows[0].error ?? "", "图片打不开")
        try FileManager.default.removeItem(at: renamed)
        replace(&checked, with: file)
        checked = inspect([checked]).rows[0].item
        // 只改扩展属性，内容、大小和修改时间都不变，与在「预览」里打开过的效果相同
        usleep(2000)
        try check(setxattr(file.path, "com.apple.lastuseddate#PS", "x", 1, 0, 0) == 0, "写入扩展属性")
        var row = inspect([checked]).rows[0]
        try checkContains(row.error ?? "", "属性有变动")
        try check(inspect([selected]).canExport, "选中后只改属性不算换文件")
        replace(&checked, with: file)
        checked = inspect([checked]).rows[0].item

        let approved = try unwrap(checked.version, "版本")

        // 同一路径换成另一份文件
        try FileManager.default.removeItem(at: file)
        try makePDF(file, pageWidths: [100, 200])
        row = inspect([checked]).rows[0]
        try checkContains(row.error ?? "", "加入清单后有改动")
        try check(row.pages == 0 && row.item.version?.identity == approved.identity, "不悄悄换成新版本")
        try check(inspect([row.item]).rows[0].error != nil, "再查一次仍然要求重新选择")
        let mismatch = inspect([selected]).rows[0]
        try checkContains(mismatch.error ?? "", "和选中时不一样")
        try check(mismatch.item.version == nil && inspect([mismatch.item]).rows[0].error != nil, "不记录换掉的文件")
        replace(&row.item, with: file)
        try checkEqual(inspect([row.item]).rows[0].pages, 2, "明确换件后按新文件检查")

        let link = dir.appendingPathComponent("link.pdf"), alias = dir.appendingPathComponent("alias.pdf")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        try URL.writeBookmarkData(file.bookmarkData(options: .suitableForBookmarkFile), to: alias)
        for url in [link, alias] {
            try checkContains(inspectOne(url).error ?? "", "替身或符号链接")
            try checkContains(inspectOne(url, included: false).error ?? "", "替身或符号链接")
        }
        let folder = dir.appendingPathComponent("folder.pdf", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try checkContains(inspectOne(folder).error ?? "", "只能合并 PDF 和图片")
        let secret = dir.appendingPathComponent("secret.pdf")
        try FileManager.default.copyItem(at: file, to: secret)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: secret.path)
        try checkEqual(inspectOne(secret).error, Problem.noPermission.reason, "没有权限不说成损坏")
    }

    // MARK: - PDF 和图片内容

    private static func testDeliveryDocuments() throws {
        let dir = try makeDir("delivery-documents")
        func file(_ name: String) -> URL { dir.appendingPathComponent(name) }
        try makePDF(file("good.pdf"), pageWidths: [100, 200])
        let data = try Data(contentsOf: file("good.pdf"))
        try data.prefix(data.count * 9 / 10).write(to: file("cut.pdf"))
        try Data().write(to: file("empty.pdf"))
        try rawPDF(file("zero.pdf"), pages: "[]", count: 0)
        for name in ["cut.pdf", "empty.pdf", "zero.pdf"] {
            let row = inspectOne(file(name))
            try check(row.pages == 0 && row.item.version != nil, name)
            try checkContains(row.error ?? "", "打不开或没有页面", name)
        }
        try rawPDF(file("lost-page.pdf"), pages: "[3 0 R 9 0 R]", count: 2)
        try checkContains(inspectOne(file("lost-page.pdf")).error ?? "", "第 2 页读不出来")
        try makeEncryptedPDF(file("locked.pdf"))
        try checkContains(inspectOne(file("locked.pdf")).error ?? "", "PDF 已加密")
        try checkEqual(inspectOne(file("locked.pdf"), included: false).error, nil, "加密原件可以单独保留")
        try write(file("notes.txt"), "x")
        try checkContains(inspectOne(file("notes.txt")).error ?? "", "只能合并 PDF 和图片")

        var box = CGRect(x: 0, y: 0, width: 100, height: 100)
        let limits: [CFString: Any] = [kCGPDFContextOwnerPassword: "owner", kCGPDFContextAllowsCopying: false]
        let context = try unwrap(CGContext(file("limited.pdf") as CFURL, mediaBox: &box, limits as CFDictionary), "PDF")
        context.beginPDFPage(nil)
        context.endPDFPage()
        context.closePDF()
        let limited = inspectOne(file("limited.pdf"))
        try check(limited.pages == 0, "不用密码就能打开的加密文件也不合并")
        try checkContains(limited.error ?? "", "PDF 已加密")
        try checkEqual(inspectOne(file("limited.pdf"), included: false).error, nil)

        let signature = "<< /Type /Sig /Filter /Adobe.PPKLite /ByteRange [0 10 20 10] /Contents <00> >>"
        let fields = "/AcroForm << /Fields [4 0 R] /SigFlags 3 >>"
        let forms: [(String, [String], Bool)] = [
            ("signed.pdf", ["<< /FT /Sig /T (S) /V 5 0 R >>", signature], true),
            ("nested.pdf", ["<< /FT /Sig /T (P) /Kids [5 0 R] >>", "<< /T (S) /V 6 0 R >>", signature], true),
            ("blank.pdf", ["<< /FT /Sig /T (S) >>"], false), ("text.pdf", ["<< /FT /Tx /T (S) /V (Sig) >>"], false),
            ("loop.pdf", ["<< /T (S) /Kids [4 0 R 4 0 R] >>"], false),
        ]
        for (name, objects, isSigned) in forms {
            try rawPDF(file(name), form: fields, more: objects)
            let row = inspectOne(file(name))
            try check(row.error == nil && row.pages == 1, name)
            try checkEqual(row.warning?.contains("含电子签名") ?? false, isSigned, name)
        }
        try checkEqual(inspectOne(file("signed.pdf"), included: false).warning, nil, "已单独保留就不再提醒")
    }

    private static func testDeliveryImages() throws {
        let dir = try makeDir("delivery-images")
        let image = makeNoiseImage(width: 160, height: 120, opaque: true)
        for (ext, type) in [("jpg", UTType.jpeg), ("png", .png), ("heic", .heic), ("tiff", .tiff), ("bmp", .bmp),
                            ("gif", .gif)] {
            let good = dir.appendingPathComponent("good.\(ext)"), cut = dir.appendingPathComponent("cut.\(ext)")
            try writeImage(image, to: good, type: type)
            let row = inspectOne(good)
            try check(row.error == nil && row.pages == 1 && row.warning == nil, "完整的 \(ext)：\(row.error ?? "")")
            let data = try Data(contentsOf: good)
            try data.prefix(data.count * 7 / 10).write(to: cut)
            try check(inspectOne(cut).error != nil, "没下载完的 \(ext) 不能合并")
            if ext == "jpg" || ext == "png" {
                // 末尾附加数据的照片仍是完整图片
                try (data + Data(repeating: 1, count: 64)).write(to: cut)
                try checkEqual(inspectOne(cut).error, nil, "带附加数据的 \(ext)")
            }
        }
        for (name, type) in [("pages.tiff", UTType.tiff), ("frames.gif", .gif)] {
            let url = dir.appendingPathComponent(name)
            let output = try unwrap(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 3, nil), name)
            for _ in 0..<3 { CGImageDestinationAddImage(output, image, nil) }
            try check(CGImageDestinationFinalize(output), name)
            try checkContains(inspectOne(url).error ?? "", "含 3 页或帧")
            try checkEqual(inspectOne(url, included: false).error, nil, "多页图可以单独保留")
        }
        let fake = dir.appendingPathComponent("fake.png"), broken = dir.appendingPathComponent("broken.jpg")
        try makePDF(fake, pageWidths: [100])
        try write(broken, "not an image")
        for url in [fake, broken] { try checkContains(inspectOne(url).error ?? "", "图片打不开", url.lastPathComponent) }
    }

    // MARK: - 重复和重名

    private static func testDeliveryDuplicates() throws {
        let dir = try makeDir("delivery-duplicates")
        let other = dir.appendingPathComponent("下载", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let a = dir.appendingPathComponent("a.pdf"), hard = dir.appendingPathComponent("b.pdf")
        let namesake = other.appendingPathComponent("A.pdf")
        try makePDF(a, pageWidths: [100])
        try makePDF(namesake, pageWidths: [100])
        try FileManager.default.linkItem(at: a, to: hard)

        let review = inspect([item(a), item(a), item(hard), item(namesake)])
        try checkEqual(review.rows.map { $0.error != nil }, [false, true, true, false], "重复项只标后面的")
        try checkEqual(review.rows[1].error, "和第 1 项重复，是同一个文件")
        try checkEqual(review.rows[2].error, "和第 1 项重复，是同一个文件的另一个名字")
        try checkEqual(review.rows[0].warning, "和第 4 项同名但不是同一个文件，请核对来源")
        try checkEqual(review.rows[3].warning, "和第 1 项同名但不是同一个文件，请核对来源", "同一个文件只列一次")
        try checkEqual(review.rows[2].warning, nil)

        let kept = inspect([item(a, included: false), item(a), item(hard)])
        try check(kept.rows[1].error == nil && kept.rows[1].warning?.contains("和第 1 项重复") == true,
                  "合并一份、单独保留一份只提醒")
        try checkContains(kept.rows[2].error ?? "", "和第 2 项重复")
        try check(inspect([item(a), item(namesake)]).canExport, "重名只提醒")

        var crowd: [DeliveryItem] = []
        for index in 0..<6 {
            let folder = dir.appendingPathComponent("来源 \(index)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent("封面.pdf")
            try makePDF(file, pageWidths: [100])
            crowd.append(item(file))
        }
        let crowded = inspect(crowd)
        try checkEqual(crowded.rows[1].warning, "和第 1、3、4 项等 5 个文件同名但不是同一个文件，请核对来源", "只列前几项")
        try checkEqual(crowded.rows[5].warning, "和第 1、2、3 项等 5 个文件同名但不是同一个文件，请核对来源")
    }

    /// 长度字段可能是任意值，核对结尾时不能越界或溢出。
    private static func testDeliveryTruncation() throws {
        func isTruncated(_ bytes: [UInt8], _ type: UTType) -> Bool {
            bytes.withUnsafeBytes { DeliveryInspector.isTruncated($0, type: type) }
        }
        func ascii(_ text: String) -> [UInt8] { Array(text.utf8) }
        let max4 = [UInt8](repeating: 0xFF, count: 4), png: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        let box: [UInt8] = [0, 0, 0, 16] + ascii("ftypheic") + [0, 0, 0, 0]
        let long: [UInt8] = [0, 0, 0, 1] + ascii("mdat")
        let bad: [(String, [UInt8], UTType)] = [
            ("PNG 块长度", png + max4 + ascii("IDAT") + max4, .png), ("PNG 结尾长度", png + max4 + ascii("IEND") + max4, .png),
            ("JPEG 段长度", [0xFF, 0xD8, 0xFF, 0xE1, 0xFF, 0xFF, 0], .jpeg), ("JPEG 全是标记", [UInt8](repeating: 0xFF, count: 99), .jpeg),
            ("盒子长度", box + max4 + ascii("mdat"), .heic), ("8 字节最大长度", box + long + max4 + max4, .heic),
            ("8 字节负数长度", box + long + [0x80, 0, 0, 0, 0, 0, 0, 0], .heic), ("8 字节长度太小", box + long + [0, 0, 0, 0, 0, 0, 0, 0], .heic),
            ("8 字节长度不全", box + long + [0, 0], .heic), ("盒子长度太小", box + [0, 0, 0, 2] + ascii("mdat"), .heic),
            ("WebP 长度", ascii("RIFF") + max4 + ascii("WEBP"), .webP), ("BMP 长度", ascii("BM") + max4, .bmp),
        ]
        for (name, bytes, type) in bad { try check(isTruncated(bytes, type), name) }
        try check(!isTruncated(box + long + [0, 0, 0, 0, 0, 0, 0, 16], .heic), "8 字节长度正常")
        try check(!isTruncated(box + [0, 0, 0, 0] + ascii("mdat") + max4, .heic), "长度为零表示到文件末尾")
        for (_, bytes, _) in bad {
            for type in [UTType.png, .jpeg, .heic, .webP, .bmp, .tiff] {
                for count in 0...bytes.count { _ = isTruncated(Array(bytes.prefix(count)), type) }
            }
        }
    }

    // MARK: - 换件、换序和取舍

    private static func testDeliveryChanges() throws {
        let dir = try makeDir("delivery-changes")
        func pdf(_ name: String, _ pages: Int) throws -> URL {
            let url = dir.appendingPathComponent(name)
            try makePDF(url, pageWidths: (0..<pages).map { 100 + CGFloat($0) })
            return url
        }
        let old = try pdf("申请表.pdf", 2), new = try pdf("申请表-补签.pdf", 3)
        let first = inspect([item(old), item(try pdf("成绩单.pdf", 1)), item(try pdf("证书.pdf", 1))])
        var items = first.rows.map(\.item)
        try check(inspect(items, since: first).rows.allSatisfy { $0.change == nil }, "没有变动")

        replace(&items[0], with: new)
        let second = inspect(items, since: first)
        let more = ByteCountFormatter.string(fromByteCount: fileSize(new) - fileSize(old), countStyle: .file)
        try checkEqual(second.rows.map(\.change),
                       ["已换件 · 从 2 页变为 3 页 · 增加 \(more) · 原第 1–2 页，现第 1–3 页", "原第 3 页，现第 4 页", "原第 4 页，现第 5 页"])
        replace(&items[0], with: old)
        try checkContains(inspect(items, since: second).rows[0].change ?? "", "减少 \(more)")

        // 页数不变时，后面的项目不受影响
        items = first.rows.map(\.item)
        let same = dir.appendingPathComponent("成绩单-同页.pdf")
        try FileManager.default.copyItem(at: items[1].url!, to: same)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000)],
                                              ofItemAtPath: same.path)
        replace(&items[1], with: same)
        try checkEqual(inspect(items, since: first).rows.map(\.change),
                       [nil, "已换件 · 仍是 1 页 · 体积不变 · 第 3 页", nil])

        items = first.rows.map(\.item)
        items.swapAt(0, 1)
        try checkEqual(inspect(items, since: first).rows.map(\.change),
                       ["原第 3 页，现第 1 页", "原第 1–2 页，现第 2–3 页", nil], "换序")
        items = first.rows.map(\.item)
        items[0].included = false
        try checkEqual(inspect(items, since: first).rows.map(\.change),
                       ["改为单独保留 · 原第 1–2 页", "原第 3 页，现第 1 页", "原第 4 页，现第 2 页"])
        items = Array(first.rows.map(\.item).dropFirst())
        items.append(item(new))
        try checkEqual(inspect(items, since: first).rows.map(\.change),
                       ["原第 3 页，现第 1 页", "原第 4 页，现第 2 页", "新加入 · 第 3–5 页"], "移除和加入")

        // 有一项读不出来时，后面的页码还没定，不报错误的变动；补好后照常和上一版比较
        items = first.rows.map(\.item)
        let broken = dir.appendingPathComponent("broken.pdf")
        try write(broken, "x")
        replace(&items[0], with: broken)
        let pending = inspect(items, since: first)
        try check(pending.rows.allSatisfy { $0.change == nil } && !pending.canExport, "未定的页码不比较")
        replace(&items[0], with: new)
        try checkEqual(inspect(items, since: pending).rows.map(\.change), ["新加入 · 第 1–3 页", nil, nil])
        try checkEqual(inspect(items, since: first).rows[2].change, "原第 4 页，现第 5 页")
    }
}
