import AppKit

/// 棱光图标工厂：按设计规范以 16×16 矢量路径渲染全部 42 枚双色棱光图标，
/// 支持深浅外观自适应、@2x 像素对齐、按尺寸/外观/状态缓存，并保留旧版方法签名兼容 MenuCatalog 与 SettingsUI。
enum MenuIconFactory {
    // MARK: - 语义色板（保留旧公开静态属性，兼容冻结契约 MenuCatalog / SettingsUI）

    static let blue = NSColor(srgbRed: 0.00, green: 0.36, blue: 0.71, alpha: 1)
    static let folderBlue = NSColor(srgbRed: 0.25, green: 0.62, blue: 1.00, alpha: 1)
    static let green = NSColor(srgbRed: 0.03, green: 0.42, blue: 0.34, alpha: 1)
    static let orange = NSColor(srgbRed: 0.60, green: 0.29, blue: 0.00, alpha: 1)
    static let amber = NSColor(srgbRed: 0.60, green: 0.29, blue: 0.00, alpha: 1)
    static let teal = NSColor(srgbRed: 0.00, green: 0.43, blue: 0.47, alpha: 1)
    static let red = NSColor(srgbRed: 0.72, green: 0.20, blue: 0.09, alpha: 1)
    static let steel = NSColor(srgbRed: 0.21, green: 0.37, blue: 0.56, alpha: 1)
    static let indigo = NSColor(srgbRed: 0.22, green: 0.31, blue: 0.69, alpha: 1)
    static let purple = NSColor(srgbRed: 0.40, green: 0.26, blue: 0.71, alpha: 1)
    static let gray = NSColor(srgbRed: 0.27, green: 0.35, blue: 0.45, alpha: 1)
    static let silver = NSColor(srgbRed: 0.50, green: 0.56, blue: 0.65, alpha: 1)

    // MARK: - 棱光色板

    enum Tone: String {
        case blue, cyan, green, indigo, violet, pink, ice, amber, red, off

        func color(dark: Bool) -> NSColor {
            switch (self, dark) {
            case (.blue, false):   return Self.hex(0x005BB4)
            case (.blue, true):    return Self.hex(0x84DCFF)
            case (.cyan, false):   return Self.hex(0x006D78)
            case (.cyan, true):    return Self.hex(0x68F1EC)
            case (.green, false):  return Self.hex(0x076B56)
            case (.green, true):   return Self.hex(0x70E9C8)
            case (.indigo, false): return Self.hex(0x384EAF)
            case (.indigo, true):  return Self.hex(0xA4ADFF)
            case (.violet, false): return Self.hex(0x6743B6)
            case (.violet, true):  return Self.hex(0xC6ADFF)
            case (.pink, false):   return Self.hex(0xA32678)
            case (.pink, true):    return Self.hex(0xFFB5E5)
            case (.ice, false):    return Self.hex(0x355E90)
            case (.ice, true):     return Self.hex(0xCBDDFF)
            case (.amber, false):  return Self.hex(0x984A00)
            case (.amber, true):   return Self.hex(0xFFBE73)
            case (.red, false):    return Self.hex(0xB73318)
            case (.red, true):     return Self.hex(0xFF957E)
            case (.off, false):    return Self.hex(0x465972)
            case (.off, true):     return Self.hex(0xB4C1D5)
            }
        }

        /// 光路射线 RGB（用于快捷面板导引光与高亮键发光）
        var rayColor: NSColor {
            switch self {
            case .blue:   return NSColor(srgbRed: 44 / 255, green: 174 / 255, blue: 255 / 255, alpha: 1)
            case .cyan:   return NSColor(srgbRed: 44 / 255, green: 219 / 255, blue: 235 / 255, alpha: 1)
            case .green:  return NSColor(srgbRed: 53 / 255, green: 206 / 255, blue: 168 / 255, alpha: 1)
            case .violet: return NSColor(srgbRed: 154 / 255, green: 101 / 255, blue: 255 / 255, alpha: 1)
            case .pink:   return NSColor(srgbRed: 241 / 255, green: 104 / 255, blue: 183 / 255, alpha: 1)
            case .indigo: return NSColor(srgbRed: 104 / 255, green: 124 / 255, blue: 255 / 255, alpha: 1)
            case .amber:  return NSColor(srgbRed: 244 / 255, green: 153 / 255, blue: 64 / 255, alpha: 1)
            case .red:    return NSColor(srgbRed: 255 / 255, green: 120 / 255, blue: 100 / 255, alpha: 1)
            case .ice:    return NSColor(srgbRed: 124 / 255, green: 166 / 255, blue: 244 / 255, alpha: 1)
            case .off:    return NSColor(srgbRed: 124 / 255, green: 146 / 255, blue: 180 / 255, alpha: 1)
            }
        }

        private static func hex(_ value: UInt32) -> NSColor {
            NSColor(
                srgbRed: CGFloat((value >> 16) & 0xFF) / 255.0,
                green: CGFloat((value >> 8) & 0xFF) / 255.0,
                blue: CGFloat(value & 0xFF) / 255.0,
                alpha: 1
            )
        }
    }

    struct GlyphSpec {
        let id: String
        let title: String
        let primary: Tone
        let accent: Tone
        let outlinePath: String
        let detailPath: String
        let filled: Bool
    }

    // MARK: - 42 枚棱光矢量源（38 枚菜单/子菜单 + 4 枚设置与权限）

    private static let folderPath = "M1.5 4.5q0-1.8 1.8-1.8h3L8 4.5h4.7q1.8 0 1.8 1.8v5.2q0 1.8-1.8 1.8H3.3q-1.8 0-1.8-1.8Z"
    private static let pagePath = "M9.5 1.5H4q-1.5 0-1.5 1.6v9.8q0 1.6 1.6 1.6H12q1.5 0 1.5-1.6V5.5Z"
    private static let binPath = "M1.7 4h12.6M6 3.5V2q0-.5.5-.5h3q.5 0 .5.5v1.5M3.2 4.5l.7 8.5q.1 1.5 1.5 1.5h5.2q1.4 0 1.5-1.5l.7-8.5"
    private static let docCopyPath = "M5.5 6q0-1.5 1.5-1.5h5.8q1.7 0 1.7 1.5v7q0 1.5-1.5 1.5H7q-1.5 0-1.5-1.5Z"
    private static let circlePath = "M14.5 8a6.5 6.5 0 1 1-13 0 6.5 6.5 0 1 1 13 0Z"

    static let allGlyphs: [GlyphSpec] = [
        // 24 枚主菜单
        GlyphSpec(id: "new", title: L10n.text("新建文件"), primary: .cyan, accent: .blue,
                  outlinePath: "M13.5 7V5.5l-4-4H4A1.5 1.5 0 0 0 2.5 3v10q0 1.5 1.5 1.5h4M9 1.5v4h4",
                  detailPath: "M12 9v6M9 12h6", filled: true),
        GlyphSpec(id: "move", title: L10n.text("移动到"), primary: .blue, accent: .cyan,
                  outlinePath: "M6 13H5a3.5 3.5 0 0 1 0-7h8.5",
                  detailPath: "M10.5 2.5 14 6l-3.5 3.5", filled: false),
        GlyphSpec(id: "copyto", title: L10n.text("复制到"), primary: .blue, accent: .cyan,
                  outlinePath: "M6 10H3q-1.5 0-1.5-1.5v-6q0-1 1.5-1h6q1.5 0 1.5 1.5v2M6 6h8.5v8.5H6Z",
                  detailPath: "M8.5 10h3.7m-1.7-1.7 1.7 1.7-1.7 1.7", filled: true),
        GlyphSpec(id: "cursor", title: L10n.text("用 Cursor 打开"), primary: .ice, accent: .indigo,
                  outlinePath: "M8 1 14.2 4.5v7L8 15l-6.2-3.5v-7Z",
                  detailPath: "M2 4.5h12L8 15V8Z", filled: true),
        GlyphSpec(id: "term", title: L10n.text("用终端打开"), primary: .green, accent: .cyan,
                  outlinePath: "M1.5 4q0-2 2-2h9q2 0 2 2v8q0 2-2 2h-9q-2 0-2-2Z",
                  detailPath: "M4 5.5 6.5 8 4 10.5M8.5 10.5h3", filled: true),
        GlyphSpec(id: "rename", title: L10n.text("批量改名"), primary: .indigo, accent: .pink,
                  outlinePath: "M2 12 5.4 3h.9l3.4 9M3.4 9h5",
                  detailPath: "M11 2h3m-1.5 0v12M11 14h3", filled: false),
        GlyphSpec(id: "zip", title: L10n.text("压缩为 ZIP"), primary: .amber, accent: .amber,
                  outlinePath: pagePath,
                  detailPath: "M9.5 1.5v4h4M6 2v1m1 1v1M6 6v1m1 1v1m-2 1h3v2H5Z", filled: true),
        GlyphSpec(id: "unzip", title: L10n.text("解压到文件夹"), primary: .amber, accent: .amber,
                  outlinePath: "M2 7v5q0 2 2 2h8q2 0 2-2V7M1 5h14v2H1Z",
                  detailPath: "M6 10h4M8 1v3M5.8 2.5 8 .7l2.2 1.8", filled: true),
        GlyphSpec(id: "photo", title: L10n.text("图片和 PDF"), primary: .violet, accent: .pink,
                  outlinePath: "M1.5 4.5q0-2 2-2h9q2 0 2 2v7q0 2-2 2h-9q-2 0-2-2Z",
                  detailPath: "M2 11l3.3-3.3 3 3 2-2 3.5 3.5M11.6 5.8a1.1 1.1 0 1 1-2.2 0 1.1 1.1 0 0 1 2.2 0Z", filled: true),
        GlyphSpec(id: "delivery", title: L10n.text("交付清单"), primary: .indigo, accent: .cyan,
                  outlinePath: "M3 1.5h8l2 2v11H3Z",
                  detailPath: "M5 6l1 1 1.7-2M9 6h2M5 10.5l1 1 1.7-2M9 10.5h2", filled: true),
        GlyphSpec(id: "pdf", title: L10n.text("合并为一份 PDF"), primary: .pink, accent: .violet,
                  outlinePath: "M5.5 4.5h6l3 3v7h-9ZM2 11V1.5h8",
                  detailPath: "M10.5 7v5m-2.5-2.5h5", filled: true),
        GlyphSpec(id: "cut", title: L10n.text("剪切"), primary: .cyan, accent: .ice,
                  outlinePath: "M6.3 4.5a2.4 2.4 0 1 1-4.8 0 2.4 2.4 0 0 1 4.8 0ZM6.3 11.5a2.4 2.4 0 1 1-4.8 0 2.4 2.4 0 0 1 4.8 0Z",
                  detailPath: "M6 5.8 14.5 12M6 10.2 14.5 4", filled: false),
        GlyphSpec(id: "paste", title: L10n.text("粘贴到此处"), primary: .green, accent: .cyan,
                  outlinePath: "M5 3H3q-1 0-1 1v9q0 1.5 1.5 1.5h9Q14 14.5 14 13V4q0-1-1-1h-2M5.5 1.5h5V5h-5Z",
                  detailPath: "M8 7v5M5.5 9.5 8 12l2.5-2.5", filled: true),
        GlyphSpec(id: "cancelcut", title: L10n.text("取消剪切"), primary: .ice, accent: .amber,
                  outlinePath: "M1.5 6h8.8a3.9 3.9 0 0 1 0 7.8",
                  detailPath: "M5 2.5 1.5 6 5 9.5", filled: false),
        GlyphSpec(id: "copy", title: L10n.text("复制文件"), primary: .blue, accent: .cyan,
                  outlinePath: docCopyPath,
                  detailPath: "M3 11H2q-.5 0-.5-1V2.5q0-1 1-1H10", filled: true),
        GlyphSpec(id: "path", title: L10n.text("复制路径"), primary: .blue, accent: .cyan,
                  outlinePath: "M6.3 5.2 9 2.5a3.2 3.2 0 1 1 4.5 4.6l-2.7 2.7M5.2 6.3 2.5 9a3.2 3.2 0 1 0 4.6 4.5l2.7-2.7",
                  detailPath: "M5.5 10.5l5-5", filled: false),
        GlyphSpec(id: "name", title: L10n.text("复制文件名"), primary: .ice, accent: .indigo,
                  outlinePath: "M1.5 12 5 3l3.5 9M3 9.2H7",
                  detailPath: "M10 7.5q4-2.5 4 1v4m0-3.5q-4-.8-4 1.8c0 2 3 2 4 .4", filled: false),
        GlyphSpec(id: "eye", title: L10n.text("显示隐藏文件"), primary: .indigo, accent: .cyan,
                  outlinePath: "M1 8Q8-2 15 8 8 18 1 8Z",
                  detailPath: "M10.3 8a2.3 2.3 0 1 1-4.6 0 2.3 2.3 0 1 1 4.6 0Z", filled: true),
        GlyphSpec(id: "info", title: L10n.text("选中项信息"), primary: .blue, accent: .blue,
                  outlinePath: circlePath,
                  detailPath: "M8 7.3V12M8 4.3v.1", filled: true),
        GlyphSpec(id: "hide", title: L10n.text("隐藏选中项"), primary: .ice, accent: .indigo,
                  outlinePath: "M1 8Q8-2 15 8 8 18 1 8Z",
                  detailPath: "M2 2l12 12", filled: true),
        GlyphSpec(id: "dirs", title: L10n.text("常用目录"), primary: .blue, accent: .cyan,
                  outlinePath: folderPath,
                  detailPath: "M2 6.5h12M8 8v3m-1.5-1.5h3", filled: true),
        GlyphSpec(id: "tools", title: L10n.text("小工具"), primary: .ice, accent: .blue,
                  outlinePath: "M2 2l3 .5 8.5 9-2 2-9-8.5Z",
                  detailPath: "M2 13.5 5 10M10 5l3.5-3.5M11.5 2l2.5 2.5", filled: false),
        GlyphSpec(id: "undo", title: L10n.text("撤销上一步"), primary: .green, accent: .cyan,
                  outlinePath: "M1.5 6h7.7a4.1 4.1 0 0 1 0 8.2H6",
                  detailPath: "M5.5 2 1.5 6l4 4", filled: false),
        GlyphSpec(id: "trash", title: L10n.text("移到废纸篓"), primary: .amber, accent: .red,
                  outlinePath: binPath,
                  detailPath: "M6.5 7l.2 4.5M9.5 7l-.2 4.5", filled: true),
        GlyphSpec(id: "erase", title: L10n.text("彻底删除…"), primary: .red, accent: .red,
                  outlinePath: binPath,
                  detailPath: "M1 1l14 14", filled: true),

        // 14 枚子菜单
        GlyphSpec(id: "markdown", title: "Markdown", primary: .blue, accent: .indigo,
                  outlinePath: pagePath,
                  detailPath: "M9.5 1.5v4h4M5 11V7l3 2.5L11 7v4", filled: true),
        GlyphSpec(id: "text", title: L10n.text("纯文本"), primary: .ice, accent: .ice,
                  outlinePath: pagePath,
                  detailPath: "M9.5 1.5v4h4M5 7h6M5 9.5h6M5 12h4", filled: true),
        GlyphSpec(id: "sheet", title: "Excel", primary: .green, accent: .green,
                  outlinePath: pagePath,
                  detailPath: "M9.5 1.5v4h4M5 7h6v5H5ZM5 9.5h6M8 7v5", filled: true),
        GlyphSpec(id: "code", title: "Python", primary: .blue, accent: .amber,
                  outlinePath: pagePath,
                  detailPath: "M9.5 1.5v4h4M6.5 7 4.5 9.5 6.5 12M9.5 7l2 2.5L9.5 12", filled: true),
        GlyphSpec(id: "rich", title: "RTF", primary: .violet, accent: .violet,
                  outlinePath: pagePath,
                  detailPath: "M9.5 1.5v4h4M5 7h6M8 7v5M6.5 12h3", filled: true),
        GlyphSpec(id: "word", title: "Word", primary: .blue, accent: .blue,
                  outlinePath: pagePath,
                  detailPath: "M9.5 1.5v4h4M4.5 7l1.8 5L8 9l1.7 3 1.8-5", filled: true),
        GlyphSpec(id: "slides", title: "PowerPoint", primary: .amber, accent: .red,
                  outlinePath: "M1.5 2h13v9h-13ZM8 11v3m-3 0h6",
                  detailPath: "M6.5 4.5 10 6.5l-3.5 2Z", filled: true),
        GlyphSpec(id: "shell", title: L10n.text("终端路径"), primary: .green, accent: .cyan,
                  outlinePath: "M2 3l5 5-5 5M8 13h6",
                  detailPath: "M12.5 2l-2 7", filled: true),
        GlyphSpec(id: "tilde", title: L10n.text("用 ~ 简写"), primary: .blue, accent: .cyan,
                  outlinePath: folderPath,
                  detailPath: "M4 9q1.5-2 4 0t4 0", filled: true),
        GlyphSpec(id: "mdlink", title: L10n.text("Markdown 链接"), primary: .violet, accent: .blue,
                  outlinePath: "M5.5 3H2v10h3.5m5-10H14v10h-3.5",
                  detailPath: "M5 8h6", filled: true),
        GlyphSpec(id: "absolute", title: L10n.text("完整路径"), primary: .blue, accent: .cyan,
                  outlinePath: "M1 4h4l3 4h7M8 8l-3 4H1",
                  detailPath: "M11 5l3.5 3-3.5 3", filled: true),
        GlyphSpec(id: "imageOut", title: L10n.text("转换图片"), primary: .violet, accent: .pink,
                  outlinePath: "M8.5 13.5H3q-1.5 0-1.5-1.5V4q0-1.5 1.5-1.5h9q1.5 0 1.5 1.5v3M2 11l4-4 2 2",
                  detailPath: "M10 12h5l-2.5-2.5M15 12l-2.5 2.5", filled: true),
        GlyphSpec(id: "shrink", title: L10n.text("压缩图片"), primary: .pink, accent: .violet,
                  outlinePath: "M1.5 6V1.5H6m4 13h4.5V10M1.5 10v4.5H6m4-13h4.5V6",
                  detailPath: "M2 2l4.5 4.5H4m2.5 0V4M14 14l-4.5-4.5H12m-2.5 0V12", filled: true),
        GlyphSpec(id: "folder", title: L10n.text("目录"), primary: .blue, accent: .cyan,
                  outlinePath: folderPath,
                  detailPath: "M2 6h12", filled: true),

        // 4 枚设置页与权限提示
        GlyphSpec(id: "settings", title: L10n.text("通用"), primary: .ice, accent: .blue,
                  outlinePath: circlePath,
                  detailPath: "M10.5 8a2.5 2.5 0 1 1-5 0 2.5 2.5 0 0 1 5 0ZM8 1.5v2M8 12.5v2M1.5 8h2M12.5 8h2", filled: true),
        GlyphSpec(id: "menu", title: L10n.text("菜单项"), primary: .violet, accent: .pink,
                  outlinePath: "M1.5 2.5h13v11h-13Z",
                  detailPath: "M4 5.5h8M4 8h8M4 10.5h4", filled: true),
        GlyphSpec(id: "open", title: L10n.text("打开方式"), primary: .green, accent: .cyan,
                  outlinePath: "M13.5 9v4q0 1-1 1H3q-1 0-1-1V4q0-1 1-1h4",
                  detailPath: "M7 9l7-7m-5 0h5v5", filled: true),
        GlyphSpec(id: "lock", title: L10n.text("完整磁盘访问"), primary: .amber, accent: .amber,
                  outlinePath: "M2.5 7h11v7h-11ZM5 7V5a3 3 0 0 1 6 0v2",
                  detailPath: "M8 10v1.5", filled: true),
    ]

    static let glyphMap: [String: GlyphSpec] = Dictionary(uniqueKeysWithValues: allGlyphs.map { ($0.id, $0) })
    static var allPrismIconNames: [String] { allGlyphs.map(\.id) }

    // MARK: - 缓存（线程安全，按外观 + 尺寸 + 状态隔离）

    private static let lock = NSLock()
    private static var cache: [String: NSImage] = [:]
    private static var parsedPaths: [String: CGPath] = [:]

    // MARK: - 棱光图标公开 API

    /// 按棱光矢量 ID 取图标（自动跟随当前深浅外观，或指定 isDark / dimmed / whiteOnDark）
    static func prismIcon(_ id: String,
                          size: CGFloat = 16,
                          dimmed: Bool = false,
                          whiteOverride: Bool = false,
                          isDark: Bool? = nil) -> NSImage {
        let dark = isDark ?? currentAppearanceIsDark()
        guard let spec = glyphMap[id] else {
            return symbol("square.dashed", gray, size: size)
        }
        let key = "p|\(id)|\(Int(round(size * 10)))|\(dark ? "d" : "l")|\(dimmed ? "o" : "a")|\(whiteOverride ? "w" : "c")"
        return cached(key, size: size) { ctx, rect in
            drawGlyph(spec, in: ctx, rect: rect, dark: dark, dimmed: dimmed, whiteOverride: whiteOverride)
        }
    }

    static func primaryTone(for id: String) -> Tone {
        glyphMap[id]?.primary ?? .blue
    }

    // MARK: - 兼容旧版公开 API（MenuCatalog / SettingsUI 调用）

    static func functionIcon(_ module: String, size: CGFloat = 16) -> NSImage {
        let id: String = switch module {
        case "newFile": "new"
        case "openTerminal": "term"
        case "openEditor": "cursor"
        case "batchRename": "rename"
        case "media": "photo"
        case "delivery": "delivery"
        case "compress": "zip"
        case "copyFile": "copy"
        case "moveTo": "move"
        case "copyTo": "copyto"
        case "cutPaste": "cut"
        case "undo": "undo"
        case "delete": "trash"
        case "quickFolders": "dirs"
        case "tools": "tools"
        default: "tools"
        }
        return prismIcon(id, size: size)
    }

    static func templateIcon(ext: String, size: CGFloat = 16) -> NSImage {
        let id: String = switch ext.lowercased() {
        case "md", "markdown": "markdown"
        case "txt", "log", "csv": "text"
        case "xlsx", "xls", "numbers": "sheet"
        case "py", "swift", "js", "ts", "sh", "zsh", "json", "html", "css": "code"
        case "rtf": "rich"
        case "docx", "doc", "pages": "word"
        case "pptx", "ppt", "key": "slides"
        default: "new"
        }
        return prismIcon(id, size: size)
    }

    /// 系统符号调用：已知对应棱光图标的直接走棱光双色矢量，确保右键菜单与面板风格完全统一
    static func symbol(_ name: String, _ colors: NSColor..., size: CGFloat = 16) -> NSImage {
        if let mapped = symbolToPrismID(name) {
            return prismIcon(mapped, size: size)
        }
        let colorKey = colors.map(\.description).joined(separator: ",")
        let dark = currentAppearanceIsDark()
        return cached("s|\(name)|\(colorKey)|\(Int(round(size * 10)))|\(dark ? "d" : "l")", size: size) { _, rect in
            drawSystemSymbol(name, colors, in: rect)
        }
    }

    /// 真实 App 图标；没有安装则为 nil
    static func appIcon(bundleID: String, size: CGFloat = 16) -> NSImage? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        return cached("a|\(url.path)|\(Int(round(size * 10)))", size: size) { _, rect in
            NSWorkspace.shared.icon(forFile: url.path)
                .draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
        }
    }

    static func currentAppearanceIsDark() -> Bool {
        let current = NSAppearance.currentDrawing()
        if let match = current.bestMatch(from: [.darkAqua, .aqua]) {
            return match == .darkAqua
        }
        if let appAppearance = NSApp?.effectiveAppearance,
           let match = appAppearance.bestMatch(from: [.darkAqua, .aqua]) {
            return match == .darkAqua
        }
        return UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
    }

    private static func symbolToPrismID(_ name: String) -> String? {
        switch name {
        case "archivebox": return "unzip"
        case "arrow.down.doc": return "paste"
        case "arrow.uturn.backward": return "cancelcut"
        case "trash.slash": return "erase"
        case "eye": return "eye"
        case "link": return "path"
        case "info.circle": return "info"
        case "textformat": return "name"
        case "eye.slash": return "hide"
        case "folder.fill": return "folder"
        case "arrow.down.right.and.arrow.up.left": return "shrink"
        case "photo": return "imageOut"
        case "doc.on.doc": return "pdf"
        default: return nil
        }
    }

    // MARK: - 离屏位图渲染（固定 2x，无二次缩放、无坐标误翻转）

    private static func cached(_ key: String, size: CGFloat, draw: (CGContext, NSRect) -> Void) -> NSImage {
        lock.lock()
        if let hit = cache[key] {
            lock.unlock()
            return hit
        }
        lock.unlock()

        let image = render(size: size, draw: draw)

        lock.lock()
        if cache.count > 512 { cache.removeAll(keepingCapacity: true) }
        cache[key] = image
        lock.unlock()
        return image
    }

    private static func render(size: CGFloat, draw: (CGContext, NSRect) -> Void) -> NSImage {
        let scale: CGFloat = 2
        let pixels = max(2, Int((size * scale).rounded()))
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixels,
            pixelsHigh: pixels,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .calibratedRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return NSImage(size: NSSize(width: size, height: size))
        }
        rep.size = NSSize(width: size, height: size)
        NSGraphicsContext.saveGraphicsState()
        if let gc = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = gc
            gc.shouldAntialias = true
            gc.imageInterpolation = .high
            draw(gc.cgContext, NSRect(x: 0, y: 0, width: size, height: size))
        }
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: NSSize(width: size, height: size))
        image.addRepresentation(rep)
        return image
    }

    private static func drawGlyph(_ spec: GlyphSpec,
                                  in ctx: CGContext,
                                  rect: NSRect,
                                  dark: Bool,
                                  dimmed: Bool,
                                  whiteOverride: Bool) {
        let unitScale = rect.width / 16.0
        let baseStroke: CGFloat = rect.width <= 16.5 ? 1.5 : 1.35
        let detailStroke: CGFloat = baseStroke + 0.08

        let primaryColor: NSColor
        let accentColor: NSColor
        if whiteOverride {
            primaryColor = .white
            accentColor = .white
        } else if dimmed {
            let off = Tone.off.color(dark: dark).withAlphaComponent(0.62)
            primaryColor = off
            accentColor = off
        } else {
            primaryColor = spec.primary.color(dark: dark)
            accentColor = spec.accent.color(dark: dark)
        }

        ctx.saveGState()
        // 将 SVG 的左上原点 (0...16, 向下为正) 转换到 AppKit 的左下原点 (0...size, 向上为正)
        ctx.translateBy(x: rect.minX, y: rect.maxY)
        ctx.scaleBy(x: unitScale, y: -unitScale)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        let outline = alignedPath(svg: spec.outlinePath, strokeWidth: baseStroke, unitScale: unitScale)
        if spec.filled {
            ctx.addPath(outline)
            ctx.setFillColor(primaryColor.withAlphaComponent(dimmed ? 0.06 : 0.10).cgColor)
            ctx.fillPath()
        }
        ctx.addPath(outline)
        ctx.setStrokeColor(primaryColor.cgColor)
        ctx.setLineWidth(baseStroke)
        ctx.strokePath()

        let detail = alignedPath(svg: spec.detailPath, strokeWidth: detailStroke, unitScale: unitScale)
        ctx.addPath(detail)
        ctx.setStrokeColor(accentColor.cgColor)
        ctx.setLineWidth(detailStroke)
        ctx.strokePath()

        ctx.restoreGState()
    }

    private static func alignedPath(svg: String, strokeWidth: CGFloat, unitScale: CGFloat) -> CGPath {
        let backingScale: CGFloat = 2.0
        let pixelStroke = Int((strokeWidth * unitScale * backingScale).rounded())
        let halfPixelAlign = (pixelStroke % 2) == 1
        let key = "\(svg)|\(Int((unitScale * 100).rounded()))|\(halfPixelAlign ? 1 : 0)"

        lock.lock()
        if let hit = parsedPaths[key] {
            lock.unlock()
            return hit
        }
        lock.unlock()

        let path = SVGPathParser.parse(svg, unitScale: unitScale, backingScale: backingScale, halfPixelAlign: halfPixelAlign)

        lock.lock()
        parsedPaths[key] = path
        lock.unlock()
        return path
    }

    private static func drawSystemSymbol(_ name: String, _ colors: [NSColor], in rect: NSRect) {
        let configuration = NSImage.SymbolConfiguration(pointSize: rect.height, weight: .medium)
            .applying(.init(paletteColors: colors.isEmpty ? [gray] : colors))
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration)?.withLocale(Locale(identifier: "en")) else {
            return
        }
        let box = rect.insetBy(dx: rect.width * 0.04, dy: rect.height * 0.04)
        let scale = min(box.width / max(symbol.size.width, 1), box.height / max(symbol.size.height, 1))
        let sz = NSSize(width: symbol.size.width * scale, height: symbol.size.height * scale)
        symbol.draw(in: NSRect(x: box.midX - sz.width / 2, y: box.midY - sz.height / 2,
                               width: sz.width, height: sz.height),
                    from: .zero, operation: .sourceOver, fraction: 1)
    }
}

// MARK: - SVG 路径解析器（支持 M/L/H/V/C/Q/T/A/Z 及水平/垂直细线像素对齐）

enum SVGPathParser {
    static func parse(_ d: String,
                      unitScale: CGFloat = 1,
                      backingScale: CGFloat = 2,
                      halfPixelAlign: Bool = false) -> CGPath {
        let path = CGMutablePath()
        var scanner = Scanner(d)

        var current = CGPoint.zero
        var subpathStart = CGPoint.zero
        var lastControl = CGPoint.zero
        var lastCommand: Character = "\0"

        func snap(_ v: CGFloat) -> CGFloat {
            let pxPerUnit = unitScale * backingScale
            guard pxPerUnit > 0 else { return v }
            let px = v * pxPerUnit
            let snappedPx = halfPixelAlign ? (floor(px) + 0.5) : px.rounded()
            return snappedPx / pxPerUnit
        }

        func alignedMove(to p: CGPoint) {
            current = p
            subpathStart = p
            path.move(to: p)
        }

        func alignedLine(to next: CGPoint, isClosedOrCurved: Bool) {
            var dst = next
            // 仅对独立水平/垂直直线（紧跟 M 之后）微调到 @2x 像素中心，绝不打断闭合路径或曲线连接
            if !isClosedOrCurved {
                if abs(dst.y - current.y) < 0.001, abs(dst.x - current.x) > 0.001 {
                    let y = snap(dst.y)
                    dst.y = y
                } else if abs(dst.x - current.x) < 0.001, abs(dst.y - current.y) > 0.001 {
                    let x = snap(dst.x)
                    dst.x = x
                }
            }
            path.addLine(to: dst)
            current = dst
        }

        let hasCurvesOrClose = d.contains("q") || d.contains("Q") || d.contains("c") || d.contains("C")
            || d.contains("a") || d.contains("A") || d.contains("z") || d.contains("Z")

        while let cmd = scanner.nextCommand(defaultingTo: lastCommand) {
            let isRelative = cmd.isLowercase
            let upper = Character(cmd.uppercased())
            switch upper {
            case "M":
                guard let x = scanner.nextNumber(), let y = scanner.nextNumber() else { break }
                var target = isRelative ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                if !hasCurvesOrClose {
                    target = CGPoint(x: snap(target.x), y: snap(target.y))
                }
                alignedMove(to: target)
                lastControl = target
                // M 后面紧跟的坐标对按 L/l 处理
                lastCommand = isRelative ? "l" : "L"

            case "L":
                guard let x = scanner.nextNumber(), let y = scanner.nextNumber() else { break }
                let target = isRelative ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                alignedLine(to: target, isClosedOrCurved: hasCurvesOrClose)
                lastControl = target
                lastCommand = cmd

            case "H":
                guard let x = scanner.nextNumber() else { break }
                let target = CGPoint(x: isRelative ? current.x + x : x, y: current.y)
                alignedLine(to: target, isClosedOrCurved: hasCurvesOrClose)
                lastControl = target
                lastCommand = cmd

            case "V":
                guard let y = scanner.nextNumber() else { break }
                let target = CGPoint(x: current.x, y: isRelative ? current.y + y : y)
                alignedLine(to: target, isClosedOrCurved: hasCurvesOrClose)
                lastControl = target
                lastCommand = cmd

            case "C":
                guard let x1 = scanner.nextNumber(), let y1 = scanner.nextNumber(),
                      let x2 = scanner.nextNumber(), let y2 = scanner.nextNumber(),
                      let x = scanner.nextNumber(), let y = scanner.nextNumber() else { break }
                let c1 = isRelative ? CGPoint(x: current.x + x1, y: current.y + y1) : CGPoint(x: x1, y: y1)
                let c2 = isRelative ? CGPoint(x: current.x + x2, y: current.y + y2) : CGPoint(x: x2, y: y2)
                let dst = isRelative ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                path.addCurve(to: dst, control1: c1, control2: c2)
                current = dst
                lastControl = c2
                lastCommand = cmd

            case "Q":
                guard let x1 = scanner.nextNumber(), let y1 = scanner.nextNumber(),
                      let x = scanner.nextNumber(), let y = scanner.nextNumber() else { break }
                let c = isRelative ? CGPoint(x: current.x + x1, y: current.y + y1) : CGPoint(x: x1, y: y1)
                let dst = isRelative ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                path.addQuadCurve(to: dst, control: c)
                current = dst
                lastControl = c
                lastCommand = cmd

            case "T":
                guard let x = scanner.nextNumber(), let y = scanner.nextNumber() else { break }
                let c: CGPoint
                if lastCommand == "Q" || lastCommand == "q" || lastCommand == "T" || lastCommand == "t" {
                    c = CGPoint(x: 2 * current.x - lastControl.x, y: 2 * current.y - lastControl.y)
                } else {
                    c = current
                }
                let dst = isRelative ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                path.addQuadCurve(to: dst, control: c)
                current = dst
                lastControl = c
                lastCommand = cmd

            case "A":
                guard let rx = scanner.nextNumber(), let ry = scanner.nextNumber(),
                      let rot = scanner.nextNumber(),
                      let largeArc = scanner.nextFlag(), let sweep = scanner.nextFlag(),
                      let x = scanner.nextNumber(), let y = scanner.nextNumber() else { break }
                let dst = isRelative ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                addSVGArc(to: path, from: current, to: dst, rx: rx, ry: ry,
                          xAxisRotationDeg: rot, largeArc: largeArc, sweep: sweep)
                current = dst
                lastControl = dst
                lastCommand = cmd

            case "Z":
                path.closeSubpath()
                current = subpathStart
                lastControl = current
                lastCommand = cmd

            default:
                break
            }
        }
        return path
    }

    private static func addSVGArc(to path: CGMutablePath,
                                  from p1: CGPoint,
                                  to p2: CGPoint,
                                  rx rxIn: CGFloat,
                                  ry ryIn: CGFloat,
                                  xAxisRotationDeg: CGFloat,
                                  largeArc: Bool,
                                  sweep: Bool) {
        if abs(p1.x - p2.x) < 1e-6 && abs(p1.y - p2.y) < 1e-6 { return }
        var rx = abs(rxIn)
        var ry = abs(ryIn)
        if rx < 1e-6 || ry < 1e-6 {
            path.addLine(to: p2)
            return
        }

        let phi = Double(xAxisRotationDeg) * .pi / 180.0
        let cosPhi = cos(phi)
        let sinPhi = sin(phi)

        let dx2 = Double(p1.x - p2.x) / 2.0
        let dy2 = Double(p1.y - p2.y) / 2.0
        let x1p = cosPhi * dx2 + sinPhi * dy2
        let y1p = -sinPhi * dx2 + cosPhi * dy2

        var rxd = Double(rx)
        var ryd = Double(ry)
        let lambda = (x1p * x1p) / (rxd * rxd) + (y1p * y1p) / (ryd * ryd)
        if lambda > 1.0 {
            let root = sqrt(lambda)
            rxd *= root
            ryd *= root
            rx = CGFloat(rxd)
            ry = CGFloat(ryd)
        }

        let rx2 = rxd * rxd
        let ry2 = ryd * ryd
        let x1p2 = x1p * x1p
        let y1p2 = y1p * y1p

        let num = max(0.0, rx2 * ry2 - rx2 * y1p2 - ry2 * x1p2)
        let den = rx2 * y1p2 + ry2 * x1p2
        let coef = (largeArc == sweep ? -1.0 : 1.0) * (den > 1e-12 ? sqrt(num / den) : 0.0)
        let cxp = coef * (rxd * y1p / ryd)
        let cyp = coef * (-ryd * x1p / rxd)

        let cx = cosPhi * cxp - sinPhi * cyp + Double(p1.x + p2.x) / 2.0
        let cy = sinPhi * cxp + cosPhi * cyp + Double(p1.y + p2.y) / 2.0

        func vecAngle(_ ux: Double, _ uy: Double, _ vx: Double, _ vy: Double) -> Double {
            let sign = (ux * vy - uy * vx) < 0 ? -1.0 : 1.0
            let dot = ux * vx + uy * vy
            let mag = hypot(ux, uy) * hypot(vx, vy)
            guard mag > 1e-12 else { return 0 }
            return sign * acos(max(-1.0, min(1.0, dot / mag)))
        }

        let ux = (x1p - cxp) / rxd
        let uy = (y1p - cyp) / ryd
        let vx = (-x1p - cxp) / rxd
        let vy = (-y1p - cyp) / ryd

        let theta1 = vecAngle(1, 0, ux, uy)
        var dtheta = vecAngle(ux, uy, vx, vy)
        if !sweep && dtheta > 0 { dtheta -= 2.0 * .pi }
        if sweep && dtheta < 0 { dtheta += 2.0 * .pi }

        let segments = max(1, Int(ceil(abs(dtheta) / (.pi / 2.0))))
        let delta = dtheta / Double(segments)
        let alpha = (4.0 / 3.0) * tan(delta / 4.0)

        func mapPoint(_ x: Double, _ y: Double) -> CGPoint {
            let sx = x * rxd
            let sy = y * ryd
            return CGPoint(
                x: CGFloat(cosPhi * sx - sinPhi * sy + cx),
                y: CGFloat(sinPhi * sx + cosPhi * sy + cy)
            )
        }

        var t = theta1
        for _ in 0..<segments {
            let t2 = t + delta
            let cos1 = cos(t), sin1 = sin(t)
            let cos2 = cos(t2), sin2 = sin(t2)
            let c1 = mapPoint(cos1 - alpha * sin1, sin1 + alpha * cos1)
            let c2 = mapPoint(cos2 + alpha * sin2, sin2 - alpha * cos2)
            let end = mapPoint(cos2, sin2)
            path.addCurve(to: end, control1: c1, control2: c2)
            t = t2
        }
    }

    private struct Scanner {
        let chars: [Character]
        var index: Int = 0

        init(_ string: String) {
            self.chars = Array(string)
        }

        mutating func skipSeparators() {
            while index < chars.count {
                let c = chars[index]
                if c == " " || c == "," || c == "\n" || c == "\t" || c == "\r" {
                    index += 1
                } else {
                    break
                }
            }
        }

        mutating func nextCommand(defaultingTo last: Character) -> Character? {
            skipSeparators()
            guard index < chars.count else { return nil }
            let c = chars[index]
            if c.isLetter {
                index += 1
                return c
            }
            guard last != "\0" && last != "Z" && last != "z" else { return nil }
            return last
        }

        mutating func nextFlag() -> Bool? {
            skipSeparators()
            guard index < chars.count else { return nil }
            let c = chars[index]
            if c == "0" { index += 1; return false }
            if c == "1" { index += 1; return true }
            return nil
        }

        mutating func nextNumber() -> CGFloat? {
            skipSeparators()
            guard index < chars.count else { return nil }
            let start = index
            if chars[index] == "+" || chars[index] == "-" {
                index += 1
            }
            var hasDot = false
            var hasDigit = false
            while index < chars.count {
                let c = chars[index]
                if c.isNumber {
                    hasDigit = true
                    index += 1
                } else if c == "." && !hasDot {
                    hasDot = true
                    index += 1
                } else {
                    break
                }
            }
            guard hasDigit else {
                index = start
                return nil
            }
            if index < chars.count && (chars[index] == "e" || chars[index] == "E") {
                let expStart = index
                index += 1
                if index < chars.count && (chars[index] == "+" || chars[index] == "-") {
                    index += 1
                }
                var expDigits = false
                while index < chars.count && chars[index].isNumber {
                    expDigits = true
                    index += 1
                }
                if !expDigits { index = expStart }
            }
            let str = String(chars[start..<index])
            return Double(str).map { CGFloat($0) }
        }
    }
}
