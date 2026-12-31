import AppKit
import CoreGraphics
import ImageIO
import PDFKit
import UniformTypeIdentifiers

struct ImageConversionFailure {
    let source: URL
    let problem: Problem
}

struct ImageConversionSkip {
    let source: URL
    let reason: String
}

struct ImageConversionResult {
    var products: [URL] = []
    var skipped: [ImageConversionSkip] = []
    var failed: [ImageConversionFailure] = []
    var total: Int = 0
    var undoID: String?
}

struct PDFMergeResult {
    let url: URL
    let pageCount: Int
    var undoID: String?
}

extension PDFItemInfo {
    var isMergeable: Bool { !isChecking && !isLocked && pageCount > 0 }
}

/// 图片转换/压缩与多 PDF 合并。纯 ImageIO + PDFKit，零第三方库。
/// 图片逐张在 autoreleasepool 内解码、写出，绝不把所有图片同时读进内存。
enum MediaOps {
    private enum ImageFormat {
        case jpeg
        case png
        case heic

        var typeIdentifier: CFString {
            switch self {
            case .jpeg: return UTType.jpeg.identifier as CFString
            case .png: return UTType.png.identifier as CFString
            case .heic: return UTType.heic.identifier as CFString
            }
        }

        var ext: String {
            switch self {
            case .jpeg: return "jpg"
            case .png: return "png"
            case .heic: return "heic"
            }
        }

        var isLossy: Bool { self != .png }
    }

    private struct FormatPlan {
        let primary: ImageFormat
        let alternative: ImageFormat?
        let isCompression: Bool
    }

    private enum ConversionOutcome {
        case product(FileOps.Output)
        case skipped(String)
    }

    // MARK: - 图片转换 / 压缩

    /// 同步处理（调用方放在后台线程）。每张图完成后回调 `(completed, total)`。
    /// 成功后写入 UndoCenter，并仅在访达前台时选中新产物。
    static func convertImages(_ urls: [URL], request: ImageConvertRequest,
                              progress: ((Int, Int) -> Void)? = nil) -> ImageConversionResult {
        let images = MediaFileClassifier.images(in: urls)
        var result = ImageConversionResult(total: images.count)
        guard !images.isEmpty else {
            progress?(0, 0)
            return result
        }

        var products: [URL] = []
        var items: [UndoCenter.ProductItem] = []
        for (index, url) in images.enumerated() {
            autoreleasepool {
                do {
                    switch try convertOne(url, request: request) {
                    case .product(let product):
                        products.append(product.url)
                        if let item = product.undoItem { items.append(item) }
                    case .skipped(let reason):
                        result.skipped.append(ImageConversionSkip(source: url, reason: reason))
                    }
                } catch {
                    result.failed.append(ImageConversionFailure(source: url, problem: Problem(error)))
                }
            }
            progress?(index + 1, images.count)
        }
        result.products = products

        if !products.isEmpty {
            if !items.isEmpty {
                result.undoID = UndoCenter.shared.record(.products(
                    kind: .convertImages, title: imageTransactionTitle(request.preset, count: items.count),
                    items: items))
            }
            FinderBridge.revealIfFinderActive(products)
        }
        return result
    }

    private static func imageTransactionTitle(_ preset: ImageProcessPreset, count: Int) -> String {
        switch preset {
        case .jpg: return L10n.text("转换 %@ 张图片为 JPG", count)
        case .png: return L10n.text("转换 %@ 张图片为 PNG", count)
        case .heic: return L10n.text("转换 %@ 张图片为 HEIC", count)
        case .compressStandard: return L10n.text("标准压缩 %@ 张图片", count)
        case .compressSmall: return L10n.text("更小体积压缩 %@ 张图片", count)
        }
    }

    private static func convertOne(_ url: URL, request: ImageConvertRequest) throws -> ConversionOutcome {
        guard FileOps.Item(url, followLinks: false) != .missing else { throw Problem.gone }
        guard let source = CGImageSourceCreateWithURL(
            url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
            CGImageSourceGetCount(source) > 0 else {
            throw Problem(reason: L10n.text("「%@」打不开，可能不是支持的图片格式", url.lastPathComponent))
        }
        if let reason = MediaFileClassifier.singleImageSkipReason(source) {
            return .skipped(reason)
        }
        let index = CGImageSourceGetPrimaryImageIndex(source)
        let sourceProperties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] ?? [:]
        let split = FileOps.splitName(url)
        let folder = url.deletingLastPathComponent()
        let originalSize = fileSize(url)
        let quality = min(max(request.quality, 0.30), 1.0)

        guard let image = CGImageSourceCreateImageAtIndex(
            source, index, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else {
            throw Problem(reason: L10n.text("「%@」解码失败", url.lastPathComponent))
        }
        let plan = formatPlan(for: url, preset: request.preset, imageHasAlpha: hasAlpha(image))
        let orientation = orientation(from: sourceProperties)

        if !plan.isCompression {
            let prepared = prepareImage(image, format: plan.primary)
            let properties = destinationProperties(orientation: orientation, quality: quality, format: plan.primary)
            let product = try encodeAndCommit(image: prepared, type: plan.primary.typeIdentifier,
                                              properties: properties, base: split.base,
                                              ext: plan.primary.ext, in: folder)
            return .product(product)
        }

        let attempts = compressionAttempts(preset: request.preset, quality: quality, plan: plan, image: image)
        let product = try encodeCompressed(image: image, attempts: attempts, orientation: orientation,
                                           base: split.base, in: folder, originalSize: originalSize)
        if let product { return .product(product) }
        return .skipped(L10n.text("已经足够小，没有生成更大的文件"))
    }

    private static func formatPlan(for url: URL, preset: ImageProcessPreset,
                                   imageHasAlpha: Bool) -> FormatPlan {
        switch preset {
        case .jpg:
            return FormatPlan(primary: .jpeg, alternative: nil, isCompression: false)
        case .png:
            return FormatPlan(primary: .png, alternative: nil, isCompression: false)
        case .heic:
            return FormatPlan(primary: .heic, alternative: nil, isCompression: false)
        case .compressStandard, .compressSmall:
            let sourceExt = url.pathExtension.lowercased()
            let primary: ImageFormat
            if ["jpg", "jpeg"].contains(sourceExt) {
                primary = .jpeg
            } else if ["heic", "heif", "avif"].contains(sourceExt) {
                primary = .heic
            } else if imageHasAlpha {
                primary = .heic
            } else {
                primary = .jpeg
            }
            let alternative: ImageFormat?
            if imageHasAlpha {
                alternative = nil
            } else if primary == .jpeg {
                alternative = .heic
            } else {
                alternative = .jpeg
            }
            return FormatPlan(primary: primary, alternative: alternative, isCompression: true)
        }
    }

    private static func compressionAttempts(preset: ImageProcessPreset, quality: Double,
                                            plan: FormatPlan, image: CGImage)
        -> [(format: ImageFormat, quality: Double, scale: Double)] {
        let isSmall = preset == .compressSmall
        let minimum = isSmall ? 0.30 : min(quality, 0.50)
        var attempts: [(format: ImageFormat, quality: Double, scale: Double)] = []
        var current = quality
        while current >= minimum - 0.0001 {
            attempts.append((plan.primary, current, 1.0))
            current -= isSmall ? 0.08 : 0.10
        }
        if let alternative = plan.alternative {
            attempts.append((alternative, isSmall ? 0.42 : 0.62, 1.0))
            if isSmall { attempts.append((alternative, 0.32, 1.0)) }
        }
        // 超大图（> 12MP）在质量降到最低仍不够小时，适度缩小尺寸再试。
        if isSmall, image.width * image.height > 12_000_000 {
            attempts.append((plan.primary, 0.45, 0.80))
            attempts.append((plan.primary, 0.35, 0.65))
            if let alternative = plan.alternative {
                attempts.append((alternative, 0.35, 0.65))
            }
        }
        return attempts
    }

    private static func encodeAndCommit(image: CGImage, type: CFString, properties: [CFString: Any],
                                        base: String, ext: String, in folder: URL) throws -> FileOps.Output {
        do {
            return try FileOps.staged(in: folder) { temporary in
                try encode(image, to: temporary, type: type, properties: properties)
                return try FileOps.publish(temporary, base: base, ext: ext, in: folder)
            }
        } catch {
            throw FileOps.explain(error, writingIn: folder)
        }
    }

    private static func encodeCompressed(image: CGImage,
                                         attempts: [(format: ImageFormat, quality: Double, scale: Double)],
                                         orientation: Int?, base: String, in folder: URL,
                                         originalSize: Int64) throws -> FileOps.Output? {
        do {
            return try FileOps.staged(in: folder) { temporary in
                var lastFailure: Error?
                var encoded = false
                for attempt in attempts {
                    try? FileManager.default.removeItem(at: temporary)
                    let prepared = prepareImage(image, format: attempt.format, scale: attempt.scale)
                    let properties = destinationProperties(orientation: orientation,
                                                            quality: attempt.quality,
                                                            format: attempt.format)
                    do {
                        try encode(prepared, to: temporary, type: attempt.format.typeIdentifier,
                                   properties: properties)
                    } catch {
                        lastFailure = error
                        continue
                    }
                    let size = fileSize(temporary)
                    guard size > 0 else { continue }
                    encoded = true
                    guard size < originalSize else { continue }
                    return try FileOps.publish(temporary, base: base, ext: attempt.format.ext, in: folder)
                }
                if !encoded { throw lastFailure ?? Problem(reason: L10n.text("图片编码失败")) }
                return nil
            }
        } catch {
            throw FileOps.explain(error, writingIn: folder)
        }
    }

    private static func encode(_ image: CGImage, to url: URL, type: CFString,
                               properties: [CFString: Any]) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, type, 1, nil) else {
            throw Problem(reason: L10n.text("这个格式暂时写不出来"))
        }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw Problem(reason: L10n.text("图片写出失败"))
        }
    }

    private static func destinationProperties(orientation: Int?, quality: Double,
                                              format: ImageFormat) -> [CFString: Any] {
        var properties: [CFString: Any] = [:]
        if let orientation { properties[kCGImagePropertyOrientation] = orientation }
        if format.isLossy { properties[kCGImageDestinationLossyCompressionQuality] = quality }
        return properties
    }

    private static func prepareImage(_ image: CGImage, format: ImageFormat, scale: Double = 1.0) -> CGImage {
        var result = image
        if scale < 0.999 {
            let width = max(1, Int((Double(image.width) * scale).rounded()))
            let height = max(1, Int((Double(image.height) * scale).rounded()))
            let colorSpace = image.colorSpace
                ?? CGColorSpace(name: CGColorSpace.sRGB)
                ?? CGColorSpaceCreateDeviceRGB()
            let alpha = hasAlpha(image)
            let bitmapInfo = alpha
                ? CGImageAlphaInfo.premultipliedLast.rawValue
                : CGImageAlphaInfo.noneSkipLast.rawValue
            if let context = CGContext(data: nil, width: width, height: height,
                                       bitsPerComponent: 8, bytesPerRow: 0,
                                       space: colorSpace, bitmapInfo: bitmapInfo) {
                context.interpolationQuality = .high
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                if let scaled = context.makeImage() { result = scaled }
            }
        }
        if format == .jpeg, hasAlpha(result) {
            result = flattenedOnWhite(result)
        } else if format == .heic, result.colorSpace?.model != .rgb {
            result = convertedToRGB(result)
        } else if format == .png, let model = result.colorSpace?.model,
                  model != .rgb && model != .monochrome {
            result = convertedToRGB(result)
        }
        return result
    }

    static func hasAlpha(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return false
        default: return true
        }
    }

    /// PNG 透明通道转 JPG 时铺白底，避免透明区域变黑。
    private static func flattenedOnWhite(_ image: CGImage) -> CGImage {
        let colorSpace: CGColorSpace
        if let space = image.colorSpace, space.model == .rgb {
            colorSpace = space
        } else {
            colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        }
        guard let context = CGContext(data: nil, width: image.width, height: image.height,
                                      bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return image
        }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage() ?? image
    }

    private static func convertedToRGB(_ image: CGImage) -> CGImage {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let alpha = hasAlpha(image)
        let bitmapInfo = alpha
            ? CGImageAlphaInfo.premultipliedLast.rawValue
            : CGImageAlphaInfo.noneSkipLast.rawValue
        guard let context = CGContext(data: nil, width: image.width, height: image.height,
                                      bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace,
                                      bitmapInfo: bitmapInfo) else { return image }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage() ?? image
    }

    // MARK: - 图片体积估算

    /// 异步估算输出名与体积；缩略图采样 + 缓存，不阻塞主线程。
    static func estimateImages(_ urls: [URL], preset: ImageProcessPreset, quality: Double,
                               completion: @escaping ([ImageEstimate]) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let result = estimates(urls, presets: [preset], quality: quality)[preset] ?? []
            DispatchQueue.main.async { completion(result) }
        }
    }

    private struct ImageHeader {
        let type: String
        let pixels: Double
        let alpha: Bool
        let skipReason: String?
    }

    private struct EstimateInput {
        let url: URL
        let key: String
        let original: Int64
        let header: ImageHeader
    }

    private static var headers: [String: ImageHeader] = [:]
    private static var samples: [String: CGImage] = [:]
    static let imageSampleLimit = 10

#if CORE_TESTS
    static var cachedThumbnailCount: Int {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return samples.count
    }
#endif

    /// 质量滑块使用的缩略图只保留到面板关闭，重新打开时仍可复用体积估算值。
    static func releaseThumbnails() {
        cacheLock.lock()
        samples.removeAll()
        cacheLock.unlock()
    }

    /// 逐项读取文件头，不为整批图片解码像素。即使没被抽样，多帧图片也会在预览中标出。
    private static func estimateInput(_ url: URL) -> EstimateInput {
        var version = try? FileIdentity.version(of: url)
        if version?.identity.type == S_IFLNK {
            version = try? FileIdentity.version(of: url.resolvingSymlinksInPath())
        }
        let key = cacheKey(url: url, version: version)
        let original = version?.identity.size ?? 0
        cacheLock.lock()
        let cached = headers[key]
        cacheLock.unlock()
        if let cached { return EstimateInput(url: url, key: key, original: original, header: cached) }

        let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
        let reason = source.flatMap(MediaFileClassifier.singleImageSkipReason)
        let properties = source.flatMap { source -> [CFString: Any]? in
            guard CGImageSourceGetCount(source) > 0 else { return nil }
            let index = CGImageSourceGetPrimaryImageIndex(source)
            return CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        }
        let pixels = pixelSize(from: properties).map { Double($0.width) * Double($0.height) } ?? 0
        let header = ImageHeader(type: source.flatMap { CGImageSourceGetType($0) as String? } ?? url.pathExtension,
                                 pixels: pixels, alpha: properties?[kCGImagePropertyHasAlpha] as? Bool ?? false,
                                 skipReason: reason)
        if pixels > 0, version != nil, !Task.isCancelled {
            cacheLock.lock()
            if headers.count >= 2048, let victim = headers.keys.first { headers.removeValue(forKey: victim) }
            headers[key] = header
            cacheLock.unlock()
        }
        return EstimateInput(url: url, key: key, original: original, header: header)
    }

    /// 按格式和透明通道分组，再按文件大小分层，每层用中位项的编码比例估算。
    /// 返回原数组下标，文件名、原始字节数和结果的顺序始终按选区计算。
    private static func representativeIndices(_ inputs: [EstimateInput]) -> [Int] {
        var indices = Array(inputs.indices)
        guard inputs.count > imageSampleLimit else { return indices }
        let eligible = inputs.indices.filter { inputs[$0].header.skipReason == nil && inputs[$0].header.pixels > 0 }
        let groups = Dictionary(grouping: eligible) { index in
            let header = inputs[index].header
            return header.type + (header.alpha ? "-alpha" : "")
        }
        let remaining = max(0, imageSampleLimit - groups.count)
        for group in groups.values {
            if Task.isCancelled { break }
            let sorted = group.sorted { inputs[$0].original < inputs[$1].original }
            let count = min(group.count, 1 + group.count * remaining / eligible.count)
            for part in 0..<count {
                let start = part * sorted.count / count
                let end = (part + 1) * sorted.count / count
                let representative = sorted[(start + end) / 2]
                for index in sorted[start..<end] { indices[index] = representative }
            }
        }
        return indices
    }

    private static func sample(_ input: EstimateInput) -> CGImage? {
        cacheLock.lock()
        let cached = samples[input.key]
        cacheLock.unlock()
        if let cached { return cached }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: false,
            kCGImageSourceThumbnailMaxPixelSize: 256,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard !Task.isCancelled,
              let source = CGImageSourceCreateWithURL(input.url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let thumb = CGImageSourceCreateThumbnailAtIndex(
                source, CGImageSourceGetPrimaryImageIndex(source), options as CFDictionary) else { return nil }
        cacheLock.lock()
        defer { cacheLock.unlock() }
        guard !Task.isCancelled else { return nil }
        if samples.count >= 24, let victim = samples.keys.first { samples.removeValue(forKey: victim) }
        samples[input.key] = thumb
        return thumb
    }

    static func estimates(_ urls: [URL], presets: [ImageProcessPreset],
                          quality: Double) -> [ImageProcessPreset: [ImageEstimate]] {
        guard !presets.isEmpty, !Task.isCancelled else { return [:] }
        var inputs: [EstimateInput] = []
        for url in urls {
            if Task.isCancelled { return [:] }
            if MediaFileClassifier.isImage(url) {
                inputs.append(autoreleasepool { estimateInput(url) })
            }
        }
        let representatives = representativeIndices(inputs)
        var results: [ImageProcessPreset: [ImageEstimate]] = [:]
        var reserved: [ImageProcessPreset: [String: Set<String>]] = [:]
        var caseSensitivity: [String: Bool] = [:]
        let quality = min(max(quality, 0.30), 1.0)
        for (index, input) in inputs.enumerated() {
            if Task.isCancelled { return [:] }
            autoreleasepool {
                let url = input.url
                if let reason = input.header.skipReason {
                    let name = L10n.text("「%@」：%@", url.lastPathComponent, reason)
                    let retained = ImageEstimate(sourceURL: url, outputName: name,
                                                 originalBytes: input.original, estimatedBytes: input.original)
                    for preset in presets { results[preset, default: []].append(retained) }
                    return
                }
                let reference = inputs[representatives[index]]
                let sizeKey = "\(reference.key)|\(quality)"
                let cached = cachedEstimate(sizeKey)
                var sizes = cached ?? EncodedSizes()
                let folder = url.deletingLastPathComponent()
                let path = folder.path
                let sensitive = caseSensitivity[path] ?? BatchRenamePlan.isCaseSensitiveVolume(folder)
                caseSensitivity[path] = sensitive
                let base = String(url.lastPathComponent.dropLast(url.pathExtension.count + 1))
                for preset in presets {
                    if Task.isCancelled { return }
                    let q = preset.supportsQuality ? quality : 1
                    let plan = formatPlan(for: url, preset: preset, imageHasAlpha: input.header.alpha)
                    if sizes.bytes[plan.primary] == nil, reference.header.pixels > 0,
                       let thumbnail = sample(reference), !Task.isCancelled {
                        sizes.bytes[plan.primary] = sampleEstimate(thumbnail, pixels: reference.header.pixels,
                                                                   plan: plan, quality: q)
                    }
                    // 文件名随目录内容变化，每次重新检查，各预设各自保留批内已占用的名字。
                    let name = FileOps.nextFreeName(base, plan.primary.ext, in: folder, caseSensitive: sensitive,
                                                    reserved: reserved[preset]?[path] ?? [])
                    reserved[preset, default: [:]][path, default: []]
                        .insert(BatchRenamePlan.normalizedKey(name, caseSensitive: sensitive))
                    var sampled = sizes.bytes[plan.primary]
                    if let measured = sampled, representatives[index] != index, reference.original > 0 {
                        let ratio = Double(input.original) / Double(reference.original)
                        sampled = Int64(exactly: (Double(measured) * ratio).rounded())
                    }
                    let bytes = estimateBytes(for: url, preset: preset, quality: q, plan: plan,
                                              sampled: sampled, originalBytes: input.original)
                    results[preset, default: []].append(ImageEstimate(sourceURL: url, outputName: name,
                                                                      originalBytes: input.original, estimatedBytes: bytes))
                }
                if sizes.bytes.count > (cached?.bytes.count ?? 0) {
                    storeEstimate(sizeKey, sizes)
                }
            }
        }
        return Task.isCancelled ? [:] : results
    }

    private static func estimateBytes(for url: URL, preset: ImageProcessPreset, quality: Double,
                                      plan: FormatPlan, sampled: Int64?,
                                      originalBytes: Int64) -> Int64 {
        let estimate = sampled ?? heuristicEstimate(url: url, preset: preset, quality: quality,
                                                   originalBytes: originalBytes)
        if plan.isCompression {
            return min(estimate, max(0, originalBytes))
        }
        return max(1, estimate)
    }

    private static func sampleEstimate(_ thumbnail: CGImage, pixels: Double,
                                       plan: FormatPlan, quality: Double) -> Int64? {
        let prepared = prepareImage(thumbnail, format: plan.primary)
        let destinationProperties = destinationProperties(orientation: nil, quality: quality,
                                                          format: plan.primary)
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data as CFMutableData, plan.primary.typeIdentifier, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, prepared, destinationProperties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        let thumbnailBytes = Int64(data.length)
        guard thumbnailBytes > 0 else { return nil }
        let thumbnailPixels = Double(max(1, thumbnail.width * thumbnail.height))
        let ratio = max(1.0, pixels / thumbnailPixels)
        let factor = plan.primary == .png ? 1.0 : 0.82
        return Int64(exactly: (Double(thumbnailBytes) * ratio * factor).rounded(.down))
    }

    private static func heuristicEstimate(url: URL, preset: ImageProcessPreset, quality: Double,
                                          originalBytes: Int64) -> Int64 {
        let sourceExt = url.pathExtension.lowercased()
        let base = Double(max(0, originalBytes))
        let value: Double
        switch preset {
        case .jpg:
            let factor: Double = ["jpg", "jpeg"].contains(sourceExt) ? 1.0 : (sourceExt == "png" ? 0.45 : 1.15)
            value = base * (quality / 0.85) * factor
        case .png:
            value = base * (sourceExt == "png" ? 1.0 : 1.8)
        case .heic:
            let factor: Double = ["heic", "heif", "avif"].contains(sourceExt) ? 1.0 : 0.6
            value = base * (quality / 0.82) * factor
        case .compressStandard:
            value = base * 0.78
        case .compressSmall:
            value = base * 0.55
        }
        return Int64(exactly: value.rounded()) ?? originalBytes
    }

    private struct EncodedSizes {
        var bytes: [ImageFormat: Int64] = [:]
    }

    private static let cacheLock = NSLock()
    private static var estimateCache: [String: EncodedSizes] = [:]
    private static let cacheLimit = 512

    private static func cacheKey(url: URL, version: FileIdentity.Version?) -> String {
        guard let version else { return "\(url.path)|missing" }
        let file = version.identity
        return "\(url.path)|\(file.volume):\(file.inode):\(file.birthSec):\(file.birthNsec):\(file.size)"
            + ":\(file.mtimeSec):\(file.mtimeNsec):\(version.changed.tv_sec):\(version.changed.tv_nsec)"
    }

    private static func cachedEstimate(_ key: String) -> EncodedSizes? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return estimateCache[key]
    }

    private static func storeEstimate(_ key: String, _ value: EncodedSizes) {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if estimateCache[key] != nil {
            estimateCache[key]?.bytes.merge(value.bytes) { _, new in new }
        } else {
            if estimateCache.count >= cacheLimit, let victim = estimateCache.keys.first {
                estimateCache.removeValue(forKey: victim)
            }
            estimateCache[key] = value
        }
    }

    // MARK: - PDF 检查 / 合并

    /// 异步读取每份 PDF 的页数、体积与加密状态；回调在主线程。
    static func inspectPDFs(_ urls: [URL], completion: @escaping ([PDFItemInfo]) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let infos = MediaFileClassifier.pdfs(in: urls).map { url in
                autoreleasepool { inspectPDF(url).info }
            }
            DispatchQueue.main.async { completion(infos) }
        }
    }

    private static func inspectPDF(_ url: URL) -> (info: PDFItemInfo, document: PDFDocument?) {
        let document = PDFDocument(url: url)
        let locked = document.map {
            $0.isLocked || ($0.isEncrypted && !$0.unlock(withPassword: ""))
        } ?? false
        let pageCount = locked ? 0 : (document?.pageCount ?? 0)
        let info = PDFItemInfo(url: url, pageCount: pageCount, fileSize: fileSize(url), isLocked: locked)
        return (info, document)
    }

    /// 严格按传入顺序合并 PDF。遇到加密/损坏/只读立即中止；成功后写入 UndoCenter 并选中产物。
    static func mergePDFs(_ urls: [URL], progress: ((Int, Int) -> Void)? = nil)
        -> Result<PDFMergeResult, Problem> {
        let pdfs = MediaFileClassifier.pdfs(in: urls)
        guard pdfs.count >= 2 else {
            return .failure(Problem(reason: L10n.text("至少要选两份 PDF 才能合并")))
        }
        let first = pdfs[0]
        let folder = first.deletingLastPathComponent()
        if (try? folder.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly == true {
            return .failure(Problem(reason: L10n.text("这个磁盘是只读的，换到可写文件夹再合并")))
        }
        if FileOps.isReadOnly(folder) {
            return .failure(.cannotWrite(folder))
        }

        let progressTotal = 100
        var documents: [PDFDocument] = []
        var fields = PDFFieldOwners()
        var totalPages = 0
        for (index, url) in pdfs.enumerated() {
            do {
                let (document, names) = try autoreleasepool { try loadMergeablePDF(url) }
                if let earlier = fields.register(names, at: index) {
                    let reason = L10n.text("「%@」和「%@」有同名表单字段，合并可能改变填写内容，请单独保留原件",
                                           pdfs[earlier].lastPathComponent, url.lastPathComponent)
                    return .failure(Problem(reason: reason))
                }
                documents.append(document)
                totalPages += document.pageCount
                progress?((index + 1) * 20 / pdfs.count, progressTotal)
            } catch {
                return .failure(Problem(error))
            }
        }

        let output = PDFDocument()
        var reported = 20
        for document in documents {
            for pageIndex in 0..<document.pageCount {
                guard let page = document.page(at: pageIndex) else {
                    return .failure(Problem(reason: L10n.text("读取 PDF 页面失败，没能合并")))
                }
                output.insert(page, at: output.pageCount)
                let percent = 20 + output.pageCount * 65 / max(totalPages, 1)
                if percent > reported {
                    progress?(percent, progressTotal)
                    reported = percent
                }
            }
        }
        guard output.pageCount == totalPages else {
            return .failure(Problem(reason: L10n.text("合并后的页数不对，已取消")))
        }

        let base = FileOps.splitName(first).base + L10n.text("-合并")
        let published: FileOps.Output
        do {
            published = try FileOps.staged(in: folder) { temporary in
                guard autoreleasepool(invoking: { output.write(to: temporary) }) else {
                    throw Problem(reason: L10n.text("没能写入合并后的 PDF"))
                }
                return try FileOps.publish(temporary, base: base, ext: "pdf", in: folder)
            }
        } catch {
            return .failure(FileOps.explain(error, writingIn: folder))
        }

        var undoID: String?
        if let item = published.undoItem {
            undoID = UndoCenter.shared.record(.products(
                kind: .mergePDFs, title: L10n.text("合并 %@ 份 PDF", pdfs.count), items: [item]))
        }
        progress?(progressTotal, progressTotal)
        FinderBridge.revealIfFinderActive([published.url])
        return .success(PDFMergeResult(url: published.url, pageCount: totalPages, undoID: undoID))
    }

    private static func loadMergeablePDF(_ url: URL) throws -> (PDFDocument, Set<String>) {
        guard FileOps.Item(url, followLinks: false) != .missing else {
            throw Problem(reason: L10n.text("「%@」已经不在了", url.lastPathComponent), isGone: true)
        }
        let (info, document) = inspectPDF(url)
        guard let document else {
            throw Problem(reason: L10n.text("「%@」打不开，可能已经损坏", url.lastPathComponent))
        }
        if info.isLocked {
            throw Problem(reason: L10n.text("「%@」有密码保护，没能合并。先在「预览」里解锁另存后再合并", url.lastPathComponent))
        }
        guard info.isMergeable else {
            throw Problem(reason: L10n.text("「%@」里没有可合并的页面", url.lastPathComponent))
        }
        return (document, try PDFFormInfo(document, name: url.lastPathComponent).names)
    }

    // MARK: - 小工具

    private static func orientation(from properties: [CFString: Any]) -> Int? {
        if let value = properties[kCGImagePropertyOrientation] as? Int { return value }
        if let value = properties[kCGImagePropertyOrientation] as? NSNumber { return value.intValue }
        return nil
    }

    private static func pixelSize(from properties: [CFString: Any]?) -> (width: Int, height: Int)? {
        guard let properties,
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              width > 0, height > 0 else { return nil }
        return (width, height)
    }

    private static func fileSize(_ url: URL) -> Int64 {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? NSNumber else { return 0 }
        return size.int64Value
    }
}
