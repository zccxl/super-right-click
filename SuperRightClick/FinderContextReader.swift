import AppKit

/// 访达选中项与当前目录读取器：预编译 AppleScript、启动预热、后台串行执行，
/// 带超时保护，绝不阻塞主线程，也不把超时误判成「空白处」。
final class FinderContextReader {
    static let shared = FinderContextReader()

    struct Result {
        var selection: [URL]
        var folder: URL?
        var totalBytes: Int64?
        var timedOut: Bool
    }

    private static let marker = "__SRC_FOLDER__"
    private static let separator = "\u{1E}"

    /// 一次拿到 selection 的 POSIX 路径列表 + insertion location；
    /// 无窗口时回退桌面。路径用 ASCII 30 分隔，避免文件名里的换行干扰。
    private static let source = """
        on run argv
            set selPaths to {}
            set folderPath to ""
            with timeout of 2 seconds
                tell application "Finder"
                    set sel to selection
                    repeat with anItem in sel
                        set end of selPaths to POSIX path of (anItem as alias)
                    end repeat
                    try
                        set folderPath to POSIX path of (insertion location as alias)
                    on error
                        try
                            set folderPath to POSIX path of (container of window 1 as alias)
                        on error
                            set folderPath to POSIX path of (path to desktop folder)
                        end try
                    end try
                end tell
            end timeout
            set AppleScript's text item delimiters to (ASCII character 30)
            set selText to selPaths as text
            set AppleScript's text item delimiters to ""
            return selText & (ASCII character 30) & "__SRC_FOLDER__" & folderPath
        end run
        """

    private let queue = DispatchQueue(label: "com.zxl.superrightclick.finder-context", qos: .userInitiated)
    // 仅在上面的串行队列中初始化和使用。
    private lazy var script: NSAppleScript? = {
        let compiled = NSAppleScript(source: Self.source)
        var error: NSDictionary?
        if compiled?.compileAndReturnError(&error) == false {
            AppLog.write(L10n.text("访达上下文脚本编译失败（%@）", error?[NSAppleScript.errorNumber] as? Int ?? 0))
            return nil
        }
        return compiled
    }()
    private let desktopURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Desktop", isDirectory: true)

    /// 启动时只编译。用户打开面板后再请求自动化权限并读取选区。
    func warmUp() {
        queue.async { [weak self] in
            _ = self?.script
        }
    }

    /// 异步读取；超过 `timeoutMs` 先回调 `timedOut: true`，之后返回的结果会被丢弃。
    func read(timeoutMs: Int = 150, completion: @escaping (Result) -> Void) {
        let request = Request(completion: completion)
        let timeout = max(1, timeoutMs)
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + .milliseconds(timeout)) {
            request.finish(Result(selection: [], folder: nil, totalBytes: nil, timedOut: true))
        }
        queue.async { [weak self] in
            guard let self, !request.isFinished else { return }
            let output = self.executeScript()
            guard !request.isFinished, let result = self.parse(output, request: request) else { return }
            request.finish(result)
        }
    }

    // MARK: - AppleScript

    private func executeScript() -> String? {
        guard let current = script else { return nil }

        var error: NSDictionary?
        let result = current.executeAndReturnError(&error)
        if let error {
            AppLog.write(L10n.text("读取访达上下文失败（%@）", error[NSAppleScript.errorNumber] as? Int ?? 0))
            return nil
        }
        return result.stringValue
    }

    private func parse(_ output: String?, request: Request) -> Result? {
        guard let output else {
            // 脚本失败也不能当成空白处，让 UI 提示重试。
            return Result(selection: [], folder: desktopURL, totalBytes: nil, timedOut: true)
        }
        var selection: [URL] = []
        var folder: URL?
        for part in output.components(separatedBy: Self.separator) {
            guard !request.isFinished else { return nil }
            if part.hasPrefix(Self.marker) {
                let path = String(part.dropFirst(Self.marker.count))
                if !path.isEmpty {
                    folder = URL(fileURLWithPath: path, isDirectory: true)
                }
            } else if !part.isEmpty {
                selection.append(URL(fileURLWithPath: part))
            }
        }
        let resolvedFolder = folder ?? desktopURL
        var totalBytes: Int64 = 0
        for url in selection {
            guard !request.isFinished else { return nil }
            totalBytes += topLevelSize(of: url)
        }
        return Result(selection: selection, folder: resolvedFolder,
                      totalBytes: selection.isEmpty ? nil : totalBytes, timedOut: false)
    }

    /// 只读顶层元数据，不递归深扫大文件夹。
    private func topLevelSize(of url: URL) -> Int64 {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey]) else {
            return 0
        }
        return Int64(values.fileSize ?? 0)
    }

    /// 保证超时与真实结果只回调一次，且回调在主线程。
    private final class Request {
        private let lock = NSLock()
        private var finished = false
        private let completion: (Result) -> Void

        init(completion: @escaping (Result) -> Void) {
            self.completion = completion
        }

        var isFinished: Bool {
            lock.lock()
            defer { lock.unlock() }
            return finished
        }

        func finish(_ result: Result) {
            lock.lock()
            if finished {
                lock.unlock()
                return
            }
            finished = true
            lock.unlock()
            DispatchQueue.main.async { self.completion(result) }
        }
    }
}
