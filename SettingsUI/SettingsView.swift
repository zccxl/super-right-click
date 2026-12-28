import SwiftUI

// MARK: - 棱光 SwiftUI 色板（供设置窗口与批量改名工作台共用）

enum PrismUI {
    static func dynamic(light: UInt32, dark: UInt32, lightAlpha: CGFloat = 1, darkAlpha: CGFloat = 1) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let hex = isDark ? dark : light
            let alpha = isDark ? darkAlpha : lightAlpha
            return NSColor(
                srgbRed: CGFloat((hex >> 16) & 0xFF) / 255.0,
                green: CGFloat((hex >> 8) & 0xFF) / 255.0,
                blue: CGFloat(hex & 0xFF) / 255.0,
                alpha: alpha
            )
        })
    }

    static let ink = dynamic(light: 0x142640, dark: 0xF6FAFF)
    static let muted = dynamic(light: 0x435570, dark: 0xC1D0E4)
    static let dim = dynamic(light: 0x4B6078, dark: 0xABBAD1)
    static let windowBg = dynamic(light: 0xF9FBFF, dark: 0x172033)
    static let sidebarBg = dynamic(light: 0xEEF5FF, dark: 0x131C2E)
    static let cardBg = dynamic(light: 0x22609D, dark: 0xC5D9FF, lightAlpha: 0.055, darkAlpha: 0.075)
    static let shadeBg = dynamic(light: 0x263E68, dark: 0x010923, lightAlpha: 0.075, darkAlpha: 0.22)
    static let fieldBg = dynamic(light: 0xFFFFFF, dark: 0x122139, lightAlpha: 0.86, darkAlpha: 0.96)
    static let line = dynamic(light: 0x40638C, dark: 0xD4EDFF, lightAlpha: 0.17, darkAlpha: 0.19)
    static let blue = dynamic(light: 0x005BB4, dark: 0x84DCFF)
    static let cyan = dynamic(light: 0x006D78, dark: 0x68F1EC)
    static let green = dynamic(light: 0x076B56, dark: 0x70E9C8)
    static let warn = dynamic(light: 0xA72E11, dark: 0xFF9B83)
    static let focus = dynamic(light: 0x0077BD, dark: 0x91E6FF)
    static let markBg = dynamic(light: 0x2DD4DB, dark: 0x2DD4DB, lightAlpha: 0.16, darkAlpha: 0.16)
}

// MARK: - 配置模型

final class ConfigModel: ObservableObject {
    @Published private var current: AppConfig
    var config: AppConfig {
        get { current }
        set { if newValue != current { save(newValue) } }
    }
    /// 设置出了问题或从损坏备份恢复时显示在顶部
    @Published var warning: String?
    /// 最近一次损坏备份文件（用于「查看副本」）
    @Published var damagedBackupURL: URL?

    init() {
        var trouble: String?
        ConfigStore.onTrouble = { trouble = $0 }
        current = ConfigStore.load()
        L10n.apply(current.language)
        warning = trouble
        ConfigStore.onTrouble = nil
        damagedBackupURL = Self.latestDamagedBackup()
    }

    private func save(_ config: AppConfig) {
        do {
            // 最近使用记录由主程序写入。两个模块在主线程串行保存各自负责的字段。
            var updated = config
            updated.lastChoices = ConfigStore.load().lastChoices
            if updated.language != current.language { updated.localizeDefaults() }
            warning = try ConfigStore.save(updated)
            L10n.apply(updated.language)
            current = updated
            NotificationCenter.default.post(name: .srcConfigDidChange, object: nil,
                                            userInfo: ["language": updated.language.rawValue,
                                                       "operationFeedback": updated.operationFeedback.rawValue])
        } catch {
            AppLog.write(L10n.text("设置没能保存"), error: error)
            warning = L10n.text("改动没能保存：%@", error.localizedDescription)
        }
    }

    private static func latestDamagedBackup() -> URL? {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: ConfigStore.dirURL,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }
        return files
            .filter { $0.lastPathComponent.hasPrefix("config-损坏-") }
            .sorted {
                let d1 = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let d2 = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return d1 > d2
            }
            .first
    }
}

// MARK: - 设置侧栏页签

enum Pane: String, CaseIterable, Identifiable {
    case general, menuitems, templates, openin, folders, welcome

    var id: String { rawValue }

    var title: String {
        switch self {
        case .welcome: return L10n.text("使用入门")
        case .general: return L10n.text("通用")
        case .menuitems: return L10n.text("菜单项")
        case .templates: return L10n.text("新建文件")
        case .openin: return L10n.text("打开方式")
        case .folders: return L10n.text("常用目录")
        }
    }

    var prismIconID: String {
        switch self {
        case .welcome: return "info"
        case .general: return "settings"
        case .menuitems: return "menu"
        case .templates: return "new"
        case .openin: return "open"
        case .folders: return "dirs"
        }
    }

    static var initial: Pane {
        let arguments = ProcessInfo.processInfo.arguments
        guard let flag = arguments.firstIndex(of: "--pane"), arguments.indices.contains(flag + 1) else { return .general }
        return Pane(rawValue: arguments[flag + 1]) ?? .general
    }
}

// MARK: - 棱光设置主窗口

struct SettingsView: View {
    @StateObject private var model: ConfigModel
    @State private var pane: Pane
    @Environment(\.colorScheme) private var colorScheme

    init(initialPane: Pane = Pane.initial, model: ConfigModel = ConfigModel()) {
        _model = StateObject(wrappedValue: model)
        _pane = State(initialValue: initialPane)
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
                .overlay(PrismUI.line)
            VStack(spacing: 0) {
                if let warning = model.warning {
                    WarningBar(text: warning, backupURL: model.damagedBackupURL)
                }
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .background(PrismUI.windowBg)
        }
        .id(model.config.language)
        .frame(minWidth: 616, idealWidth: 820, maxWidth: .infinity,
               minHeight: 500, idealHeight: 584, maxHeight: .infinity)
        .onReceive(NotificationCenter.default.publisher(for: .srcSelectSettingsPane)) { note in
            if let raw = note.userInfo?["pane"] as? String, let target = Pane(rawValue: raw) {
                pane = target
            }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 6) {
            // 36pt App 图标 + 版本号
            HStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 36, height: 36)
                VStack(alignment: .leading, spacing: 1) {
                    Text(L10n.text("超右"))
                        .font(.system(size: L10n.isChinese ? 16 : 14, weight: .bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .foregroundStyle(PrismUI.ink)
                    Text(UpdatePreferences.installedVersion)
                        .font(.system(size: 11))
                        .foregroundStyle(PrismUI.dim)
                }
            }
            .padding(.horizontal, 8)
            .padding(.top, 36)
            .padding(.bottom, 12)

            ForEach(Pane.allCases.filter { $0 != .welcome }) { item in
                SidebarRow(pane: item, isSelected: pane == item, isDark: colorScheme == .dark) {
                    pane = item
                }
            }

            Spacer()
            SidebarRow(pane: .welcome, isSelected: pane == .welcome, isDark: colorScheme == .dark) {
                pane = .welcome
            }
        }
        .padding(.horizontal, 11)
        .padding(.bottom, 15)
        .frame(width: L10n.isChinese ? 164 : 202)
        .background(
            LinearGradient(
                colors: colorScheme == .dark
                    ? [Color(red: 0.08, green: 0.14, blue: 0.24), Color(red: 0.11, green: 0.13, blue: 0.23)]
                    : [Color(red: 0.91, green: 0.96, blue: 1.0), Color(red: 0.94, green: 0.93, blue: 1.0)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
    }

    @ViewBuilder
    private var content: some View {
        switch pane {
        case .welcome: GeneralPane(model: model, showGuide: true)
        case .general: GeneralPane(model: model)
        case .menuitems: MenuPane(model: model, open: { pane = $0 })
        case .templates: TemplatesPane(model: model)
        case .openin: OpenInPane(model: model)
        case .folders: FoldersPane(model: model)
        }
    }
}

private struct SidebarRow: View {
    let pane: Pane
    let isSelected: Bool
    let isDark: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(nsImage: MenuIconFactory.prismIcon(pane.prismIconID, size: 18, isDark: isDark))
                    .frame(width: 18, height: 18)
                Text(pane.title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(PrismUI.ink)
                Spacer()
            }
            .padding(.horizontal, 10)
            .frame(height: 35)
            .background {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isSelected
                          ? AnyShapeStyle(LinearGradient(colors: [Color.blue.opacity(0.24), Color.indigo.opacity(0.16)],
                                                         startPoint: .leading, endPoint: .trailing))
                          : AnyShapeStyle(isHovered ? PrismUI.cardBg : Color.clear))
            }
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(PrismUI.line, lineWidth: 1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct WarningBar: View {
    let text: String
    let backupURL: URL?

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(PrismUI.ink)
                .lineLimit(2)
            Spacer()
            if let backupURL {
                Button(L10n.text("查看副本")) {
                    NSWorkspace.shared.activateFileViewerSelecting([backupURL])
                }
                .buttonStyle(.link)
                .font(.system(size: 12, weight: .medium))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(Color.orange.opacity(0.14))
        .overlay(alignment: .bottom) { Divider() }
    }
}

// MARK: - 棱光设置页共用卡片与行组件

struct PrismPageHeader: View {
    let title: String
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(PrismUI.ink)
            if let subtitle {
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(PrismUI.muted)
            }
        }
        .padding(.bottom, 6)
    }
}

struct PrismGroup<Content: View>: View {
    var title: String?
    var footer: String?
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if let title {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(PrismUI.ink)
                    .padding(.top, 8)
            }
            VStack(spacing: 0) {
                content()
            }
            .padding(.horizontal, 12)
            .background(PrismUI.cardBg, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(PrismUI.line, lineWidth: 1)
            }
            if let footer {
                Text(footer)
                    .font(.system(size: 11.5))
                    .foregroundStyle(PrismUI.muted)
                    .padding(.horizontal, 2)
            }
        }
    }
}

extension ShapeStyle where Self == Color {
    /// 说明文字：浅色和深色下对比度均超过 4.5:1
    static var caption: Color { PrismUI.muted }

    /// 警告文字
    static var problem: Color { PrismUI.warn }
}

struct RowLabel: View {
    let title: String
    var detail: String?
    var isProblem = false
    var icon: NSImage?
    var detailLines = 2

    var body: some View {
        HStack(spacing: 10) {
            if let icon {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 20, height: 20)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(PrismUI.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let detail {
                    Text(detail)
                        .font(.system(size: 11.5))
                        .foregroundStyle(isProblem ? PrismUI.warn : PrismUI.muted)
                        .lineLimit(detailLines)
                        .truncationMode(.middle)
                }
            }
        }
    }
}

struct BareSwitch: View {
    let label: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(label, isOn: $isOn)
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
            .accessibilityAction { isOn.toggle() }
    }
}
