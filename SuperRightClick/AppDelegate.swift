import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    // 设置界面与批量改名台同在独立 SettingsUI.framework 中，按需 dlopen 加载，
    // SwiftUI/Combine 等框架不随主 App 启动而载入（守住 ~20 MB 常驻内存）
    private var settingsWindow: NSWindow?
    private var batchRenameWindow: NSWindow?
    private var settingsFrameworkHandle: UnsafeMutableRawPointer?
    private var terminateSignal: DispatchSourceSignal?
    private var configObserver: NSObjectProtocol?
    @MainActor private lazy var updates = UpdateController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        ConfigStore.onTrouble = { message in
            DispatchQueue.main.async {
                HUD.shared.show(Notice(kind: .failure, title: L10n.text("设置文件出过问题"), detail: message))
            }
        }
        // 要在通道启动之前判断：扩展一连上来就会读取配置，顺手把默认配置建出来
        let firstLaunch = !FileManager.default.fileExists(atPath: ConfigStore.configURL.path)
        let config = ConfigStore.load()
        L10n.apply(config.language)
        HUD.feedback = config.operationFeedback

        ActionServer.shared.onOpenBatchRename = { [weak self] urls in
            self?.showBatchRename(urls: urls)
        }
        ActionServer.shared.onOpenSettings = { [weak self] pane in
            self?.showSettings(pane: pane)
        }
        ActionServer.shared.start()

        installMainMenu()
        StatusBarController.shared.install(
            onOpenQuickPanel: { QuickPanelController.shared.showFromMenuBar() },
            onOpenSettings: { [weak self] pane in self?.showSettings(pane: pane) },
            onQuit: { NSApp.terminate(nil) }
        )
        updates.start()
        HotKeyCenter.shared.start {
            QuickPanelController.shared.toggleFromHotKey()
        }
        configObserver = NotificationCenter.default.addObserver(
            forName: .srcConfigDidChange, object: nil, queue: .main
        ) { [weak self] note in
            if let raw = note.userInfo?["operationFeedback"] as? String,
               let feedback = OperationFeedback(rawValue: raw) {
                HUD.feedback = feedback
            }
            if let raw = note.userInfo?["language"] as? String,
               let language = AppLanguage(rawValue: raw), L10n.apply(language) {
                self?.installMainMenu()
                self?.settingsWindow?.title = L10n.text("超右设置")
                self?.batchRenameWindow?.title = L10n.text("批量改名")
            }
            HotKeyCenter.shared.reloadFromConfig()
            ActionServer.shared.refreshMenuFolders()
            StatusBarController.shared.refreshIcon()
        }

        quitGracefullyOnTerminate()

        if firstLaunch {
            showSettings(pane: "welcome")
        }

        // 自测：--selftest 启动参数在桌面新建一个文件，验证执行链路
        if ProcessInfo.processInfo.arguments.contains("--selftest") {
            let desktop = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Desktop", isDirectory: true)
            ActionServer.shared.perform(ActionInfo(kind: .newFile, payload: "tpl.txt", urls: [desktop]))
        }
    }

    /// App 已在运行时再次启动（Spotlight/Launchpad/Finder 双击）→ 唤出设置窗口
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings(pane: nil)
        return true
    }

    // MARK: - 退出

    /// 正在复制、解压、转换时不能直接退出，等做完
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        ActionServer.shared.waitUntilIdle { sender.reply(toApplicationShouldTerminate: true) }
            ? .terminateLater : .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        updates.stop()
        HotKeyCenter.shared.stop()
        StatusBarController.shared.remove()
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        AppLog.write(L10n.text("超右已退出"))
        AppLog.flush()
    }

    /// 安装脚本用 killall 结束超右时，也走正常退出的流程
    private func quitGracefullyOnTerminate() {
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler {
            // 从运行循环里退出，而不是占着主队列等
            RunLoop.main.perform(inModes: [.common]) { NSApp.terminate(nil) }
        }
        source.resume()
        terminateSignal = source
    }

    // MARK: - 按需加载 SettingsUI.framework

    private func openSettingsFramework() -> UnsafeMutableRawPointer? {
        if let handle = settingsFrameworkHandle { return handle }
        let framework = Bundle.main.privateFrameworksURL?.appendingPathComponent("SettingsUI.framework/SettingsUI")
        guard let handle = dlopen(framework?.path, RTLD_NOW) else {
            AppLog.write(L10n.text("设置界面加载失败，请检查 SettingsUI.framework"))
            return nil
        }
        settingsFrameworkHandle = handle
        return handle
    }

    private func loadSettingsWindow(pane: String?) -> NSWindow? {
        guard let handle = openSettingsFramework() else { return nil }
        if let pane, let symbol = dlsym(handle, "src_createSettingsWindowForPane") {
            typealias CreatePaneFn = @convention(c) (UnsafePointer<CChar>) -> UnsafeMutableRawPointer
            let create = unsafeBitCast(symbol, to: CreatePaneFn.self)
            return pane.withCString { Unmanaged<NSWindow>.fromOpaque(create($0)).takeRetainedValue() }
        }
        guard let symbol = dlsym(handle, "src_createSettingsWindow") else {
            AppLog.write(L10n.text("设置界面符号缺失：%@", String(cString: dlerror())))
            return nil
        }
        typealias CreateFn = @convention(c) () -> UnsafeMutableRawPointer
        let create = unsafeBitCast(symbol, to: CreateFn.self)
        return Unmanaged<NSWindow>.fromOpaque(create()).takeRetainedValue()
    }

    private func loadBatchRenameWindow(urls: [URL]) -> NSWindow? {
        guard let handle = openSettingsFramework(),
              let symbol = dlsym(handle, "src_createBatchRenameWindow"),
              let data = try? JSONEncoder().encode(urls.map(\.path)),
              let json = String(data: data, encoding: .utf8) else {
            AppLog.write(L10n.text("批量改名界面加载失败"))
            return nil
        }
        typealias CreateFn = @convention(c) (UnsafePointer<CChar>) -> UnsafeMutableRawPointer
        let create = unsafeBitCast(symbol, to: CreateFn.self)
        return json.withCString { Unmanaged<NSWindow>.fromOpaque(create($0)).takeRetainedValue() }
    }

    @objc private func showSettingsAction() {
        showSettings(pane: nil)
    }

    func showSettings(pane: String? = nil) {
        if settingsWindow == nil {
            guard let window = loadSettingsWindow(pane: pane) else {
                HUD.shared.show(Notice(kind: .failure, title: L10n.text("设置打不开"), detail: L10n.text("超右的文件不完整，请重新安装一次")))
                return
            }
            window.delegate = self
            settingsWindow = window
        } else if let pane {
            NotificationCenter.default.post(name: .srcSelectSettingsPane, object: nil, userInfo: ["pane": pane])
        }
        settingsWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func showBatchRename(urls: [URL]) {
        guard !urls.isEmpty else {
            HUD.shared.show(Notice(kind: .attention, title: L10n.text("请先选中要改名的文件")))
            return
        }
        batchRenameWindow?.close()
        guard let window = loadBatchRenameWindow(urls: urls) else {
            HUD.shared.show(Notice(kind: .failure, title: L10n.text("批量改名打不开"), detail: L10n.text("超右的文件不完整，请重新安装一次")))
            return
        }
        window.delegate = self
        batchRenameWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window === settingsWindow {
            // 释放整个 SwiftUI 视图树，内存回落到冷启动水位
            settingsWindow = nil
        } else if window === batchRenameWindow {
            batchRenameWindow = nil
        }
    }

    // MARK: - 主菜单

    /// 菜单栏图标类 App 没有可见的主菜单，但没有它，设置/改名窗口里 ⌘V、⌘A、⌘W 这些快捷键都不起作用
    private func installMainMenu() {
        let main = NSMenu()
        func add(_ title: String, _ items: [NSMenuItem]) {
            let menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            holder.submenu = menu
            main.addItem(holder)
        }
        func item(_ title: String, _ action: Selector, _ key: String) -> NSMenuItem {
            NSMenuItem(title: title, action: action, keyEquivalent: key)
        }
        let settings = item(L10n.text("设置…"), #selector(showSettingsAction), ",")
        settings.target = self
        add(L10n.text("超右"), [settings])
        add(L10n.text("编辑"), [
            item(L10n.text("撤销"), Selector(("undo:")), "z"),
            item(L10n.text("重做"), Selector(("redo:")), "Z"),
            .separator(),
            item(L10n.text("剪切"), #selector(NSText.cut(_:)), "x"),
            item(L10n.text("拷贝"), #selector(NSText.copy(_:)), "c"),
            item(L10n.text("粘贴"), #selector(NSText.paste(_:)), "v"),
            item(L10n.text("全选"), #selector(NSText.selectAll(_:)), "a"),
        ])
        add(L10n.text("窗口"), [
            item(L10n.text("最小化"), #selector(NSWindow.performMiniaturize(_:)), "m"),
            item(L10n.text("关闭"), #selector(NSWindow.performClose(_:)), "w"),
        ])
        NSApp.mainMenu = main
    }
}
