// 生成「超右 3.0 · 棱光」App 图标（256 单位矢量母版，AppKit + CoreGraphics 离屏绘制）：
//   swift scripts/make_appicon.swift && iconutil -c icns build/appicon/AppIcon.iconset -o Resources/AppIcon.icns
// 仓库图标的 PNG 数据经过无损重压缩。iconutil 重新生成时会恢复默认压缩率。
import AppKit

let masterSize: CGFloat = 256

func hex(_ rgba: UInt32, alpha overrideAlpha: CGFloat? = nil) -> NSColor {
    let r = CGFloat((rgba >> 16) & 0xFF) / 255.0
    let g = CGFloat((rgba >> 8) & 0xFF) / 255.0
    let b = CGFloat(rgba & 0xFF) / 255.0
    return NSColor(srgbRed: r, green: g, blue: b, alpha: overrideAlpha ?? 1.0)
}

func makeCGGradient(_ stops: [(CGFloat, NSColor)]) -> CGGradient {
    let colors = stops.map { $0.1.cgColor } as CFArray
    let locations = stops.map { $0.0 }
    return CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: locations)!
}

func drawLinearGradient(in ctx: CGContext, path: CGPath, stops: [(CGFloat, NSColor)], angleDeg: CGFloat) {
    let box = path.boundingBoxOfPath
    guard !box.isEmpty else { return }
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    let rad = angleDeg * .pi / 180.0
    let cx = box.midX, cy = box.midY
    let halfLen = hypot(box.width, box.height) * 0.5
    let dx = cos(rad) * halfLen
    let dy = sin(rad) * halfLen
    let start = CGPoint(x: cx - dx, y: cy - dy)
    let end = CGPoint(x: cx + dx, y: cy + dy)
    ctx.drawLinearGradient(makeCGGradient(stops), start: start, end: end,
                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()
}

func strokeLinearGradient(in ctx: CGContext, path: CGPath, lineWidth: CGFloat,
                          stops: [(CGFloat, NSColor)], angleDeg: CGFloat) {
    let stroked = path.copy(strokingWithWidth: lineWidth, lineCap: .round, lineJoin: .round, miterLimit: 4)
    drawLinearGradient(in: ctx, path: stroked, stops: stops, angleDeg: angleDeg)
}

func squirclePath() -> CGPath {
    // 256 单位母版超椭圆（与 b/design.md / index.html 完全一致）
    let p = CGMutablePath()
    p.move(to: CGPoint(x: 128, y: 4))
    p.addCurve(to: CGPoint(x: 235, y: 23), control1: CGPoint(x: 188, y: 4), control2: CGPoint(x: 216, y: 4))
    p.addCurve(to: CGPoint(x: 254, y: 128), control1: CGPoint(x: 254, y: 42), control2: CGPoint(x: 254, y: 70))
    p.addCurve(to: CGPoint(x: 235, y: 233), control1: CGPoint(x: 254, y: 186), control2: CGPoint(x: 254, y: 213))
    p.addCurve(to: CGPoint(x: 128, y: 252), control1: CGPoint(x: 216, y: 252), control2: CGPoint(x: 189, y: 252))
    p.addCurve(to: CGPoint(x: 21, y: 233), control1: CGPoint(x: 67, y: 252), control2: CGPoint(x: 40, y: 252))
    p.addCurve(to: CGPoint(x: 2, y: 128), control1: CGPoint(x: 2, y: 214), control2: CGPoint(x: 2, y: 186))
    p.addCurve(to: CGPoint(x: 21, y: 23), control1: CGPoint(x: 2, y: 70), control2: CGPoint(x: 2, y: 43))
    p.addCurve(to: CGPoint(x: 128, y: 4), control1: CGPoint(x: 40, y: 4), control2: CGPoint(x: 68, y: 4))
    p.closeSubpath()
    return p
}

func filePlatePath() -> CGPath {
    let p = CGMutablePath()
    p.move(to: CGPoint(x: 64, y: 66))
    p.addQuadCurve(to: CGPoint(x: 76, y: 54), control: CGPoint(x: 64, y: 54))
    p.addLine(to: CGPoint(x: 162, y: 54))
    p.addLine(to: CGPoint(x: 198, y: 90))
    p.addLine(to: CGPoint(x: 198, y: 192))
    p.addQuadCurve(to: CGPoint(x: 186, y: 204), control: CGPoint(x: 198, y: 204))
    p.addLine(to: CGPoint(x: 76, y: 204))
    p.addQuadCurve(to: CGPoint(x: 64, y: 192), control: CGPoint(x: 64, y: 204))
    p.closeSubpath()
    return p
}

func foldCornerPath() -> CGPath {
    let p = CGMutablePath()
    p.move(to: CGPoint(x: 162, y: 54))
    p.addLine(to: CGPoint(x: 162, y: 80))
    p.addQuadCurve(to: CGPoint(x: 172, y: 90), control: CGPoint(x: 162, y: 90))
    p.addLine(to: CGPoint(x: 198, y: 90))
    return p
}

func sheenPath() -> CGPath {
    let p = CGMutablePath()
    p.move(to: CGPoint(x: 68, y: 158))
    p.addQuadCurve(to: CGPoint(x: 193, y: 96), control: CGPoint(x: 104, y: 145))
    p.addLine(to: CGPoint(x: 195, y: 150))
    p.addQuadCurve(to: CGPoint(x: 68, y: 191), control: CGPoint(x: 100, y: 177))
    p.closeSubpath()
    return p
}

func pointerPath() -> CGPath {
    let p = CGMutablePath()
    p.move(to: CGPoint(x: 75, y: 63))
    p.addQuadCurve(to: CGPoint(x: 81, y: 59), control: CGPoint(x: 72, y: 55))
    p.addLine(to: CGPoint(x: 212, y: 139))
    p.addQuadCurve(to: CGPoint(x: 210, y: 146), control: CGPoint(x: 219, y: 144))
    p.addLine(to: CGPoint(x: 159, y: 155))
    p.addLine(to: CGPoint(x: 136, y: 207))
    p.addQuadCurve(to: CGPoint(x: 129, y: 206), control: CGPoint(x: 132, y: 214))
    p.closeSubpath()
    return p
}

func drawPrismIcon(in ctx: CGContext, pixelSize: CGFloat, logicalPointSize: CGFloat) {
    let small = logicalPointSize < 48
    // macOS 图标网格标准留白（大尺寸留 ~9% 安全边与 Dock 系统图标等大，16/32pt 留 ~3% 保持饱满清晰）
    let marginFrac: CGFloat = small ? 0.03 : 0.088
    let margin = pixelSize * marginFrac
    let drawSpan = pixelSize - margin * 2
    let scale = drawSpan / masterSize

    ctx.saveGState()
    // 转到 SVG 上左原点坐标系 (0...256, 向下为正)
    ctx.translateBy(x: margin, y: pixelSize - margin)
    ctx.scaleBy(x: scale, y: -scale)

    let squircle = squirclePath()

    // 1. 外部极轻投影（仅大尺寸）
    if !small {
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -4 * scale), blur: 10 * scale,
                      color: hex(0x04071D, alpha: 0.42).cgColor)
        ctx.addPath(squircle)
        ctx.setFillColor(hex(0x080E38).cgColor)
        ctx.fillPath()
        ctx.restoreGState()
    }

    // 2. 裁剪至超椭圆内绘制全部棱光层
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()

    // 深蓝底色渐变 ink
    let inkStops: [(CGFloat, NSColor)] = [
        (0.0, hex(0x1C3288)), (0.33, hex(0x172165)), (0.67, hex(0x100F47)), (1.0, hex(0x080E38)),
    ]
    drawLinearGradient(in: ctx, path: CGPath(rect: CGRect(x: 0, y: 0, width: 256, height: 256), transform: nil),
                       stops: inkStops, angleDeg: 65)

    // 左上青白入射光晕 beam
    let beamGrad = makeCGGradient([
        (0.0, hex(0xFFFFFF, alpha: 0.76)),
        (0.13, hex(0xBBFCFF, alpha: 0.76)),
        (0.37, hex(0x46EEFF, alpha: 0.53)),
        (1.0, hex(0x0095FF, alpha: 0.0)),
    ])
    ctx.drawRadialGradient(beamGrad,
                           startCenter: CGPoint(x: 48, y: 56), startRadius: 0,
                           endCenter: CGPoint(x: 48, y: 56), endRadius: 136,
                           options: [])

    // 右下紫光晕
    let purpleGrad = makeCGGradient([
        (0.0, hex(0x983BFF, alpha: 0.58)),
        (0.55, hex(0x983BFF, alpha: 0.24)),
        (1.0, hex(0x983BFF, alpha: 0.0)),
    ])
    ctx.saveGState()
    ctx.translateBy(x: 219, y: 196)
    ctx.scaleBy(x: 1.0, y: 72.0 / 83.0)
    ctx.drawRadialGradient(purpleGrad, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 96, options: [])
    ctx.restoreGState()

    // 3. 三张渐变折页（后→前：粉紫 11° / 靛蓝 1° / 青蓝 -9°）
    let pageConfigs: [(stops: [(CGFloat, NSColor)], angle: CGFloat, tx: CGFloat, ty: CGFloat, rot: CGFloat)] = [
        ([(0, hex(0xE0F5FF, alpha: 0.85)), (0.33, hex(0x846CFF, alpha: 0.80)),
          (0.67, hex(0xAF44FF, alpha: 0.88)), (1, hex(0xFF869F, alpha: 0.87))],
         85, 32, -18, 11),
        ([(0, hex(0xEAFAFF, alpha: 0.92)), (0.33, hex(0x70BAFF, alpha: 0.87)),
          (0.67, hex(0x7261FF, alpha: 0.87)), (1, hex(0xC6A4FF, alpha: 0.88))],
         72, 3, -3, 1),
        ([(0, hex(0xFFFFFF, alpha: 0.60)), (0.33, hex(0x36EFFF, alpha: 0.79)),
          (0.67, hex(0x178DFF, alpha: 1.0)), (1, hex(0x4144DB, alpha: 0.80))],
         78, -26, 12, -9),
    ]
    let opalStops: [(CGFloat, NSColor)] = [
        (0, hex(0xFFFFFF)), (0.33, hex(0x8AFCFF)), (0.67, hex(0x7574FF)), (1, hex(0xF7CFFF)),
    ]
    let plate = filePlatePath()
    let fold = foldCornerPath()
    let sheen = sheenPath()

    for page in pageConfigs {
        ctx.saveGState()
        ctx.translateBy(x: page.tx, y: page.ty)
        ctx.translateBy(x: 128, y: 128)
        ctx.rotate(by: page.rot * .pi / 180.0)
        ctx.translateBy(x: -128, y: -128)

        drawLinearGradient(in: ctx, path: plate, stops: page.stops, angleDeg: page.angle)
        strokeLinearGradient(in: ctx, path: plate, lineWidth: small ? 6.0 : 2.8, stops: opalStops, angleDeg: 50)

        ctx.addPath(fold)
        ctx.setFillColor(hex(0xF2FFFF, alpha: 0.70).cgColor)
        ctx.fillPath()
        ctx.addPath(fold)
        ctx.setStrokeColor(NSColor.white.cgColor)
        ctx.setLineWidth(small ? 2.8 : 1.8)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()

        if !small {
            ctx.addPath(sheen)
            ctx.setFillColor(hex(0xD5FFFF, alpha: 0.12).cgColor)
            ctx.fillPath()
        }
        ctx.restoreGState()
    }

    // 4. 棱镜折射光束（大中尺寸全部折射，小尺寸精简清晰）
    let rainStops: [(CGFloat, NSColor)] = [
        (0.0, hex(0x8DFFFF)), (0.25, hex(0xB1FAFF)), (0.50, hex(0xD6C1FF)),
        (0.75, hex(0xFFDBEF)), (1.0, hex(0xFFCDB9)),
    ]
    let beams = CGMutablePath()
    beams.move(to: CGPoint(x: -5, y: 23))
    beams.addLine(to: CGPoint(x: 76, y: 62))
    beams.addLine(to: CGPoint(x: 258, y: 203))
    beams.move(to: CGPoint(x: -5, y: 38))
    beams.addLine(to: CGPoint(x: 76, y: 62))
    beams.addLine(to: CGPoint(x: 246, y: 244))

    if !small {
        ctx.saveGState()
        ctx.setAlpha(0.55)
        ctx.setShadow(offset: .zero, blur: 6 * scale, color: hex(0x8DFFFF, alpha: 0.85).cgColor)
        strokeLinearGradient(in: ctx, path: beams, lineWidth: 7.5, stops: rainStops, angleDeg: 5)
        ctx.restoreGState()
    }
    strokeLinearGradient(in: ctx, path: beams, lineWidth: small ? 3.2 : 1.6, stops: rainStops, angleDeg: 5)

    // 5. 玻璃双面指针箭头（小尺寸无投影且加粗描边至 9）
    let arrow = pointerPath()
    let facetStops: [(CGFloat, NSColor)] = [
        (0, hex(0xF8FFFF)), (0.33, hex(0xFFFFFF)), (0.67, hex(0xB1F8FF)), (1, hex(0x91ACFF)),
    ]
    let cutglassStops: [(CGFloat, NSColor)] = [
        (0, hex(0xCAFFFF)), (0.25, hex(0xB9E6FF)), (0.50, hex(0x769CFF)),
        (0.75, hex(0xA588FF)), (1, hex(0xE2AFFF)),
    ]

    ctx.saveGState()
    if !small {
        ctx.setShadow(offset: CGSize(width: 3 * scale, height: -6 * scale), blur: 10 * scale,
                      color: hex(0x090846, alpha: 0.60).cgColor)
        ctx.addPath(arrow)
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fillPath()
    }
    ctx.restoreGState()

    drawLinearGradient(in: ctx, path: arrow, stops: facetStops, angleDeg: 52)
    ctx.addPath(arrow)
    ctx.setStrokeColor(NSColor.white.cgColor)
    ctx.setLineWidth(small ? 9.0 : 4.0)
    ctx.setLineJoin(.round)
    ctx.strokePath()

    // 蓝紫玻璃侧面
    let sideFacet = CGMutablePath()
    sideFacet.move(to: CGPoint(x: 77, y: 62))
    sideFacet.addLine(to: CGPoint(x: 157, y: 154))
    sideFacet.addLine(to: CGPoint(x: 132, y: 207))
    sideFacet.closeSubpath()
    drawLinearGradient(in: ctx, path: sideFacet, stops: cutglassStops, angleDeg: 100)

    // 上半纯白亮面
    let topFacet = CGMutablePath()
    topFacet.move(to: CGPoint(x: 77, y: 62))
    topFacet.addLine(to: CGPoint(x: 210, y: 143))
    topFacet.addLine(to: CGPoint(x: 157, y: 154))
    topFacet.closeSubpath()
    ctx.addPath(topFacet)
    ctx.setFillColor(NSColor.white.withAlphaComponent(0.86).cgColor)
    ctx.fillPath()

    // 棱脊高光线
    let ridge = CGMutablePath()
    ridge.move(to: CGPoint(x: 78, y: 62))
    ridge.addLine(to: CGPoint(x: 156, y: 153))
    ridge.addLine(to: CGPoint(x: 209, y: 145))
    ridge.move(to: CGPoint(x: 157, y: 153))
    ridge.addLine(to: CGPoint(x: 133, y: 204))
    ctx.addPath(ridge)
    ctx.setStrokeColor(NSColor.white.cgColor)
    ctx.setLineWidth(small ? 3.5 : 2.4)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.strokePath()

    // 6. (77, 61) 处星光晕与四角星芒
    let flareGrad = makeCGGradient([
        (0.0, hex(0xFFFFFF, alpha: 0.90)),
        (0.16, hex(0xBBFCFF, alpha: 0.82)),
        (0.42, hex(0x46EEFF, alpha: 0.56)),
        (1.0, hex(0x0095FF, alpha: 0.0)),
    ])
    ctx.drawRadialGradient(flareGrad,
                           startCenter: CGPoint(x: 77, y: 61), startRadius: 0,
                           endCenter: CGPoint(x: 77, y: 61), endRadius: 42,
                           options: [])

    let star = CGMutablePath()
    let pts: [(CGFloat, CGFloat)] = [(27, 60), (76, 59), (85, 15), (80, 58), (128, 61), (79, 63), (68, 105), (74, 63)]
    star.move(to: CGPoint(x: pts[0].0, y: pts[0].1))
    for pt in pts.dropFirst() { star.addLine(to: CGPoint(x: pt.0, y: pt.1)) }
    star.closeSubpath()
    ctx.addPath(star)
    ctx.setFillColor(NSColor.white.cgColor)
    ctx.fillPath()

    // 7. 外圈玻璃亮边
    ctx.addPath(squircle)
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.46).cgColor)
    ctx.setLineWidth(small ? 4.5 : 3.0)
    ctx.strokePath()

    ctx.restoreGState()
    ctx.restoreGState()
}

func makePNG(pixelSize: CGFloat, logicalPointSize: CGFloat, prefix: String) {
    let px = Int(pixelSize)
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: px, pixelsHigh: px,
        bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false,
        colorSpaceName: .calibratedRGB,
        bytesPerRow: 0, bitsPerPixel: 0
    )!
    rep.size = NSSize(width: pixelSize, height: pixelSize)
    NSGraphicsContext.saveGraphicsState()
    let gc = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = gc
    gc.shouldAntialias = true
    gc.imageInterpolation = .high
    drawPrismIcon(in: gc.cgContext, pixelSize: pixelSize, logicalPointSize: logicalPointSize)
    NSGraphicsContext.restoreGraphicsState()

    let url = URL(fileURLWithPath: "build/appicon/AppIcon.iconset/\(prefix).png")
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let png = rep.representation(using: .png, properties: [:])!
    try! png.write(to: url)
    print("wrote \(prefix).png (\(px)px, logical \(Int(logicalPointSize))pt) bytes=\(png.count)")
}

let specs: [(pixel: CGFloat, logical: CGFloat, name: String)] = [
    (16, 16, "icon_16x16"),
    (32, 16, "icon_16x16@2x"),
    (32, 32, "icon_32x32"),
    (64, 32, "icon_32x32@2x"),
    (128, 128, "icon_128x128"),
    (256, 128, "icon_128x128@2x"),
    (256, 256, "icon_256x256"),
    (512, 256, "icon_256x256@2x"),
    (512, 512, "icon_512x512"),
    (1024, 512, "icon_512x512@2x"),
]

for item in specs {
    makePNG(pixelSize: item.pixel, logicalPointSize: item.logical, prefix: item.name)
}
