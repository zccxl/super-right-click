import AppKit
import Carbon

/// 全局热键中心：只在访达前台时登记 Carbon `RegisterEventHotKey`。
///
/// - 免辅助功能权限、不监听日常按键、空闲 0 CPU；
/// - 其他 App 切到前台立即注销，完全不干扰其他软件；
/// - 忽略长按重复事件，并对 80ms 内的重复触发做防抖。
final class HotKeyCenter {
    static let shared = HotKeyCenter()

    private static let signature = OSType(0x53524333) // "SRC3"

    private var onTrigger: (() -> Void)?
    private var eventHandlerRef: EventHandlerRef?
    private var hotKeyRef: EventHotKeyRef?
    private var registeredSpec: HotKeySpec?
    private var activationObserver: NSObjectProtocol?
    private var finderIsActive = false
    private var started = false
    private var didWarmUpFinder = false

    private let stateLock = NSLock()
    private var lastTriggerTime: TimeInterval = 0
    private var lastEventTime: TimeInterval = 0
    private var keyIsDown = false
    private var keyUpTimer: DispatchSourceTimer?
    private let monitorQueue = DispatchQueue(label: "com.zxl.superrightclick.hotkey-monitor", qos: .utility)

    private static let hotKeyCallback: EventHandlerUPP = { _, event, userData in
        guard let userData else { return noErr }
        let center = Unmanaged<HotKeyCenter>.fromOpaque(userData).takeUnretainedValue()
        center.handleHotKeyEvent(event)
        return noErr
    }

    func start(onTrigger: @escaping () -> Void) {
        self.onTrigger = onTrigger
        guard !started else {
            registerIfNeeded()
            return
        }
        started = true
        installEventHandler()
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            self?.handleActivation(notification)
        }
        finderIsActive = FinderBridge.isFinderActive
        registerIfNeeded()
    }

    /// 响应 `.srcConfigDidChange`：读取最新热键与开关并立即重登。
    func reloadFromConfig() {
        registerIfNeeded()
    }

    func stop() {
        unregister()
        if let activationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(activationObserver)
            self.activationObserver = nil
        }
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
            self.eventHandlerRef = nil
        }
        stateLock.lock()
        keyUpTimer?.cancel()
        keyUpTimer = nil
        keyIsDown = false
        stateLock.unlock()
        started = false
    }

    /// 供面板查询刚刚是不是刚由热键打开（防 ⌥R 后松 Option 慢连带按 R 误关面板）
    func wasTriggeredRecently(within seconds: TimeInterval = 0.25) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return ProcessInfo.processInfo.systemUptime - lastTriggerTime < seconds
    }

    func markTriggered() {
        stateLock.lock()
        lastTriggerTime = ProcessInfo.processInfo.systemUptime
        stateLock.unlock()
    }

    // MARK: - 登记 / 注销

    private func installEventHandler() {
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                      eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), Self.hotKeyCallback, 1, &eventType,
                                         Unmanaged.passUnretained(self).toOpaque(), &eventHandlerRef)
        if status != noErr {
            AppLog.write(L10n.text("安装全局热键事件处理器失败（%@）", status))
        }
    }

    private func handleActivation(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
            return
        }
        finderIsActive = app.bundleIdentifier == "com.apple.finder"
        registerIfNeeded()
    }

    private func registerIfNeeded() {
        // 每次切换前台应用都会收到通知，只有进入访达时才需要读取快捷键配置。
        guard finderIsActive else {
            unregister()
            return
        }
        let config = ConfigStore.load()
        guard config.quickPanelEnabled else {
            unregister()
            return
        }
        register(spec: config.quickPanelHotKey)
    }

    private func register(spec: HotKeySpec) {
        if hotKeyRef != nil, registeredSpec == spec { return }
        unregister()
        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: Self.signature, id: 1)
        let status = RegisterEventHotKey(UInt32(spec.keyCode), UInt32(spec.modifiers), id,
                                         GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else {
            AppLog.write(L10n.text("快捷键 %@ 登记失败（%@）", spec.displayString, status))
            return
        }
        hotKeyRef = ref
        registeredSpec = spec
        // 只在首次启用访达快捷键时加载 AppleScript，右键菜单本身无需该运行时。
        if !didWarmUpFinder {
            didWarmUpFinder = true
            FinderContextReader.shared.warmUp()
        }
    }

    private func unregister() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        registeredSpec = nil
    }

    // MARK: - 触发与防误触

    private func handleHotKeyEvent(_ event: EventRef?) {
        let now = ProcessInfo.processInfo.systemUptime
        stateLock.lock()
        let tooSoon = now - lastEventTime < 0.08
        let alreadyDown = keyIsDown
        if tooSoon || alreadyDown {
            stateLock.unlock()
            return
        }
        lastEventTime = now
        lastTriggerTime = now
        keyIsDown = true
        let keyCode = registeredSpec?.keyCode
        stateLock.unlock()

        startKeyUpMonitor(keyCode: keyCode)
        DispatchQueue.main.async { [weak self] in self?.onTrigger?() }
    }

    /// Carbon 热键没有 repeat 标志：按下后轮询按键是否仍被按住，
    /// 按住期间忽略后续事件；松开后立即恢复，空闲时不运行任何定时器。
    private func startKeyUpMonitor(keyCode: UInt32?) {
        guard let keyCode else {
            clearKeyDown()
            return
        }
        let code = CGKeyCode(keyCode)
        if !CGEventSource.keyState(.combinedSessionState, key: code) {
            clearKeyDown()
            return
        }
        stateLock.lock()
        keyUpTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: monitorQueue)
        timer.schedule(deadline: .now() + .milliseconds(30), repeating: .milliseconds(30))
        var ticks = 0
        timer.setEventHandler { [weak self] in
            ticks += 1
            if ticks > 200 || !CGEventSource.keyState(.combinedSessionState, key: code) {
                self?.clearKeyDown()
            }
        }
        keyUpTimer = timer
        timer.resume()
        stateLock.unlock()
    }

    private func clearKeyDown() {
        stateLock.lock()
        keyIsDown = false
        keyUpTimer?.cancel()
        keyUpTimer = nil
        stateLock.unlock()
    }
}
