import Foundation

/// 压缩与解压。都在目标文件夹里用隐藏的临时文件做，成功了才改成正式名字。
enum Archive {
    // MARK: - 压缩

    static func compress(_ sources: [URL]) throws -> FileOps.Output {
        guard !sources.isEmpty else { throw Problem.gone }
        for source in sources where FileOps.Item(source, followLinks: false) == .missing {
            throw Problem(reason: L10n.text("「%@」已经不在了", source.lastPathComponent), isGone: true)
        }
        let folder = sources[0].deletingLastPathComponent()
        let name = sources.count == 1 ? FileOps.splitName(sources[0]).base : L10n.text("归档")
        let root = commonFolder(of: sources)
        let members = sources.map { String($0.path.dropFirst(root == "/" ? 1 : root.count + 1)) }

        return try staged(in: folder) { workspace in
            // 名单走文件，用 NUL 分隔：名字以 - 或 @ 开头、带换行都不会被当成命令参数
            let list = workspace.appendingPathComponent("list")
            let zip = workspace.appendingPathComponent("archive.zip")
            try Data(members.joined(separator: "\0").utf8).write(to: list)
            let result = Shell.run(bsdtar, [
                "--format", "zip",
                // 只要文件本身，不带 macOS 专有的附加信息，Windows 上打开才干净
                "--no-mac-metadata", "--no-xattrs", "--no-acls", "--no-fflags",
                "-cf", zip.path, "--null", "-T", list.path,
            ], in: URL(fileURLWithPath: root, isDirectory: true), environment: utf8)
            guard result.succeeded else { throw reason(result, otherwise: L10n.text("系统的压缩工具没有成功")) }
            return try FileOps.publish(zip, base: name, ext: "zip", in: folder)
        }
    }

    /// 一般就是它们所在的文件夹；从「最近使用」里选中的文件可能来自不同位置，取共同的上级
    private static func commonFolder(of sources: [URL]) -> String {
        var common = sources[0].deletingLastPathComponent().pathComponents
        for source in sources.dropFirst() {
            let other = source.deletingLastPathComponent().pathComponents
            common = zip(common, other).prefix { $0 == $1 }.map(\.0)
        }
        return NSString.path(withComponents: common)
    }

    // MARK: - 解压

    /// 解到与压缩包同名的文件夹里，返回那个文件夹
    static func extract(_ zip: URL) throws -> FileOps.Output {
        guard FileOps.Item(zip) != .missing else { throw Problem.gone }
        let index = ZipIndex(zip)
        if index?.isEncrypted == true {
            throw Problem(reason: L10n.text("这个压缩包有密码。双击它，用系统自带的解压工具输入密码"))
        }
        let folder = zip.deletingLastPathComponent()
        let name = FileOps.splitName(zip).base

        return try staged(in: folder) { workspace in
            let result: Shell.Result
            if index?.usesGBK == true {
                // Windows 打的包文件名是 GBK，系统的 ditto 会解成乱码。
                // 给一个假密码：真遇到加密内容时直接报错，而不是反复询问
                result = Shell.run(bsdtar, ["-xf", zip.path, "-C", workspace.path, "--passphrase", "-",
                                            "--options", "zip:hdrcharset=GB18030"], environment: utf8)
                keepQuarantine(from: zip, on: workspace)
            } else {
                result = Shell.run("/usr/bin/ditto", ["-x", "-k", zip.path, workspace.path])
            }
            guard result.succeeded else { throw reason(result, otherwise: L10n.text("压缩包已经损坏，或者不是 ZIP 格式")) }

            let fm = FileManager.default
            let contents = try fm.contentsOfDirectory(at: workspace, includingPropertiesForKeys: [.isDirectoryKey])
                .filter { !["__MACOSX", ".DS_Store"].contains($0.lastPathComponent) }
            guard !contents.isEmpty else { throw Problem(reason: L10n.text("压缩包是空的")) }
            // proj.zip 里本来就只有一个 proj 文件夹时，不再套一层 proj/proj
            let only = contents.count == 1 ? contents[0] : nil
            let unwrap = only.map { FileOps.Item($0, followLinks: false).isFolder == true
                && $0.lastPathComponent.compare(name, options: .caseInsensitive) == .orderedSame } ?? false
            guard unwrap else {
                return try FileOps.publish(workspace, base: name, ext: "", in: folder)
            }
            // 只读的文件夹系统不让换位置，先放开权限，放好以后再改回去
            let mode = try fm.attributesOfItem(atPath: contents[0].path)[.posixPermissions] as? Int ?? 0o755
            try fm.setAttributes([.posixPermissions: mode | 0o200], ofItemAtPath: contents[0].path)
            let final = try FileOps.publish(contents[0], base: name, ext: "", in: folder)
            try? fm.setAttributes([.posixPermissions: mode], ofItemAtPath: final.url.path)
            return final
        }
    }

    /// 从网上下载的压缩包带有「隔离」标记，解出来的文件要照样带上，
    /// 否则第一次打开时 macOS 不会再做安全检查（ditto 自己会处理，bsdtar 不会）
    private static func keepQuarantine(from zip: URL, on folder: URL) {
        let name = "com.apple.quarantine"
        let length = getxattr(zip.path, name, nil, 0, 0, 0)
        guard length > 0 else { return }
        var value = [UInt8](repeating: 0, count: length)
        guard getxattr(zip.path, name, &value, length, 0, 0) == length else { return }
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)
        while let file = files?.nextObject() as? URL {
            setxattr(file.path, name, value, length, 0, XATTR_NOFOLLOW)
        }
    }

    // MARK: - 共用

    private static let bsdtar = "/usr/bin/bsdtar"
    /// 双击启动的 App 没有语言环境，bsdtar 会因此不认识中文名
    private static let utf8 = ["LC_ALL": "en_US.UTF-8", "PATH": "/usr/bin:/bin"]

    private static func staged<T>(in folder: URL, _ work: (URL) throws -> T) throws -> T {
        do {
            return try FileOps.staged(in: folder) { workspace in
                try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: false)
                return try work(workspace)
            }
        } catch {
            throw FileOps.explain(error, writingIn: folder)
        }
    }

    private static func reason(_ result: Shell.Result, otherwise: String) -> Problem {
        let output = result.output
        if output.contains("No space left") { return Problem(reason: L10n.text("磁盘空间不够")) }
        if output.contains("Permission denied") || output.contains("Operation not permitted") {
            return Problem(reason: L10n.text("里面有文件没有读取权限"))
        }
        return Problem(reason: otherwise)
    }
}

/// 只看 ZIP 的目录部分，判断要用哪种办法解压
struct ZipIndex {
    var isEncrypted = false
    /// 文件名没标明编码，又不是 UTF-8，但按 GBK 读得通：中文 Windows 打的包
    var usesGBK = false

    /// 找不到目录（不是 ZIP，或者已经损坏）时为 nil
    init?(_ url: URL) {
        guard let file = try? FileHandle(forReadingFrom: url), let size = try? file.seekToEnd(), size >= 22 else {
            return nil
        }
        defer { try? file.close() }
        func read(_ offset: UInt64, _ count: UInt64) -> [UInt8]? {
            // 损坏的文件里数字可能大得离谱，相加会溢出，所以用减法比较
            guard count > 0, count <= min(size, 256 << 20), offset <= size - count,
                  (try? file.seek(toOffset: offset)) != nil,
                  let data = try? file.read(upToCount: Int(count)), data.count == Int(count) else { return nil }
            return [UInt8](data)
        }

        // 结尾记录：固定 22 字节，后面最多再跟 64 KB 注释
        let tailStart = size - min(size, 22 + 65_535)
        guard let tail = read(tailStart, size - tailStart),
              let end = (0...(tail.count - 22)).last(where: { tail.number($0, 4) == 0x0605_4B50 }) else { return nil }
        var length = tail.number(end + 12, 4)
        var directoryEnd = tailStart + UInt64(end)
        if length == 0xFFFF_FFFF || tail.number(end + 10, 2) == 0xFFFF {
            // 超过 4 GB 或 65535 个文件的包，真正的数字在 ZIP64 结尾记录里
            guard end >= 20, tail.number(end - 20, 4) == 0x0706_4B50,
                  let record = read(tail.number(end - 12, 8), 56), record.number(0, 4) == 0x0606_4B50 else { return nil }
            length = record.number(40, 8)
            directoryEnd = tail.number(end - 12, 8)
        }
        guard length > 0 else { return }
        guard length <= directoryEnd, length <= 256 << 20 else { return nil }

        // 只保留当前块。一个条目头和最长的文件名共 46 + 65535 字节，
        // 跨块时从该条目起点重读一次，额外字段和注释直接跳过。
        let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        var hasInvalidUTF8 = false
        var allGBK = true
        var offset = directoryEnd - length
        scan: while offset + 46 <= directoryEnd {
            let count = min(128 << 10, directoryEnd - offset)
            let block = autoreleasepool { read(offset, count) }
            guard let block else { return nil }
            var position = 0
            while position + 46 <= block.count {
                guard block.number(position, 4) == 0x0201_4B50 else { break scan }
                let nameStart = position + 46
                let nameEnd = nameStart + Int(block.number(position + 28, 2))
                if nameEnd > block.count {
                    if offset + count == directoryEnd { break scan }
                    break
                }
                let flags = block.number(position + 8, 2)
                if flags & 0x0001 != 0 { isEncrypted = true }
                if allGBK, flags & 0x0800 == 0 {
                    let name = block[nameStart..<nameEnd]
                    if name.contains(where: { $0 >= 0x80 }) {
                        autoreleasepool {
                            if !hasInvalidUTF8 { hasInvalidUTF8 = String(bytes: name, encoding: .utf8) == nil }
                            allGBK = String(bytes: name, encoding: gb18030) != nil
                        }
                    }
                }
                position = nameEnd + Int(block.number(position + 30, 2) + block.number(position + 32, 2))
            }
            offset += UInt64(position)
        }
        usesGBK = hasInvalidUTF8 && allGBK
    }
}

private extension Array where Element == UInt8 {
    /// 从 offset 开始的小端整数
    func number(_ offset: Int, _ count: Int) -> UInt64 {
        self[offset..<(offset + count)].reversed().reduce(0) { $0 << 8 | UInt64($1) }
    }
}
