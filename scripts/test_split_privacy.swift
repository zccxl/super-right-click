import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

extension TestCore {
    static func testSplitPrivacy() throws {
        try testSplitImagePrivacy()
        try testSplitPDFPrivacy()
        try testSplitFilePrivacy()
        try testSplitBudget()
    }

    // MARK: - 照片

    private static let secret = "SPLIT_SECRET_MARK"

    private static let gps: [CFString: Any] = [
        kCGImagePropertyGPSLatitude: 31.2, kCGImagePropertyGPSLatitudeRef: "N",
        kCGImagePropertyGPSLongitude: 121.4, kCGImagePropertyGPSLongitudeRef: "E"
    ]

    private static func photo(_ properties: [CFString: Any] = [:], type: UTType = .jpeg, width: Int = 48) throws -> Data {
        let data = NSMutableData()
        let writer = try unwrap(CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil), "照片")
        CGImageDestinationAddImage(writer, makeNoiseImage(width: width, height: 32, opaque: true), properties as CFDictionary)
        try check(CGImageDestinationFinalize(writer), "写入照片")
        return data as Data
    }

    /// 检查两种用法的提示，并确认原件未变、提示不含具体内容。
    private static func notes(_ data: Data, _ name: String, in folder: URL) throws -> (merged: [String], separate: [String]) {
        let url = folder.appendingPathComponent(name)
        try data.write(to: url)
        return try notes(url)
    }

    private static func notes(_ url: URL) throws -> (merged: [String], separate: [String]) {
        let merged = DeliveryItem(label: "合并", url: url)
        let separate = DeliveryItem(label: "附件", included: false, url: url)
        let before = try? FileIdentity.version(of: url)
        var privacy = SplitPrivacy()
        let found = privacy.inspect([merged, separate])
        if let before { try check(FileIdentity.version(of: url).unchangedContent(comparedTo: before), "检查不改原件") }
        try check(!found.values.contains(where: \.isEmpty), "没有提示时不返回空项")
        for text in found.values.joined() {
            try check(!text.contains(secret) && !text.contains("31.2") && !text.contains(url.lastPathComponent), "不显示具体内容：\(text)")
        }
        return (found[merged.id] ?? [], found[separate.id] ?? [])
    }

    private static func testSplitImagePrivacy() throws {
        let folder = try makeDir("分版照片")
        let location = "照片带有拍摄位置，会随原件带出", credits = "照片带有作者、版权或说明，会随原件带出"
        let camera: [CFString: Any] = [
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Camera", kCGImagePropertyTIFFModel: "One"],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:12:01 10:00:00",
                                             kCGImagePropertyExifUserComment: "Screenshot"]
        ]
        let cases: [(String, UTType, [CFString: Any], [String])] = [
            ("普通.jpg", .jpeg, camera, []),
            ("普通.png", .png, camera, []),
            ("位置.jpg", .jpeg, [kCGImagePropertyGPSDictionary: gps], [location]),
            ("位置.heic", .heic, [kCGImagePropertyGPSDictionary: gps], [location]),
            ("位置.png", .png, [kCGImagePropertyGPSDictionary: gps], [location]),
            ("作者.jpg", .jpeg, [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFArtist: secret]], [credits]),
            ("版权.tiff", .tiff, [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCopyright: secret]], [credits]),
            ("备注.jpg", .jpeg, [kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: secret]], [credits]),
            ("说明.jpg", .jpeg, [kCGImagePropertyIPTCDictionary: [kCGImagePropertyIPTCCaptionAbstract: secret]], [credits]),
            ("关键词.jpg", .jpeg, [kCGImagePropertyIPTCDictionary: [kCGImagePropertyIPTCKeywords: [secret]]], [credits]),
            ("城市.jpg", .jpeg, [kCGImagePropertyIPTCDictionary: [kCGImagePropertyIPTCCity: secret]], [location]),
            ("都有.jpg", .jpeg, [kCGImagePropertyGPSDictionary: gps,
                                kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFArtist: secret]], [location, credits])
        ]
        for (name, type, properties, expected) in cases {
            let found = try notes(photo(properties, type: type), name, in: folder)
            try checkEqual(found.separate, expected, name)
            try checkEqual(found.merged, [], "图片合并时附带信息已去掉：\(name)")
        }
        try checkEqual(notes(Data("坏图".utf8), "损坏.jpg", in: folder).separate, ["读不出附带信息，请人工核对"])

        let url = folder.appendingPathComponent("同名换件.jpg")
        try photo().write(to: url)
        var item = DeliveryItem(label: "照片", included: false, url: url)
        var privacy = SplitPrivacy()
        item.version = try FileIdentity.version(of: url)
        try check(privacy.inspect([item]).isEmpty, "普通照片")
        try photo([kCGImagePropertyGPSDictionary: gps]).write(to: url, options: .atomic)
        item.version = try FileIdentity.version(of: url)
        try checkEqual(privacy.inspect([item])[item.id], [location], "同路径换件重新扫描")
        item.included = true
        try check(privacy.inspect([item]).isEmpty, "改成合并不能沿用附件提醒")
        item.included = false
        try checkEqual(privacy.inspect([item])[item.id], [location], "恢复附件仍提示定位")
    }

    // MARK: - PDF

    private struct PDFSample {
        var info = ""
        var catalog = ""
        var page = ""
        var image: Data?
        var objects: [String] = [] // 从 7 号开始
        var trailer = ""

        var data: Data {
            let content = image == nil ? "" : "q 100 0 0 100 0 0 cm /I Do Q"
            var bodies: [(String, Data?)] = [
                ("<< /Type /Catalog /Pages 2 0 R \(catalog) >>", nil),
                ("<< /Type /Pages /Kids [3 0 R] /Count 1 >>", nil),
                ("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 100 100] /Contents 4 0 R "
                    + "/Resources << \(image == nil ? "" : "/XObject << /I 6 0 R >>") >> \(page) >>", nil),
                ("<< /Length \(content.utf8.count) >>", Data(content.utf8)),
                ("<< /Producer (Test) /Title (Report) \(info) >>", nil),
                image.map { ("<< /Type /XObject /Subtype /Image /Width 48 /Height 32 /ColorSpace /DeviceRGB "
                    + "/BitsPerComponent 8 /Filter /DCTDecode /Length \($0.count) >>", $0) } ?? ("null", nil)
            ]
            bodies += objects.map { ($0, nil) }
            var data = Data("%PDF-1.7\n".utf8)
            var offsets: [Int] = []
            for (index, body) in bodies.enumerated() {
                offsets.append(data.count)
                data += Data("\(index + 1) 0 obj\n\(body.0)\n".utf8)
                if let stream = body.1 { data += Data("stream\n".utf8) + stream + Data("\nendstream\n".utf8) }
                data += Data("endobj\n".utf8)
            }
            let start = data.count
            data += Data("xref\n0 \(bodies.count + 1)\n0000000000 65535 f \n".utf8)
            for offset in offsets { data += Data(String(format: "%010d 00000 n \n", offset).utf8) }
            return data + Data(("trailer\n<< /Size \(bodies.count + 1) /Root 1 0 R /Info 5 0 R \(trailer) >>\n"
                + "startxref\n\(start)\n%%EOF\n").utf8)
        }
    }

    private static func testSplitPDFPrivacy() throws {
        let folder = try makeDir("分版 PDF")
        let box = "/Type /Annot /P 3 0 R /Rect [10 10 40 40]"
        func form(_ field: String, _ more: String...) -> PDFSample {
            PDFSample(catalog: "/AcroForm << /Fields [7 0 R] >>", page: "/Annots [7 0 R]", objects: [field] + more)
        }
        let author = "PDF 带有作者、说明或关键词，会随原件带出"
        let comments = (["批注合并后仍会保留，可能含批注人和修改意见"], ["PDF 带有批注，会随原件带出"])
        let filled = (["表单里已填的内容合并后仍会保留"], ["PDF 表单里已填的内容会随原件带出"])
        let xmp = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">\
        <rdf:Description xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:creator><rdf:Seq><rdf:li>\(secret)</rdf:li>\
        </rdf:Seq></dc:creator></rdf:Description></rdf:RDF></x:xmpmeta>
        """
        let cases: [(String, PDFSample, ([String], [String]))] = [
            ("普通", PDFSample(), ([], [])),
            ("空作者", PDFSample(info: "/Author ( ) /Subject ()"), ([], [])),
            ("作者", PDFSample(info: "/Author (\(secret))"), ([], [author])),
            ("XMP 作者", PDFSample(catalog: "/Metadata 7 0 R",
                                 objects: ["<< /Type /Metadata /Subtype /XML /Length \(xmp.utf8.count) >>\nstream\n\(xmp)\nendstream"]),
             ([], [author])),
            ("链接", PDFSample(page: "/Annots [7 0 R]", objects: ["<< \(box) /Subtype /Link >>"]), ([], [])),
            ("批注", PDFSample(page: "/Annots [7 0 R]",
                             objects: ["<< \(box) /Subtype /Text /T (\(secret)) /Contents (\(secret)) >>"]), comments),
            ("内嵌文件", PDFSample(catalog: "/Names << /EmbeddedFiles << /Names [(a) 7 0 R] >> >>",
                               objects: ["<< /Type /Filespec /F (\(secret)) >>"]), ([], ["PDF 里内嵌了其他文件，请打开核对"])),
            ("空白表单", form("<< \(box) /Subtype /Widget /FT /Tx /T (a) >>"), ([], [])),
            ("值与默认值相同", form("<< \(box) /Subtype /Widget /FT /Tx /T (a) /V (x) /DV (x) >>"), filled),
            ("未勾选", form("<< \(box) /Subtype /Widget /FT /Btn /T (a) /V /Off >>"), ([], [])),
            ("已勾选", form("<< \(box) /Subtype /Widget /FT /Btn /T (a) /V /Yes >>"), filled),
            ("已填", form("<< \(box) /Subtype /Widget /FT /Tx /T (a) /V (\(secret)) >>"), filled),
            ("父字段已填", PDFSample(page: "/Annots [7 0 R]", objects: [
                "<< \(box) /Subtype /Widget /Parent 8 0 R >>", "<< /FT /Tx /T (a) /V (\(secret)) /Kids [7 0 R] >>"]), filled),
            ("循环字段", form("<< \(box) /Subtype /Widget /FT /Tx /T (a) /Parent 7 0 R >>"),
             (["没能查完整份 PDF，请人工核对"], ["没能查完整份 PDF，请人工核对"])),
            ("未签名", form("<< \(box) /Subtype /Widget /FT /Sig /T (s) >>"), ([], [])),
            ("已签名", form("<< \(box) /Subtype /Widget /FT /Sig /T (s) /V 8 0 R >>",
                         "<< /Type /Sig /Name (\(secret)) /ByteRange [0 1 2 3] /Contents <00> >>"),
             (["含电子签名，合并后签名图样可能仍会显示"], ["含电子签名，签名人信息会随原件带出"])),
            ("普通扫描", PDFSample(image: try photo()), ([], [])),
            ("带位置的照片", PDFSample(image: try photo([kCGImagePropertyGPSDictionary: gps])),
             (["PDF 里的照片可能带有拍摄位置，合并后仍会保留"], ["PDF 里的照片可能带有拍摄位置，会随原件带出"])),
            ("带作者的照片", PDFSample(image: try photo([kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFArtist: secret]])),
             (["PDF 里的照片可能带有作者或说明，合并后仍会保留"], ["PDF 里的照片可能带有作者或说明，会随原件带出"]))
        ]
        for (name, sample, expected) in cases {
            let found = try notes(sample.data, "\(name).pdf", in: folder)
            try checkEqual(found.merged, expected.0, "合并 \(name)")
            try checkEqual(found.separate, expected.1, "附件 \(name)")
        }

        // 照片开头跨过 4 MB 分块边界也要找到
        let tail = "\nendstream", base = PDFSample(image: try photo([kCGImagePropertyGPSDictionary: gps])).data
        let start = try unwrap(base.range(of: Data([0xFF, 0xD8, 0xFF])), "嵌入的照片").lowerBound
        for shift in [-2, -1, 0, 1] {
            let filler = (4 << 20) + shift - start
            let shifted = base[..<start] + Data(repeating: 0x20, count: filler) + base[start...]
            try check(shifted.range(of: Data(tail.utf8)) != nil, "样本完整")
            let found = try notes(shifted, "分块 \(shift).pdf", in: folder)
            try check(found.merged.contains("PDF 里的照片可能带有拍摄位置，合并后仍会保留"), "分块边界 \(shift)")
        }

        let plain = folder.appendingPathComponent("加密前.pdf"), locked = folder.appendingPathComponent("加密.pdf")
        try makePDF(plain, pageWidths: [90])
        try check(unwrap(PDFDocument(url: plain), "原文").write(to: locked, withOptions: [
            .userPasswordOption: "user", .ownerPasswordOption: "owner"]), "写入加密 PDF")
        try checkEqual(notes(locked).separate, ["没能查完整份 PDF，请人工核对"], "加密")
        let broken = try notes(Data("坏文件".utf8), "损坏.pdf", in: folder)
        try checkEqual(broken.merged, ["读不出附带信息，请人工核对"])
        try checkEqual(broken.separate, broken.merged)
        try testSplitMergeKeepsWhatIsReported(folder)
    }

    /// 提示说会保留或会去掉的内容，用真实导出核对。
    private static func testSplitMergeKeepsWhatIsReported(_ folder: URL) throws {
        let box = "/Type /Annot /P 3 0 R /Rect [10 10 40 40]"
        let source = folder.appendingPathComponent("核对.pdf"), merged = folder.appendingPathComponent("核对成品.pdf")
        try PDFSample(info: "/Author (\(secret))", catalog: "/AcroForm << /Fields [8 0 R] >>", page: "/Annots [7 0 R 8 0 R]",
                      image: photo([kCGImagePropertyGPSDictionary: gps]), objects: [
                          "<< \(box) /Subtype /Text /T (\(secret)) /Contents (note) >>",
                          "<< \(box) /Subtype /Widget /FT /Tx /T (a) /V (value) >>"]).data.write(to: source)
        _ = try DeliveryExporter.export([DeliveryInput(url: source, version: FileIdentity.version(of: source), pages: 1)],
                                        to: merged, parentIdentity: FileIdentity.read(folder), maxBytes: nil, compress: false) { _ in }
        try checkEqual(notes(merged).separate, ["PDF 带有批注，会随原件带出", "PDF 表单里已填的内容会随原件带出",
                                               "PDF 里的照片可能带有拍摄位置，会随原件带出"], "作者去掉，其余保留")
    }

    // MARK: - 其他文件

    private static func testSplitFilePrivacy() throws {
        let folder = try makeDir("分版附件")
        let unknown = "查不到这类文件是否带有作者、批注或修订记录，请人工核对"
        for (name, expected) in [("说明.txt", []), ("表.csv", []), ("数据.json", []), ("合同.docx", [unknown]),
                                 ("材料.zip", [unknown]), ("文稿.rtf", [unknown]), ("无扩展名", [unknown])] as [(String, [String])] {
            try checkEqual(notes(Data("内容".utf8), name, in: folder).separate, expected, name)
        }
        let nested = folder.appendingPathComponent("资料", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: false)
        try checkEqual(notes(nested).separate, ["没有检查文件夹里的内容，请人工核对"])
        try checkEqual(notes(folder.appendingPathComponent("不存在.docx")).separate, ["读不出附带信息，请人工核对"])
        var privacy = SplitPrivacy()
        try check(privacy.inspect([DeliveryItem(label: "空位")]).isEmpty, "空位不提示")

        let remarked = folder.appendingPathComponent("说明.txt")
        for (comment, expected) in [("", []), (secret, ["带有访达注释，会随原件带出"])] as [(String, [String])] {
            let value = try PropertyListSerialization.data(fromPropertyList: comment, format: .binary, options: 0)
            let status = value.withUnsafeBytes {
                setxattr(remarked.path, "com.apple.metadata:kMDItemFinderComment", $0.baseAddress, value.count, 0, 0)
            }
            try checkEqual(status, 0, "写入注释")
            let found = try notes(remarked)
            try checkEqual(found.separate, expected, "访达注释")
            try checkEqual(found.merged, [], "合并不带注释")
        }
    }

    // MARK: - 体积

    private static func testSplitBudget() throws {
        let folder = try makeDir("分版体积")
        func item(_ name: String, _ data: Data, included: Bool = true) throws -> DeliveryItem {
            let url = folder.appendingPathComponent(name)
            try data.write(to: url)
            return DeliveryItem(label: name, included: included, url: url)
        }
        try checkEqual(SplitBudget.estimate(DeliveryReview()), 0, "空清单")
        let attachment = try item("附件.docx", Data(count: 12_345), included: false)
        try checkEqual(SplitBudget.estimate(DeliveryInspector.inspect([attachment], previous: nil)), 12_345, "独立附件按原大小")

        let nested = folder.appendingPathComponent("资料", isDirectory: true)
        try FileManager.default.createDirectory(at: nested.appendingPathComponent("内层"), withIntermediateDirectories: true)
        try Data(count: 700).write(to: nested.appendingPathComponent("一"))
        try Data(count: 300).write(to: nested.appendingPathComponent("内层/二"))
        let directory = DeliveryItem(label: "资料", included: false, url: nested)
        try checkEqual(SplitBudget.estimate(DeliveryInspector.inspect([directory], previous: nil)), 0, "不遍历无法导出的文件夹")

        let missing = DeliveryItem(label: "缺件")
        let broken = try item("坏.jpg", Data(count: 5_000))
        try checkEqual(SplitBudget.estimate(DeliveryInspector.inspect([missing, broken], previous: nil)), 0, "缺件和坏图不计")

        // JPEG 和 PDF 基本保持原大小，预估应贴近真实成品
        let scan = folder.appendingPathComponent("扫描.pdf")
        try PDFSample(image: photo(width: 48)).data.write(to: scan)
        let merged = try [item("照片.jpg", photo(width: 2_000)), DeliveryItem(label: "扫描", url: scan)]
        let review = DeliveryInspector.inspect(merged + [attachment], previous: nil)
        let inputs = try review.rows.filter { $0.pages > 0 }.map {
            DeliveryInput(url: try unwrap($0.item.url, "原件"), version: try unwrap($0.item.version, "版本"), pages: $0.pages)
        }
        let result = try DeliveryExporter.export(inputs, to: folder.appendingPathComponent("成品.pdf"),
                                                 parentIdentity: FileIdentity.read(folder), maxBytes: nil, compress: false) { _ in }
        let actual = Double(result.bytes + 12_345), estimate = Double(SplitBudget.estimate(review))
        try check(abs(estimate - actual) < actual * 0.1, "预估 \(estimate)，实际 \(actual)")
    }
}
