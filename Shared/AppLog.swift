import Foundation

/// 能直接打开看的日志：~/Library/Logs/SuperRightClick/超右.log
///
/// macOS 27 把 NSLog 的内容一律显示成 <private>，出了问题在「控制台」里查不到细节。
/// 扩展在沙盒里，它的日志在自己的容器中，路径规则相同。
enum AppLog {
    static var fileURL: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs/SuperRightClick/超右.log")
    }

    private static let maxBytes = 512 * 1024
    private static let queue = DispatchQueue(label: "com.zxl.superrightclick.log", qos: .utility)
    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    static func write(_ message: String) {
#if !CORE_TESTS
        let now = Date()
        queue.async {
            let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "\n", with: " ⏎ ")
            append(Data("\(formatter.string(from: now))  \(text)\n".utf8))
        }
#endif
    }

    // 系统错误可能携带路径、文件名及 AppleScript 输入，日志仅保留错误域和编号。
    static func write(_ operation: String, error: Error) {
        let code = error as NSError
        write(L10n.text("%@（%@ %@）", operation, code.domain, code.code))
    }

    /// 等前面的都写完（退出前用）
    static func flush() {
        queue.sync {}
    }

    private static func append(_ line: Data) {
        let url = fileURL
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int, size > maxBytes {
            let old = url.deletingLastPathComponent().appendingPathComponent("超右-较早.log")
            try? fm.removeItem(at: old)
            try? fm.moveItem(at: url, to: old)
        }
        // O_APPEND：设置界面和主程序各写各的，也不会互相覆盖
        let fd = open(url.path, O_WRONLY | O_CREAT | O_APPEND, 0o600)
        guard fd >= 0 else { return }
        defer { close(fd) }
        line.withUnsafeBytes { _ = Darwin.write(fd, $0.baseAddress, $0.count) }
    }
}
