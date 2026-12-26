import SwiftUI

/// 「打开方式」：用终端打开、用编辑器打开里各有哪些 App，并可指定快捷面板 T / E 一键直达的主力工具
struct OpenInPane: View {
    @ObservedObject var model: ConfigModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                PrismPageHeader(title: L10n.text("打开方式"),
                                subtitle: L10n.text("指定主力终端和主力编辑器后，在快捷面板敲 T 或 E 即可一键直达。"))

                section(L10n.text("用终端打开"), category: "terminal", keyHint: "T")
                section(L10n.text("用编辑器打开"), category: "editor", keyHint: "E")
            }
            .padding(20)
        }
    }

    private func section(_ title: String, category: String, keyHint: String) -> some View {
        let primaryID = model.config.primaryApp(category: category)?.id
        let indices = model.config.openInApps.indices.filter { model.config.openInApps[$0].category == category }
        return PrismGroup(title: title) {
            ForEach(indices, id: \.self) { idx in
                row($model.config.openInApps[idx], isPrimary: model.config.openInApps[idx].id == primaryID,
                    category: category, keyHint: keyHint)
                if idx != indices.last {
                    Divider().overlay(PrismUI.line)
                }
            }
        }
    }

    @ViewBuilder
    private func row(_ app: Binding<OpenInApp>, isPrimary: Bool, category: String, keyHint: String) -> some View {
        let item = app.wrappedValue
        if let icon = MenuIconFactory.appIcon(bundleID: item.bundleID, size: 20) {
            HStack(spacing: 10) {
                RowLabel(
                    title: item.name,
                    detail: isPrimary ? L10n.text("主力%@ · 快捷面板按 %@ 直达", category == "terminal" ? L10n.text("终端") : L10n.text("编辑器"), keyHint) : nil,
                    icon: icon
                )
                Spacer(minLength: 10)
                if item.isEnabled {
                    if isPrimary {
                        Text(L10n.text("主力"))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(PrismUI.cyan)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(PrismUI.markBg, in: Capsule())
                    } else {
                        Button(L10n.text("设为主力")) {
                            if category == "terminal" {
                                model.config.primaryTerminalID = item.id
                            } else {
                                model.config.primaryEditorID = item.id
                            }
                        }
                        .controlSize(.small)
                    }
                }
                BareSwitch(label: item.name, isOn: app.isEnabled)
            }
            .frame(minHeight: 46)
        } else {
            HStack {
                RowLabel(title: item.name, icon: MenuIconFactory.symbol("app.dashed", MenuIconFactory.gray, size: 20))
                Spacer()
                Text(L10n.text("未安装"))
                    .font(.system(size: 12))
                    .foregroundStyle(PrismUI.muted)
            }
            .frame(minHeight: 42)
        }
    }
}
