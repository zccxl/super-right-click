import SwiftUI

/// 「常用目录」：1–2 最近使用自动置顶，3–5 固定快捷位，右键与快捷面板共用
struct FoldersPane: View {
    @ObservedObject var model: ConfigModel
    @State private var note: String?
    /// 后台查到的不可用目录。断开的网络磁盘会让查询卡住，不能在绘制时查。
    @State private var missing = Set<String>()

    private let rowHeight: CGFloat = 54

    var body: some View {
        let slots = model.config.quickPanelFolderSlots()
        let slotMap: [String: FolderSlot] = Dictionary(
            slots.compactMap { slot in slot.folder.map { ($0.path, slot) } },
            uniquingKeysWith: { first, _ in first }
        )

        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                PrismPageHeader(
                    title: L10n.text("常用目录"),
                    subtitle: L10n.text("快捷面板数字键 1–2 自动显示最近使用的 2 个目录，3–5 按下方顺序固定展示。")
                )

                PrismGroup(footer: L10n.text("会出现在快捷面板数字带、S/C/G 列表，以及右键「移动到」「复制到」「常用目录」里。拖动可调固定顺序。")) {
                    if model.config.folders.isEmpty {
                        Text(L10n.text("还没有文件夹。添加以后，按数字键或右键就能把文件直接移动或复制过去。"))
                            .font(.system(size: 12.5))
                            .foregroundStyle(PrismUI.muted)
                            .padding(.vertical, 14)
                    } else {
                        ReorderableStack(
                            items: model.config.folders.map { .init(id: $0.id, height: rowHeight) },
                            onMove: move,
                            row: { id, isLifted in
                                row(id: id, isLifted: isLifted, slotMap: slotMap)
                            }
                        )
                    }
                    Divider().overlay(PrismUI.line)
                    HStack(spacing: 10) {
                        Button(L10n.text("添加文件夹…")) { add() }
                            .controlSize(.small)
                        if let note {
                            Text(note)
                                .font(.system(size: 11.5))
                                .foregroundStyle(PrismUI.muted)
                        }
                        Spacer()
                    }
                    .frame(height: 42)
                }
            }
            .padding(20)
        }
        .onChange(of: model.config.folders.map(\.path), initial: true) { checkFolders() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            checkFolders()
        }
    }

    private func checkFolders() {
        let config = model.config
        FolderProbe.shared.refresh(config.folders.map(\.path) + config.lastChoices.recentFolderPaths) { path, status in
            if status.isMissing { missing.insert(path) } else { missing.remove(path) }
        }
    }

    @ViewBuilder
    private func row(id: String, isLifted: Bool, slotMap: [String: FolderSlot]) -> some View {
        if let index = model.config.folders.firstIndex(where: { $0.id == id }) {
            let folder = model.config.folders[index]
            let slot = slotMap[folder.path]
            let isMissing = missing.contains(folder.path)
            HStack(spacing: 10) {
                Image(systemName: "line.3.horizontal")
                    .foregroundStyle(PrismUI.dim)
                    .accessibilityHidden(true)

                RowLabel(
                    title: folder.name,
                    detail: isMissing ? L10n.text("未连接或找不到：%@", folder.path) : folder.path,
                    isProblem: isMissing,
                    icon: MenuIconFactory.prismIcon("folder", size: 20, dimmed: isMissing),
                    detailLines: 1
                )
                .help(folder.path)

                Spacer(minLength: 8)

                if let slot, folder.isEnabled, !isMissing {
                    Text(slot.isRecent ? L10n.text("最近 · 键 %@", slot.number) : L10n.text("固定 · 键 %@", slot.number))
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(slot.isRecent ? PrismUI.cyan : PrismUI.blue)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(PrismUI.markBg, in: Capsule())
                }

                if isMissing {
                    Button(L10n.text("重新选择…")) { relocate(folder) }
                        .controlSize(.small)
                }

                Button {
                    remove(folder)
                } label: {
                    Image(systemName: "trash")
                        .foregroundStyle(PrismUI.muted)
                }
                .buttonStyle(.borderless)
                .help(L10n.text("从列表里去掉（文件夹本身不会被删除）"))
                .accessibilityLabel(L10n.text("从列表里去掉 %@", folder.name))

                BareSwitch(label: folder.name, isOn: enabled(id))
            }
            .frame(height: rowHeight)
            .background {
                if isLifted {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor))
                        .shadow(color: .black.opacity(0.25), radius: 7, y: 3)
                        .padding(.horizontal, -6)
                }
            }
            .overlay(alignment: .bottom) {
                if !isLifted, index < model.config.folders.count - 1 {
                    Divider().overlay(PrismUI.line)
                }
            }
            .contentShape(Rectangle())
            .contextMenu {
                Button(L10n.text("上移")) { move(id, to: index - 1) }.disabled(index == 0)
                Button(L10n.text("下移")) { move(id, to: index + 1) }.disabled(index == model.config.folders.count - 1)
            }
            .accessibilityAction(named: L10n.text("上移")) { move(id, to: index - 1) }
            .accessibilityAction(named: L10n.text("下移")) { move(id, to: index + 1) }
        }
    }

    private func enabled(_ id: String) -> Binding<Bool> {
        Binding(get: { model.config.folders.first { $0.id == id }?.isEnabled ?? false }, set: { value in
            guard let index = model.config.folders.firstIndex(where: { $0.id == id }) else { return }
            model.config.folders[index].isEnabled = value
        })
    }

    private func move(_ id: String, to index: Int) {
        var folders = model.config.folders
        guard let from = folders.firstIndex(where: { $0.id == id }) else { return }
        let folder = folders.remove(at: from)
        folders.insert(folder, at: min(max(index, 0), folders.count))
        model.config.folders = folders
    }

    // MARK: - 选择文件夹

    private func add() {
        let known = Set(model.config.folders.map(\.path))
        let picked = choose(L10n.text("选择要添加的文件夹，可以一次选多个"), multiple: true)
        let new = picked.filter { !known.contains($0.path) }
        model.config.folders += new.map {
            FolderItem(id: "folder." + UUID().uuidString, name: $0.lastPathComponent, path: $0.path)
        }
        note = picked.count > new.count ? L10n.text("选中的文件夹里有 %@ 个已经在列表里了", picked.count - new.count) : nil
    }

    private func relocate(_ folder: FolderItem) {
        guard let url = choose(L10n.text("「%@」现在在哪里？", folder.name), multiple: false).first,
              let index = model.config.folders.firstIndex(where: { $0.id == folder.id }) else { return }
        guard !model.config.folders.contains(where: { $0.path == url.path }) else {
            note = L10n.text("「%@」已经在列表里了", url.lastPathComponent)
            return
        }
        var updated = folder
        if folder.name == (folder.path as NSString).lastPathComponent { updated.name = url.lastPathComponent }
        updated.path = url.path
        apply({ $0.folders[index] = updated }, history: { $0.relocateFolder(from: folder.path, to: url.path) })
    }

    private func remove(_ folder: FolderItem) {
        apply({ $0.folders.removeAll { $0.id == folder.id } }, history: { $0.forgetFolder(folder.path) })
    }

    /// 列表和使用记录一起改。使用记录以设置文件里的为准，保存设置时会原样保留，
    /// 所以先改文件里的那份，否则移除的目录会从最近使用里再冒出来。
    private func apply(_ change: (inout AppConfig) -> Void, history: (inout LastUsedChoices) -> Void) {
        var saved = ConfigStore.load()
        history(&saved.lastChoices)
        do {
            try ConfigStore.save(saved)
        } catch {
            AppLog.write(L10n.text("设置没能保存"), error: error)
            model.warning = L10n.text("改动没能保存：%@", error.localizedDescription)
            return
        }
        var config = model.config
        config.lastChoices = saved.lastChoices
        change(&config)
        model.config = config
        note = nil
    }

    private func choose(_ message: String, multiple: Bool) -> [URL] {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = multiple
        panel.message = message
        panel.prompt = L10n.text("选择")
        return panel.runModal() == .OK ? panel.urls : []
    }
}
