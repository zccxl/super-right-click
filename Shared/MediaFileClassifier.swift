import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 文件类型识别与多格式路径排版（主程序、扩展与设置界面共用）
enum MediaFileClassifier {
    /// ImageIO 支持读入的常见图片扩展名（WebP 仅读入不写出）
    static let readableImageExtensions: Set<String> = [
        "heic", "heif", "heics", "jpg", "jpeg", "png", "apng", "webp", "tiff", "tif", "bmp", "gif", "avif",
    ]

    static func isImage(_ url: URL) -> Bool {
        readableImageExtensions.contains(url.pathExtension.lowercased())
    }

    /// 只在后台预览和实际导出时检查内容，菜单分类仍只看扩展名。
    static func singleImageSkipReason(_ source: CGImageSource) -> String? {
        let count = CGImageSourceGetCount(source)
        guard count > 1 else { return nil }
        let type = CGImageSourceGetType(source) as String?
        switch type {
        case UTType.tiff.identifier:
            return L10n.text("多页 TIFF（%@ 页），已跳过以保留所有页面", count)
        case UTType.jpeg.identifier:
            // 普通照片可以带有增益图等附属图像。
            return nil
        case UTType.heic.identifier, UTType.heif.identifier:
            // 静态 HEIF 集合也可能包含多张图，序列才有播放时间信息。
            let properties = CGImageSourceCopyProperties(source, nil) as? [CFString: Any]
            let sequence = properties?[kCGImagePropertyHEICSDictionary] as? [CFString: Any]
            if sequence?[kCGImagePropertyHEICSFrameInfoArray] == nil,
               sequence?[kCGImagePropertyHEICSLoopCount] == nil {
                let frame = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
                let timing = frame?[kCGImagePropertyHEICSDictionary] as? [CFString: Any]
                if timing?[kCGImagePropertyHEICSDelayTime] == nil,
                   timing?[kCGImagePropertyHEICSUnclampedDelayTime] == nil { return nil }
            }
        default:
            break
        }
        return L10n.text("多帧图片（%@ 帧），已跳过以保留所有帧", count)
    }

    static func isPDF(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == "pdf"
    }

    static func isZip(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == "zip"
    }

    static func images(in urls: [URL]) -> [URL] {
        urls.filter(isImage)
    }

    static func pdfs(in urls: [URL]) -> [URL] {
        urls.filter(isPDF)
    }

    /// 右键菜单允许混选，保持各类文件在访达中的原始顺序。
    static func grouped(_ urls: [URL]) -> (images: [URL], pdfs: [URL], zips: [URL]) {
        var images: [URL] = []
        var pdfs: [URL] = []
        var zips: [URL] = []
        for url in urls {
            let ext = url.pathExtension.lowercased()
            if readableImageExtensions.contains(ext) {
                images.append(url)
            } else if ext == "pdf" {
                pdfs.append(url)
            } else if ext == "zip" {
                zips.append(url)
            }
        }
        return (images, pdfs, zips)
    }
}

/// 路径复制的 4 种写法（快捷面板 Q 与右键小工具共用）
enum PathCopyFormat: String, Codable, CaseIterable, Identifiable {
    case shell      // 终端转义路径，如 ~/Desktop/第1.2节\ 接口说明.md
    case tilde      // 用 ~ 简写，如 ~/Desktop/第1.2节 接口说明.md
    case markdown   // Markdown 链接，如 [第1.2节 接口说明.md](file:///...)
    case absolute   // 完整路径，如 /Users/.../第1.2节 接口说明.md

    var id: String { rawValue }

    var title: String {
        switch self {
        case .shell: return L10n.text("终端路径")
        case .tilde: return L10n.text("用 ~ 简写")
        case .markdown: return L10n.text("Markdown 链接")
        case .absolute: return L10n.text("完整路径")
        }
    }

    var shortLabel: String {
        switch self {
        case .shell: return L10n.text("终端路径")
        case .tilde: return L10n.text("~ 简写")
        case .markdown: return "Markdown"
        case .absolute: return L10n.text("完整路径")
        }
    }

    var iconName: String {
        switch self {
        case .shell: return "shell"
        case .tilde: return "tilde"
        case .markdown: return "mdlink"
        case .absolute: return "absolute"
        }
    }

    /// 把文件 URL 格式化为对应的字符串
    func format(_ url: URL) -> String {
        let full = url.path
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let shortened: String
        if full == home {
            shortened = "~"
        } else if full.hasPrefix(home + "/") {
            shortened = "~" + full.dropFirst(home.count)
        } else {
            shortened = full
        }

        switch self {
        case .absolute:
            return full
        case .tilde:
            return shortened
        case .shell:
            return Self.escapeForShell(shortened)
        case .markdown:
            let name = url.lastPathComponent
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "[", with: "\\[")
                .replacingOccurrences(of: "]", with: "\\]")
            let encoded = url.absoluteString
                .replacingOccurrences(of: "(", with: "%28")
                .replacingOccurrences(of: ")", with: "%29")
            return "[\(name)](\(encoded))"
        }
    }

    /// 转义终端特殊字符，保留开头的 ~/ 不转义 ~
    private static func escapeForShell(_ path: String) -> String {
        let prefix: String
        let body: Substring
        if path.hasPrefix("~/") {
            prefix = "~/"
            body = path.dropFirst(2)
        } else if path == "~" {
            return "~"
        } else {
            prefix = ""
            body = path[...]
        }
        let special: Set<Character> = [
            " ", "\t", "\"", "'", "\\", "$", "`", "!", "&", "|", ";", "(", ")", "<", ">", "*", "?", "[", "]", "{", "}", "#",
        ]
        var out = prefix
        out.reserveCapacity(path.count + 8)
        for ch in body {
            if special.contains(ch) { out.append("\\") }
            out.append(ch)
        }
        return out
    }
}

/// 图片处理预设（macOS ImageIO 实测不支持写出 WebP，本版提供 JPG / PNG / HEIC 与两档压缩）
enum ImageProcessPreset: String, Codable, CaseIterable, Identifiable {
    case jpg
    case png
    case heic
    case compressStandard
    case compressSmall

    var id: String { rawValue }

    var title: String {
        switch self {
        case .jpg: return L10n.text("转为 JPG")
        case .png: return L10n.text("转为 PNG")
        case .heic: return L10n.text("转为 HEIC")
        case .compressStandard: return L10n.text("压缩图片（标准）")
        case .compressSmall: return L10n.text("压缩图片（更小体积）")
        }
    }

    var shortLabel: String {
        switch self {
        case .jpg: return L10n.text("转为 JPG")
        case .png: return L10n.text("转为 PNG")
        case .heic: return L10n.text("转为 HEIC")
        case .compressStandard: return L10n.text("标准压缩")
        case .compressSmall: return L10n.text("更小体积")
        }
    }

    /// 固定输出扩展名；压缩档位沿用或归一为适合有损压缩的格式
    var targetExtension: String? {
        switch self {
        case .jpg: return "jpg"
        case .png: return "png"
        case .heic: return "heic"
        case .compressStandard, .compressSmall: return nil
        }
    }

    var supportsQuality: Bool {
        self != .png
    }

    var defaultQuality: Double {
        switch self {
        case .jpg: return 0.85
        case .png: return 1.0
        case .heic: return 0.82
        case .compressStandard: return 0.78
        case .compressSmall: return 0.58
        }
    }
}

struct ImageConvertRequest: Codable, Equatable {
    var preset: ImageProcessPreset
    var quality: Double

    init(preset: ImageProcessPreset, quality: Double? = nil) {
        self.preset = preset
        self.quality = min(max(quality ?? preset.defaultQuality, 0.30), 1.0)
    }

    func encodedPayload() -> String {
        guard let data = try? JSONEncoder().encode(self),
              let str = String(data: data, encoding: .utf8) else {
            return preset.rawValue
        }
        return str
    }

    static func decode(payload: String?) -> ImageConvertRequest? {
        guard let payload, !payload.isEmpty else { return nil }
        if let data = payload.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(ImageConvertRequest.self, from: data) {
            return decoded
        }
        if let preset = ImageProcessPreset(rawValue: payload) {
            return ImageConvertRequest(preset: preset)
        }
        return nil
    }
}
