import FinderSync
import ServiceManagement
import SwiftUI

/// 「通用」：快捷键录制、运行与权限设置、配置恢复与关于信息
struct GeneralPane: View {
    @ObservedObject var model: ConfigModel
    @State private var status = Status()
    @State private var isRecordingHotKey = false
    @State private var recordMonitor: Any?

    struct Status: Equatable {
        var extensionEnabled = FIFinderSyncController.isExtensionEnabled
        var accessibility = AccessibilityPermission.isTrusted
        var loginItem = SMAppService.mainApp.status
        var footprint = Status.measureFootprint()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                PrismPageHeader(title: "通用")

                // 配置副本提醒（即使当前无告警，如目录中存在损坏副本也提供查看入口）
                if model.warning == nil, let backup = model.damagedBackupURL {
                    HStack(spacing: 10) {
                        Image(systemName: "doc.badge.clock")
                            .foregroundStyle(PrismUI.warn)
                        Text("之前检测到配置文件损坏，已保留原文件副本。")
                            .font(.system(size: 12))
                            .foregroundStyle(PrismUI.ink)
                        Spacer()
                        Button("查看副本") {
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

                // 快捷面板热键设置
                PrismGroup {
                    HStack(spacing: 10) {
                        RowLabel(title: "快捷面板", detail: "只在访达里有效，不占用其他 App 的快捷键")
                        Spacer()
                        Text(isRecordingHotKey ? "按下快捷键…" : model.config.quickPanelHotKey.displayString)
                            .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(isRecordingHotKey ? PrismUI.blue : PrismUI.ink)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(PrismUI.shadeBg, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(isRecordingHotKey ? PrismUI.focus : PrismUI.line, lineWidth: 1)
                            }
                        Button(isRecordingHotKey ? "取消" : "修改快捷键") {
                            if isRecordingHotKey { stopRecording() } else { startRecording() }
                        }
                        .controlSize(.small)
                        if model.config.quickPanelHotKey != .defaultQuickPanel && !isRecordingHotKey {
                            Button("恢复默认") {
                                model.config.quickPanelHotKey = .defaultQuickPanel
                            }
                            .controlSize(.small)
                        }
                        BareSwitch(label: "启用快捷面板快捷键", isOn: $model.config.quickPanelEnabled)
                    }
                    .frame(minHeight: 48)
                }

                // 运行与权限
                PrismGroup(title: "运行与权限") {
                    CheckRow(
                        isOK: status.extensionEnabled,
                        title: "访达扩展",
                        detail: status.extensionEnabled ? "已启用，可在访达里使用右键菜单" : "启用后，右键菜单里才会出现超右"
                    ) {
                        Button(status.extensionEnabled ? "管理…" : "去启用…") {
                            FIFinderSyncController.showExtensionManagementInterface()
                        }
                        .controlSize(.small)
                    }
                    Divider().overlay(PrismUI.line)
                    CheckRow(
                        isOK: startsAtLogin.wrappedValue,
                        title: "开机时自动启动",
                        detail: loginDetail
                    ) {
                        if status.loginItem == .requiresApproval {
                            Button("去允许…") { SMAppService.openSystemSettingsLoginItems() }
                                .controlSize(.small)
                        }
                        BareSwitch(label: "开机时自动启动", isOn: startsAtLogin)
                    }
                    Divider().overlay(PrismUI.line)
                    HStack(spacing: 10) {
                        Image(systemName: "info.circle.fill")
                            .font(.system(size: 17))
                            .foregroundStyle(PrismUI.muted)
                        RowLabel(title: "完整磁盘访问权限（可选）",
                                 detail: "仅在处理受保护的文件或从废纸篓恢复受阻时按需开启")
                        Spacer(minLength: 12)
                        Button("管理…") { SystemSettings.open(.fullDiskAccess) }
                            .controlSize(.small)
                    }
                    .frame(minHeight: 50)
                    Divider().overlay(PrismUI.line)
                    CheckRow(
                        isOK: status.accessibility,
                        title: "辅助功能",
                        detail: status.accessibility
                            ? "已允许，可即时切换隐藏文件并自动选中改名"
                            : "允许后可立即切换隐藏文件，无需重启访达"
                    ) {
                        if status.accessibility {
                            Text("已允许").font(.system(size: 12, weight: .medium)).foregroundStyle(PrismUI.blue)
                        } else {
                            Button("去允许…") { SystemSettings.open(.accessibility) }
                                .controlSize(.small)
                        }
                    }
                }

                // 关于
                PrismGroup(title: "关于") {
                    aboutRow("版本") {
                        Text(Self.version).font(.system(size: 12.5)).foregroundStyle(PrismUI.muted)
                    }
                    Divider().overlay(PrismUI.line)
                    aboutRow("主程序占用内存") {
                        Text(status.footprint).font(.system(size: 12.5, design: .rounded)).foregroundStyle(PrismUI.muted)
                    }
                    Divider().overlay(PrismUI.line)
                    aboutRow("日志") {
                        Button("打开") { openLog() }.controlSize(.small)
                    }
                    Divider().overlay(PrismUI.line)
                    aboutRow("设置文件") {
                        Button("在访达中显示") {
                            NSWorkspace.shared.activateFileViewerSelecting([ConfigStore.configURL])
                        }
                        .controlSize(.small)
                    }
                }
            }
            .padding(20)
        }
        .onAppear { refreshStatus() }
        .onDisappear { stopRecording() }
        // 零轮询：回到窗口或切回 App 时刷新自检状态
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshStatus()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            refreshStatus()
        }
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
                AppLog.write("更改开机启动失败", error: error)
            }
            status.loginItem = SMAppService.mainApp.status
        })
    }

    private var loginDetail: String {
        switch status.loginItem {
        case .enabled: return "登录后自动启动超右"
        case .requiresApproval: return "系统设置里没有允许，超右开机后不会启动"
        default: return "登录后需要手动打开超右"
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
            AppLog.write("日志从这里开始")
            AppLog.flush()
        }
        NSWorkspace.shared.open(url)
    }

    private static let version: String = {
        let info = Bundle.main.infoDictionary
        return info?["CFBundleShortVersionString"] as? String ?? "3.0.1"
    }()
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
                .accessibilityLabel(isOK ? "正常" : "需要处理")
            RowLabel(title: title, detail: detail)
            Spacer(minLength: 12)
            trailing()
        }
        .frame(minHeight: 50)
    }
}
