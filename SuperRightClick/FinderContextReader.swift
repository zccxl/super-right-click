import AppKit

/// 访达选中项与当前目录读取器：预编译 AppleScript、后台串行执行，不阻塞主线程。
/// 读取失败会说明原因，绝不把失败误判成「空白处」。
final class FinderContextReader {
    static let shared = FinderContextReader()

    struct Result {
        var selection: [URL]
        var folder: URL?
        /// 固定为 nil。大小要逐项访问磁盘，由 totalBytes(of:) 在选区显示之后另算。
        var totalBytes: Int64?
        /// 没读到时为 true，原因见 failure
        var timedOut: Bool
        var failure: FinderReadFailure? = nil

        static func failed(_ reason: FinderReadFailure) -> Result {
            Result(selection: [], folder: nil, totalBytes: nil, timedOut: true, failure: reason)
        }
    }

    enum Reply {
        case items(NSAppleEventDescriptor)
        /// AppleScript 错误号
        case error(Int)
    }

    /// 返回 {选中项数, 选中项列表, 当前目录}。直接传回别名列表，不拼成文字，
    /// 所以文件名里有任何字符都不会拆错。正常情况只向访达发两次请求。
    static let source = """
        property startTime : missing value

        on isLate()
            return ((current date) - startTime) > 4
        end isLate

        on run
            set startTime to current date
            set folderItem to missing value
            with timeout of 4 seconds
                tell application "Finder"
                    try
                        set picked to selection as alias list
                    on error message number code
                        if code is in {-600, -609, -1712, -1743, -1744} then error message number code
                        set picked to {}
                        repeat with anItem in (get selection)
                            if my isLate() then error number -1712
                            set end of picked to (anItem as alias)
                        end repeat
                    end try
                end tell
            end timeout
            with timeout of 2 seconds
                tell application "Finder"
                    try
                        set folderItem to insertion location as alias
                    on error message number code
                        if code is -1712 then error message number code
                        try
                            set folderItem to (container of window 1) as alias
                        on error message number code
                            if code is -1712 then error message number code
                        end try
                    end try
                end tell
            end timeout
            return {count of picked, picked, folderItem}
        end run
        """

    private let queue = DispatchQueue(label: "com.zxl.superrightclick.finder-context", qos: .userInitiated)
    private let fetch: (() -> Reply)?
    private let lock = NSLock()
    private var current: Request?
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

    /// 测试传入 fetch 模拟访达的回复和延迟
    init(fetch: (() -> Reply)? = nil) {
        self.fetch = fetch
    }

    /// 首次登记热键时只编译。用户打开面板后再请求自动化权限并读取选区。
    func warmUp() {
        queue.async { [weak self] in
            _ = self?.script
        }
    }

    /// 异步读取，在主线程回调，至多一次。被新请求取代或已取消的读取不再回调。
    /// - Parameters:
    ///   - timeoutMs: 提示阈值，超过后仍继续等待，只在日志里记下耗时
    ///   - limitMs: 最长等待，超过后以 .timedOut 结束，迟到的结果会被丢弃
    func read(timeoutMs: Int = 150, limitMs: Int = 5000, completion: @escaping (Result) -> Void) {
        let request = Request(completion: completion)
        replaceCurrent(with: request)
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + .milliseconds(max(1, limitMs))) {
            request.finish(.failed(.timedOut))
        }
        queue.async { [weak self] in
            guard let self, !request.isFinished else { return }
            let started = DispatchTime.now().uptimeNanoseconds
            let reply = self.fetch?() ?? self.runScript()
            let elapsed = Int((DispatchTime.now().uptimeNanoseconds - started) / 1_000_000)
            if elapsed > timeoutMs { AppLog.write(L10n.text("读取访达选中项用了 %@ 毫秒", elapsed)) }
            guard !request.isFinished else { return }
            request.finish(Self.result(from: reply))
        }
    }

    /// 面板关闭后不再需要结果
    func cancel() {
        replaceCurrent(with: nil)
    }

    private func replaceCurrent(with request: Request?) {
        lock.lock()
        let old = current
        current = request
        lock.unlock()
        old?.abandon()
    }

    /// 只读顶层元数据，不递归深扫大文件夹。所在的 Task 取消后返回 nil。
    static func totalBytes(of urls: [URL]) -> Int64? {
        var total: Int64 = 0
        for url in urls {
            if Task.isCancelled { return nil }
            total += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
        return total
    }

    // MARK: - AppleScript

    private func runScript() -> Reply {
        guard let script else { return .error(0) }
        var error: NSDictionary?
        let reply = script.executeAndReturnError(&error)
        guard let error else { return .items(reply) }
        let code = error[NSAppleScript.errorNumber] as? Int ?? 0
        AppLog.write(L10n.text("读取访达上下文失败（%@）", code))
        return .error(code)
    }

    static func result(from reply: Reply) -> Result {
        switch reply {
        case .error(-1743), .error(-1744): return .failed(.permissionDenied)
        case .error(-1712): return .failed(.timedOut)
        case .error: return .failed(.unreadable)
        case .items(let list): return parse(list)
        }
    }

    /// 数量对不上，或有一项不是本机绝对路径，就整体作废，不拿残缺的选区去执行。
    private static func parse(_ reply: NSAppleEventDescriptor) -> Result {
        guard reply.numberOfItems == 3, let count = reply.atIndex(1)?.int32Value,
              let items = reply.atIndex(2), items.descriptorType == typeAEList,
              items.numberOfItems == Int(count) else { return .failed(.unreadable) }
        var selection: [URL] = []
        selection.reserveCapacity(items.numberOfItems)
        for index in 0..<items.numberOfItems {
            guard let url = fileURL(items.atIndex(index + 1)) else { return .failed(.unreadable) }
            selection.append(url)
        }
        // 单选时面板要区分文件夹和 .app 这类看起来是一个文件的包。趁还在后台核实，写进 URL 里。
        if selection.count == 1, selection[0].hasDirectoryPath, !MenuContext.isFolder(selection[0]) {
            selection[0] = URL(fileURLWithPath: selection[0].path, isDirectory: false)
        }
        let desktop = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Desktop", isDirectory: true)
        return Result(selection: selection, folder: fileURL(reply.atIndex(3)) ?? desktop,
                      totalBytes: nil, timedOut: false)
    }

    private static func fileURL(_ item: NSAppleEventDescriptor?) -> URL? {
        guard let item, [typeAlias, typeFileURL, typeBookmarkData].contains(item.descriptorType),
              let url = item.fileURLValue, url.isFileURL, url.path.hasPrefix("/") else { return nil }
        return url
    }

    /// 保证只回调一次，且回调在主线程。
    private final class Request {
        private let lock = NSLock()
        private var completion: ((Result) -> Void)?

        init(completion: @escaping (Result) -> Void) {
            self.completion = completion
        }

        var isFinished: Bool {
            lock.lock()
            defer { lock.unlock() }
            return completion == nil
        }

        func finish(_ result: Result) {
            guard let completion = take() else { return }
            DispatchQueue.main.async { completion(result) }
        }

        func abandon() { _ = take() }

        private func take() -> ((Result) -> Void)? {
            lock.lock()
            defer { lock.unlock() }
            defer { completion = nil }
            return completion
        }
    }
}
