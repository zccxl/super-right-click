import SwiftUI

/// 「新建文件」：配置右键菜单与快捷面板 W 原位新建可用的文件模板和后缀
struct TemplatesPane: View {
    @ObservedObject var model: ConfigModel
    @State private var newSuffix = ""
    @State private var suffixProblem: String?
    @State private var editing: TemplateItem?

    private enum AfterCreating { case rename, open, nothing }

    private var afterCreating: Binding<AfterCreating> {
        Binding(get: {
            if model.config.autoRenameNewFile { return .rename }
            return model.config.autoOpenNewFile ? .open : .nothing
        }, set: {
            var config = model.config
            config.autoRenameNewFile = $0 == .rename
            config.autoOpenNewFile = $0 == .open
            model.config = config
        })
    }

    var body: some View {
        let builtinIndices = model.config.templates.indices.filter { model.config.templates[$0].kind == .builtin }
        let suffixIndices = model.config.templates.indices.filter { model.config.templates[$0].kind == .suffix }

        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                PrismPageHeader(title: L10n.text("新建文件"),
                                subtitle: L10n.text("开启的类型会同时出现在右键「新建文件」和快捷面板 W 的后缀切换条中。"))

                PrismGroup {
                    HStack {
                        Text(L10n.text("右键新建以后"))
                            .font(.system(size: 13))
                            .foregroundStyle(PrismUI.ink)
                        Spacer()
                        Picker(L10n.text("右键新建以后"), selection: afterCreating) {
                            Text(L10n.text("直接改名")).tag(AfterCreating.rename)
                            Text(L10n.text("打开文件")).tag(AfterCreating.open)
                            Text(L10n.text("什么都不做")).tag(AfterCreating.nothing)
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                    .frame(minHeight: 42)

                    if afterCreating.wrappedValue == .rename, !AccessibilityPermission.isTrusted {
                        Divider().overlay(PrismUI.line)
                        HStack {
                            RowLabel(title: L10n.text("还差一项权限"), detail: L10n.text("要直接进入改名，请在「辅助功能」里允许超右"), isProblem: true)
                            Spacer()
                            Button(L10n.text("去允许…")) { SystemSettings.open(.accessibility) }
                                .controlSize(.small)
                        }
                        .frame(minHeight: 48)
                    }
                }

                PrismGroup(title: L10n.text("常用类型")) {
                    ForEach(builtinIndices, id: \.self) { idx in
                        let template = model.config.templates[idx]
                        HStack(spacing: 10) {
                            RowLabel(title: template.name, icon: MenuIconFactory.templateIcon(ext: template.ext, size: 20))
                            Spacer()
                            Text(".\(template.ext)")
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(PrismUI.muted)
                            BareSwitch(label: template.name, isOn: $model.config.templates[idx].isEnabled)
                        }
                        .frame(minHeight: 42)
                        if idx != builtinIndices.last { Divider().overlay(PrismUI.line) }
                    }
                }

                PrismGroup(title: L10n.text("自己添加的类型"), footer: L10n.text("可以给每种类型写好开头内容（如 Python shebang），新建时自动带上。")) {
                    ForEach(suffixIndices, id: \.self) { idx in
                        suffixRow($model.config.templates[idx])
                        Divider().overlay(PrismUI.line)
                    }
                    addRow
                        .frame(minHeight: 44)
                }
            }
            .padding(20)
        }
        .sheet(item: $editing) { template in
            ContentEditor(template: template) { text in
                guard let index = model.config.templates.firstIndex(where: { $0.id == template.id }) else { return }
                model.config.templates[index].initialContent = text.isEmpty ? nil : text
            }
        }
    }

    private func suffixRow(_ template: Binding<TemplateItem>) -> some View {
        let item = template.wrappedValue
        return HStack(spacing: 10) {
            RowLabel(title: ".\(item.ext)",
                     detail: item.initialContent?.isEmpty == false ? L10n.text("带有开头内容") : L10n.text("空文件"),
                     icon: MenuIconFactory.templateIcon(ext: item.ext, size: 20))
            Spacer()
            Button(L10n.text("编辑内容…")) { editing = item }
                .controlSize(.small)
            Button {
                model.config.templates.removeAll { $0.id == item.id }
            } label: {
                Image(systemName: "trash")
                    .foregroundStyle(PrismUI.muted)
            }
            .buttonStyle(.borderless)
            .help(L10n.text("删除 .%@", item.ext))
            .accessibilityLabel(L10n.text("删除 .%@", item.ext))
            BareSwitch(label: ".\(item.ext)", isOn: template.isEnabled)
        }
        .frame(minHeight: 46)
    }

    private var addRow: some View {
        HStack(spacing: 10) {
            Text(L10n.text("添加类型"))
                .font(.system(size: 13))
                .foregroundStyle(PrismUI.ink)
            if let suffixProblem {
                Text(suffixProblem)
                    .font(.system(size: 11.5))
                    .foregroundStyle(PrismUI.warn)
                    .fixedSize()
            }
            Spacer()
            TextField(L10n.text("后缀，例如 py"), text: $newSuffix)
                .textFieldStyle(.roundedBorder)
                .frame(width: 140)
                .onSubmit(add)
                .onChange(of: newSuffix) { suffixProblem = nil }
            Button(L10n.text("添加"), action: add)
                .controlSize(.small)
                .disabled(cleaned.isEmpty)
        }
    }

    private var cleaned: String {
        newSuffix.trimmingCharacters(in: CharacterSet(charactersIn: ".").union(.whitespacesAndNewlines)).lowercased()
    }

    private func add() {
        let ext = cleaned
        guard !ext.isEmpty else { return }
        guard ext.rangeOfCharacter(from: CharacterSet(charactersIn: "/:").union(.whitespacesAndNewlines)) == nil else {
            suffixProblem = L10n.text("不能包含空格、/ 或 :")
            return
        }
        if let existing = model.config.templates.first(where: { $0.ext.lowercased() == ext }) {
            suffixProblem = existing.isEnabled ? L10n.text("已经有 .%@ 了", ext) : L10n.text("已经有 .%@，打开开关就能用", ext)
            return
        }
        model.config.templates.append(TemplateItem(
            id: "tpl.suffix." + UUID().uuidString, name: ext, baseName: L10n.text("未命名"), ext: ext,
            symbol: "doc.fill", kind: .suffix, initialContent: Self.presetContent(for: ext)))
        newSuffix = ""
    }

    private static func presetContent(for ext: String) -> String? {
        switch ext {
        case "py": return "#!/usr/bin/env python3\n\n"
        case "sh": return "#!/bin/bash\n\n"
        case "zsh": return "#!/bin/zsh\n\n"
        case "html": return L10n.text("<!DOCTYPE html>\n<html lang=\"zh-CN\">\n<head>\n  <meta charset=\"UTF-8\">\n  <title>文档</title>\n</head>\n<body>\n\n</body>\n</html>\n")
        default: return nil
        }
    }
}

// MARK: - 开头内容编辑器

private struct ContentEditor: View {
    let template: TemplateItem
    let save: (String) -> Void
    @State private var text: String
    @Environment(\.dismiss) private var dismiss

    init(template: TemplateItem, save: @escaping (String) -> Void) {
        self.template = template
        self.save = save
        _text = State(initialValue: template.initialContent ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(L10n.text("新建 .%@ 时自动写入", template.ext)).font(.headline)
                Text(L10n.text("留空就是一个空文件")).font(.callout).foregroundStyle(.caption)
            }
            CodeEditor(text: $text)
                .frame(width: 460, height: 240)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(PrismUI.line)
                }
            HStack {
                Spacer()
                Button(L10n.text("取消"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L10n.text("存储")) {
                    save(text)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut("s")
            }
        }
        .padding(20)
    }
}

private struct CodeEditor: NSViewRepresentable {
    @Binding var text: String

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        guard let view = scroll.documentView as? NSTextView else { return scroll }
        view.delegate = context.coordinator
        view.string = text
        view.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        view.isRichText = false
        view.allowsUndo = true
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.textContainerInset = NSSize(width: 5, height: 8)
        DispatchQueue.main.async { view.window?.makeFirstResponder(view) }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView, view.string != text else { return }
        view.string = text
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        private let text: Binding<String>
        init(text: Binding<String>) { self.text = text }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            text.wrappedValue = view.string
        }
    }
}
