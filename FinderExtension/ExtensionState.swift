import AppKit

/// 扩展这一侧的状态：配置和剪切板从主程序取，用户点了什么交给主程序做。
/// 沙盒里读不到共享文件，也收不到主程序的通知，一切都走本地通道。
final class ExtensionState {
    static let shared = ExtensionState()

    private(set) var config: AppConfig
    private(set) var cut: CutSummary?
    private(set) var canDeleteForever = false
    private var selectionID: String?
    private(set) var undoTitle: String?
    private(set) var undoID: String?

    private static let lastConfigKey = "lastConfig"
    private var missingFolderPaths = Set<String>()
    private var checkingFolders = false

    var menuFolders: [FolderItem] {
        config.orderedFoldersForQuickAccess(includeMissing: true)
            .filter { !missingFolderPaths.contains($0.path) }
    }

    private init() {
        // 主程序还没启动时（例如刚开机）先用上次的设置，而不是默认设置
        let last = UserDefaults.standard.data(forKey: Self.lastConfigKey)
        config = last.flatMap { try? JSONDecoder().decode(AppConfig.self, from: $0) } ?? ConfigStore.makeDefault()
    }

    func start() {
        DispatchQueue.main.async { self.refresh() }
    }

    /// 同步失败可沿用配置。剪切和撤销只展示本次核实过的状态。
    func refresh(selection: [URL] = [], folder: URL? = nil, id: String? = nil) {
        defer { checkFoldersInBackground() }
        let large = selection.count > 64
        if large, let id {
            delivery.async {
                let prepare = ChannelRequest(op: .prepareSelection, paths: selection.map(\.path),
                                             selectionID: id, folder: folder?.path)
                _ = self.request(prepare, timeoutMs: 3000)
            }
        }
        let sync = ChannelRequest(op: .sync, paths: large ? nil : selection.map(\.path),
                                  selectionID: large ? nil : id, folder: folder?.path)
        cut = nil
        undoID = nil
        undoTitle = nil
        canDeleteForever = false
        guard let response = request(sync, timeoutMs: 40) else { return }
        undoID = response.undoID
        undoTitle = undoID == nil ? nil : response.undoTitle
        cut = response.cutSummary
        canDeleteForever = response.canDeleteForever ?? (large && !selection.contains(where: \.hasDirectoryPath))
        guard let latest = response.config, latest != config else { return }
        config = latest
        UserDefaults.standard.set(try? JSONEncoder().encode(latest), forKey: Self.lastConfigKey)
    }

    // 离线挂载点可能阻塞文件查询。菜单沿用上次探测结果，实际操作仍由主程序核实目标。
    private func checkFoldersInBackground() {
        guard !checkingFolders else { return }
        let folders = config.folders.filter(\.isEnabled)
        checkingFolders = true
        DispatchQueue.global(qos: .utility).async {
            let missing = Set(folders.filter(\.isMissing).map(\.path))
            DispatchQueue.main.async {
                self.missingFolderPaths = missing
                self.checkingFolders = false
            }
        }
    }

    // MARK: - 菜单项对应的动作

    /// 菜单项只能带回一个数字，动作存在这里，点了再凭数字取
    private var actions = MenuActionStore()

    func beginMenu(selectionID: String?) {
        self.selectionID = selectionID
        actions.beginMenu()
    }

    func registerAction(_ info: ActionInfo) -> Int {
        var action = info
        action.selectionID = selectionID
        return actions.register(action)
    }

    func runAction(tag: Int) {
        guard let action = actions.take(tag) else {
            AppLog.write(L10n.text("点了菜单，但找不到对应的动作（%@）", tag))
            NSSound.beep()
            return
        }
        // 大批量选区的路径转换和消息传送都在同一后台队列，按点击顺序执行。
        delivery.async {
            let request = ChannelRequest(op: .action, id: UUID().uuidString, kind: action.kind,
                                         payload: action.payload, paths: action.urls.map(\.path),
                                         selectionID: action.selectionID)
            self.deliver(request)
        }
    }

    // MARK: - 送达

    private let delivery = DispatchQueue(label: "com.zxl.superrightclick.delivery", qos: .userInitiated)
    private static let mainAppID = "com.zxl.superrightclick"

    /// 一次没送到就重发。编号不变，所以主程序再忙也只会执行一次
    private func deliver(_ message: ChannelRequest) {
        let deadline = Date().addingTimeInterval(15)
        var didLaunch = false
        repeat {
            if request(message, timeoutMs: 1500) != nil { return }
            // 主程序没在运行就把它拉起来；在运行只是一时没回应，那就只重发：
            // 对着正在运行的 App 再「打开」一次，会弹出设置窗口
            if !didLaunch, NSRunningApplication.runningApplications(withBundleIdentifier: Self.mainAppID).isEmpty {
                launchMainApp()
                didLaunch = true
            }
            Thread.sleep(forTimeInterval: 0.15)
        } while Date() < deadline
        AppLog.write(L10n.text("动作没能送到主程序：%@", message.kind?.rawValue ?? ""))
        NSSound.beep()
    }

    private func launchMainApp() {
        AppLog.write(L10n.text("主程序没有运行，正在启动"))
        // 扩展就装在主程序里面：超右.app/Contents/PlugIns/FinderExtension.appex
        let app = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        NSWorkspace.shared.openApplication(at: app, configuration: configuration) { _, error in
            if let error { AppLog.write(L10n.text("主程序启动失败"), error: error) }
        }
    }

    // MARK: - 通道

    private let portLock = NSLock()
    private var port: UInt16?

    private func request(_ message: ChannelRequest, timeoutMs: Int) -> ChannelResponse? {
        guard let payload = try? JSONEncoder().encode(message) else { return nil }
        portLock.lock()
        var known = port
        portLock.unlock()
        var response: ChannelResponse?
        _ = LocalChannel.request(payload, knownPort: &known, timeoutMs: timeoutMs) { data in
            response = try? JSONDecoder().decode(ChannelResponse.self, from: data)
            return response?.op == message.op
        }
        portLock.lock()
        port = known
        portLock.unlock()
        return known == nil ? nil : response
    }
}
