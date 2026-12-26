// 生成 DMG 安装背景图：运行 `swift scripts/make_dmg_bg.swift <版本号>`（输出 build/dmg/bg.png）
// 布局约定：内容区 660x400，图标中心 App (160,230)、Applications (500,230)，从左上角算（release.sh 设置）
import AppKit

guard let version = CommandLine.arguments.dropFirst().first else {
    fatalError("用法: swift scripts/make_dmg_bg.swift <版本号>")
}

let W: CGFloat = 660, H: CGFloat = 400
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(W * 2), pixelsHigh: Int(H * 2),
                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0)!
rep.size = NSSize(width: W, height: H)
NSGraphicsContext.saveGraphicsState()
let ctx = NSGraphicsContext(bitmapImageRep: rep)!
NSGraphicsContext.current = ctx
// 注意：bitmapImageRep 上下文已含 points→pixels 缩放，直接用点坐标绘制

// 浅色渐变背景
NSGradient(colors: [
    NSColor(srgbRed: 0.93, green: 0.95, blue: 0.99, alpha: 1),
    NSColor(srgbRed: 0.86, green: 0.90, blue: 0.96, alpha: 1),
])?.draw(in: NSRect(x: 0, y: 0, width: W, height: H), angle: -90)

func centered(_ text: String, y: CGFloat, size: CGFloat, weight: NSFont.Weight, color: NSColor) {
    let attrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color,
    ]
    let str = NSAttributedString(string: text, attributes: attrs)
    let size2 = str.size()
    str.draw(at: NSPoint(x: (W - size2.width) / 2, y: y))
}

centered("超右 SuperRightClick", y: H - 78, size: 24, weight: .bold,
         color: NSColor(srgbRed: 0.12, green: 0.22, blue: 0.45, alpha: 1))
centered("将左侧图标拖到右侧 Applications 文件夹完成安装", y: H - 104, size: 13, weight: .regular,
         color: NSColor(srgbRed: 0.35, green: 0.42, blue: 0.55, alpha: 1))

centered("Drag SuperRightClick to Applications to install.", y: H - 124, size: 13, weight: .regular,
         color: NSColor(srgbRed: 0.35, green: 0.42, blue: 0.55, alpha: 1))

// 中间箭头，和两个图标的中心对齐（这里从左下角算，400 - 230 = 170）
let arrow = NSBezierPath()
arrow.lineWidth = 7
arrow.lineCapStyle = .round
arrow.move(to: NSPoint(x: 252, y: 170))
arrow.line(to: NSPoint(x: 388, y: 170))
NSColor(srgbRed: 0.55, green: 0.65, blue: 0.80, alpha: 1).setStroke()
arrow.stroke()
let head = NSBezierPath()
head.move(to: NSPoint(x: 372, y: 194))
head.line(to: NSPoint(x: 412, y: 170))
head.line(to: NSPoint(x: 372, y: 146))
head.close()
NSColor(srgbRed: 0.55, green: 0.65, blue: 0.80, alpha: 1).setFill()
head.fill()

centered("v\(version) · macOS 14+",
         y: 34, size: 11, weight: .regular,
         color: NSColor(srgbRed: 0.50, green: 0.55, blue: 0.62, alpha: 1))

NSGraphicsContext.restoreGraphicsState()
let url = URL(fileURLWithPath: "build/dmg/bg.png")
try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
try! rep.representation(using: .png, properties: [:])!.write(to: url)
print("wrote build/dmg/bg.png")
