import FinderSync
import ServiceManagement
import SwiftUI

/// 「通用」：快捷键录制、运行与权限设置、配置恢复与关于信息
struct GeneralPane: View {
    @ObservedObject var model: ConfigModel
    var showGuide = false
    @State private var status = Status()
    @State private var isRecordingHotKey = false
    @State private var recordMonitor: Any?
    @State private var checking = false
    @State private var availableVersion: String?
    @AppStorage(UpdatePreferences.automatic) private var automaticUpdates = false

    struct Status: Equatable {
        var extensionEnabled = FIFinderSyncController.isExtensionEnabled
        var accessibility = AccessibilityPermission.isTrusted
        var loginItem = SMAppService.mainApp.status
        var footprint = Status.measureFootprint()
    }

    var body: some View {
        ScrollView {
            if showGuide {
                guide
            } else {
                preferences
            }
        }
        .onAppear { refreshStatus() }
        .onDisappear { stopRecording() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshStatus()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            refreshStatus()
        }
    }

    private var guide: some View {
        VStack(alignment: .leading, spacing: 16) {
            PrismPageHeader(title: L10n.text("欢迎使用超右"),
                            subtitle: L10n.text("超右在菜单栏运行。关闭设置后，仍可在访达中使用它。"))
            PrismGroup(title: L10n.text("在访达里点右键"),
                       footer: L10n.text("在系统设置中找到访达扩展并打开「超右」，然后回到这里查看状态。")) {
                extensionRow
            }
            PrismGroup(title: L10n.text("试试快捷面板")) {
                HStack(spacing: 12) {
                    Image(systemName: "keyboard")
                        .foregroundStyle(PrismUI.blue)
                    RowLabel(title: L10n.text("选中文件，按 %@ 打开面板", model.config.quickPanelHotKey.displayString),
                             detail: L10n.text("按 Q 选择路径格式，按空格搜索，按 Esc 退出。"))
                    Spacer()
                    BareSwitch(label: L10n.text("启用快捷面板快捷键"), isOn: $model.config.quickPanelEnabled)
                }
                .frame(minHeight: 58)
                Divider().overlay(PrismUI.line)
                automationRow
            }
            PrismGroup(footer: L10n.text("辅助功能和完整磁盘访问权限均为可选，可在「通用」中按需开启。")) {
                loginRow
            }
            HStack {
                Spacer()
                Button(L10n.text("打开访达")) {
                    NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
        }
        .padding(24)
    }

    private var extensionRow: some View {
        CheckRow(
            isOK: status.extensionEnabled,
            title: L10n.text("访达扩展"),
            detail: status.extensionEnabled ? L10n.text("已启用，可在访达里使用右键菜单") : L10n.text("启用后，右键菜单里才会出现超右")
        ) {
            Button(status.extensionEnabled ? L10n.text("管理…") : L10n.text("去启用…")) {
                FIFinderSyncController.showExtensionManagementInterface()
            }
            .controlSize(.small)
        }
    }

    private var automationRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "hand.raised")
                .foregroundStyle(PrismUI.muted)
            RowLabel(title: L10n.text("自动化"),
                     detail: L10n.text("首次打开面板时，允许超右控制访达以读取选中项。若曾拒绝，可在这里更改。"),
                     detailLines: 3)
            Spacer(minLength: 12)
            Button(L10n.text("管理…")) { SystemSettings.open(.automation) }
                .controlSize(.small)
        }
        .frame(minHeight: 62)
    }

    private var loginRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "power")
                .foregroundStyle(PrismUI.muted)
            RowLabel(title: L10n.text("开机时自动启动"), detail: loginDetail)
            Spacer(minLength: 12)
            if status.loginItem == .requiresApproval {
                Button(L10n.text("去允许…")) { SMAppService.openSystemSettingsLoginItems() }
                    .controlSize(.small)
            }
            BareSwitch(label: L10n.text("开机时自动启动"), isOn: startsAtLogin)
        }
        .frame(minHeight: 50)
    }

    private var preferences: some View {
        VStack(alignment: .leading, spacing: 14) {
            PrismPageHeader(title: L10n.text("通用"))

            // 配置副本提醒（即使当前无告警，如目录中存在损坏副本也提供查看入口）
            if model.warning == nil, let backup = model.damagedBackupURL {
                HStack(spacing: 10) {
                    Image(systemName: "doc.badge.clock")
                        .foregroundStyle(PrismUI.warn)
                    Text(L10n.text("之前检测到配置文件损坏，已保留原文件副本。"))
                        .font(.system(size: 12))
                        .foregroundStyle(PrismUI.ink)
                    Spacer()
                    Button(L10n.text("查看副本")) {
                        NSWorkspace.shared.activateFileViewerSelecting([backup])
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 12, weight: .medium))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(Color.orange.opacity(0.11), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.orange.opacity(0.32), lineWidth: 1)
                }
            }

            PrismGroup {
                HStack(spacing: 10) {
                    RowLabel(title: L10n.text("界面语言"), detail: L10n.text("同时用于访达右键菜单"))
                    Spacer()
                    Picker(L10n.text("界面语言"), selection: $model.config.language) {
                        Text(L10n.text("跟随系统")).tag(AppLanguage.system)
                        Text("简体中文").tag(AppLanguage.simplifiedChinese)
                        Text("English").tag(AppLanguage.english)
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                .frame(minHeight: 48)

                Divider().overlay(PrismUI.line)

                HStack(spacing: 10) {
                    RowLabel(title: L10n.text("操作提示"), detail: L10n.text("控制鼠标旁的提示浮窗"))
                    Spacer()
                    Picker(L10n.text("操作提示"), selection: $model.config.operationFeedback) {
                        Text(L10n.text("全部显示")).tag(OperationFeedback.all)
                        Text(L10n.text("仅显示异常")).tag(OperationFeedback.issuesOnly)
                        Text(L10n.text("全部关闭")).tag(OperationFeedback.off)
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                .frame(minHeight: 48)

                Divider().overlay(PrismUI.line)

                HStack(spacing: 10) {
                    RowLabel(title: L10n.text("快捷面板"), detail: L10n.text("只在访达里有效，不占用其他 App 的快捷键"))
                    Spacer()
                    Text(isRecordingHotKey ? L10n.text("按下快捷键…") : model.config.quickPanelHotKey.displayString)
                        .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(isRecordingHotKey ? PrismUI.blue : PrismUI.ink)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(PrismUI.shadeBg, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(isRecordingHotKey ? PrismUI.focus : PrismUI.line, lineWidth: 1)
                        }
                    Button(isRecordingHotKey ? L10n.text("取消") : L10n.text("修改快捷键")) {
                        if isRecordingHotKey { stopRecording() } else { startRecording() }
                    }
                    .controlSize(.small)
                    if model.config.quickPanelHotKey != .defaultQuickPanel && !isRecordingHotKey {
                        Button(L10n.text("恢复默认")) {
                            model.config.quickPanelHotKey = .defaultQuickPanel
                        }
                        .controlSize(.small)
                    }
                    BareSwitch(label: L10n.text("启用快捷面板快捷键"), isOn: $model.config.quickPanelEnabled)
                }
                .frame(minHeight: 48)
            }

            updates

            // 运行与权限
            PrismGroup(title: L10n.text("运行与权限")) {
                extensionRow
                Divider().overlay(PrismUI.line)
                loginRow
                Divider().overlay(PrismUI.line)
                automationRow
                Divider().overlay(PrismUI.line)
                HStack(spacing: 10) {
                    Image(systemName: "info.circle.fill")
                        .font(.system(size: 17))
                        .foregroundStyle(PrismUI.muted)
                    RowLabel(title: L10n.text("完整磁盘访问权限（可选）"),
                             detail: L10n.text("仅在处理受保护的文件或从废纸篓恢复受阻时按需开启"))
                    Spacer(minLength: 12)
                    Button(L10n.text("管理…")) { SystemSettings.open(.fullDiskAccess) }
                        .controlSize(.small)
                }
                .frame(minHeight: 50)
                Divider().overlay(PrismUI.line)
                CheckRow(
                    isOK: status.accessibility,
                    title: L10n.text("辅助功能"),
                    detail: status.accessibility
                        ? L10n.text("已允许，可即时切换隐藏文件并自动选中改名")
                        : L10n.text("允许后可立即切换隐藏文件，无需重启访达")
                ) {
                    if status.accessibility {
                        Text(L10n.text("已允许")).font(.system(size: 12, weight: .medium)).foregroundStyle(PrismUI.blue)
                    } else {
                        Button(L10n.text("去允许…")) { SystemSettings.open(.accessibility) }
                            .controlSize(.small)
                    }
                }
            }

            // 关于
            PrismGroup(title: L10n.text("关于")) {
                aboutRow(L10n.text("主程序占用内存")) {
                    Text(status.footprint).font(.system(size: 12.5, design: .rounded)).foregroundStyle(PrismUI.muted)
                }
                Divider().overlay(PrismUI.line)
                aboutRow(L10n.text("日志")) {
                    Button(L10n.text("打开")) { openLog() }.controlSize(.small)
                }
                Divider().overlay(PrismUI.line)
                aboutRow(L10n.text("设置文件")) {
                    Button(L10n.text("在访达中显示")) {
                        NSWorkspace.shared.activateFileViewerSelecting([ConfigStore.configURL])
                    }
                    .controlSize(.small)
                }
            }
        }
        .padding(20)
    }

    private func refreshStatus() {
        let latest = Status()
        if latest != status { status = latest }
    }

    // MARK: - 快捷键录制

    private func startRecording() {
        stopRecording()
        isRecordingHotKey = true
        recordMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { // Esc 取消录入
                stopRecording()
                return nil
            }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let carbonMods = HotKeySpec.carbonModifiers(from: flags)
            // 必须包含 ⌃ / ⌥ / ⌘ 之一，避免录成普通单字母影响打字
            let hasRequiredMod = (carbonMods & (HotKeySpec.controlMask | HotKeySpec.optionMask | HotKeySpec.cmdMask)) != 0
            if hasRequiredMod {
                model.config.quickPanelHotKey = HotKeySpec(keyCode: UInt32(event.keyCode), modifiers: carbonMods)
                model.config.quickPanelEnabled = true
                stopRecording()
                return nil
            }
            NSSound.beep()
            return nil
        }
    }

    private func stopRecording() {
        isRecordingHotKey = false
        if let recordMonitor {
            NSEvent.removeMonitor(recordMonitor)
            self.recordMonitor = nil
        }
    }

    // MARK: - 开机启动与关于

    private var startsAtLogin: Binding<Bool> {
        Binding(get: { status.loginItem == .enabled }, set: { enabled in
            do {
                if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                AppLog.write(L10n.text("更改开机启动失败"), error: error)
            }
            status.loginItem = SMAppService.mainApp.status
        })
    }

    private var loginDetail: String {
        switch status.loginItem {
        case .enabled: return L10n.text("登录后自动启动超右")
        case .requiresApproval: return L10n.text("系统设置里没有允许，超右开机后不会启动")
        default: return L10n.text("登录后需要手动打开超右")
        }
    }

    private func aboutRow<Trailing: View>(_ title: String, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 13))
                .foregroundStyle(PrismUI.ink)
            Spacer()
            trailing()
        }
        .frame(minHeight: 39)
    }

    private func openLog() {
        AppLog.flush()
        let url = AppLog.fileURL
        if !FileManager.default.fileExists(atPath: url.path) {
            AppLog.write(L10n.text("日志从这里开始"))
            AppLog.flush()
        }
        NSWorkspace.shared.open(url)
    }

    private var updates: some View {
        PrismGroup(title: L10n.text("软件更新")) {
            HStack(spacing: 10) {
                RowLabel(title: L10n.text("当前版本 %@", UpdatePreferences.installedVersion),
                         detail: availableVersion.map { L10n.text("发现新版本 %@", $0) })
                Spacer()
                if checking { ProgressView().controlSize(.small) }
                Button(availableVersion == nil ? L10n.text("检查更新…") : L10n.text("查看更新…")) {
                    NotificationCenter.default.post(name: .srcCheckForUpdates, object: nil)
                }
                .controlSize(.small)
                .disabled(checking)
            }
            .frame(minHeight: 46)
            Divider().overlay(PrismUI.line)
            HStack(spacing: 10) {
                RowLabel(title: L10n.text("自动检查更新"),
                         detail: L10n.text("每 24 小时最多向 GitHub 查询一次正式版，由你选择下载。"))
                Spacer()
                BareSwitch(label: L10n.text("自动检查更新"), isOn: $automaticUpdates)
                    .onChange(of: automaticUpdates) { _, _ in
                        NotificationCenter.default.post(name: .srcAutomaticUpdatesChanged, object: nil)
                    }
            }
            .frame(minHeight: 50)
        }
        .onReceive(NotificationCenter.default.publisher(for: .srcUpdateStatusChanged)) { note in
            checking = note.userInfo?["checking"] as? Bool ?? false
            availableVersion = note.userInfo?["version"] as? String
        }
        .onAppear {
            NotificationCenter.default.post(name: .srcRequestUpdateStatus, object: nil)
        }
    }
}

extension GeneralPane.Status {
    static func measureFootprint() -> String {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return "—" }
        return ByteCountFormatter.string(fromByteCount: Int64(info.phys_footprint), countStyle: .memory)
    }
}

private struct CheckRow<Trailing: View>: View {
    let isOK: Bool
    let title: String
    let detail: String
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: isOK ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .font(.system(size: 17))
                .foregroundStyle(isOK ? PrismUI.green : PrismUI.warn)
                .accessibilityLabel(isOK ? L10n.text("正常") : L10n.text("需要处理"))
            RowLabel(title: title, detail: detail)
            Spacer(minLength: 12)
            trailing()
        }
        .frame(minHeight: 50)
    }
}
