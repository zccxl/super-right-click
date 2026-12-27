import SwiftUI
import UniformTypeIdentifiers

/// 「菜单项」：直接在真实右键菜单预览上拖拽换序、点一下隐藏，完整支持 v3 的批量改名、图片和 PDF、撤销上一步
struct MenuPane: View {
    @ObservedObject var model: ConfigModel
    let open: (Pane) -> Void
    @State private var scene = MenuScene.items

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                PrismPageHeader(title: L10n.text("菜单项"))

                Picker(L10n.text("预览哪一种右键菜单"), selection: $scene) {
                    Text(L10n.text("右键文件时")).tag(MenuScene.items)
                    Text(L10n.text("右键空白处时")).tag(MenuScene.background)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()

                HStack(alignment: .top, spacing: 18) {
                    MenuStage(model: model, scene: scene)
                        .frame(minWidth: 270, maxWidth: 345)
                        .accessibilityElement(children: .contain)
                        .accessibilityLabel(L10n.text("右键菜单预览"))
                    HiddenModules(model: model, scene: scene, open: open)
                        .accessibilityElement(children: .contain)
                        .accessibilityLabel(L10n.text("没放进菜单的"))
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct MenuPreview {
    struct Block: Identifiable {
        let id: String
        let entries: [MenuEntry]
        var height: CGFloat { CGFloat(entries.count) * MenuRow.height }
    }

    let blocks: [Block]
    let hidden: [String]
    let empty: [String]

    init(_ config: AppConfig, _ scene: MenuScene) {
        let context = MenuContext.sample(scene, config)
        let modules = config.moduleOrder.filter {
            MenuCatalog.appears($0, in: scene) && ($0 != "newFile" || context.newFileFolder != nil)
        }
        let shown = modules.filter { config.modules[$0] }
            .map { Block(id: $0, entries: MenuCatalog.entries(for: $0, in: context)) }
        blocks = shown.filter { !$0.entries.isEmpty }
        empty = shown.filter { $0.entries.isEmpty }.map(\.id)
        hidden = modules.filter { !config.modules[$0] }
    }
}

extension MenuContext {
    /// v3 预览样本：选中图片、PDF 与压缩包，并带有可撤销条目，完整呈现批量改名 / 图片和 PDF / 撤销上一步
    static func sample(_ scene: MenuScene, _ config: AppConfig) -> MenuContext {
        let folder = URL(fileURLWithPath: L10n.text("/例子/年末交付包"), isDirectory: true)
        let sampleUndo = L10n.text("移动 2 项到「归档·2026项目」")
        switch scene {
        case .items:
            return MenuContext(
                scene: scene,
                config: config,
                undoTitle: sampleUndo,
                folder: folder,
                selection: [
                    folder.appendingPathComponent("IMG_4081.HEIC"),
                    folder.appendingPathComponent(L10n.text("01-报价单_终版.pdf")),
                    folder.appendingPathComponent(L10n.text("02-合同附件(已签章).pdf")),
                ]
            )
        case .background:
            return MenuContext(
                scene: scene,
                config: config,
                cut: CutSummary(id: "preview", count: 1, movable: 1),
                undoTitle: sampleUndo,
                folder: folder
            )
        }
    }
}

// MARK: - 访达右键菜单预览台

private struct MenuStage: View {
    @ObservedObject var model: ConfigModel
    let scene: MenuScene

    private var pointer: CGPoint { scene == .items ? CGPoint(x: 42, y: 52) : CGPoint(x: 42, y: 78) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack(alignment: .topLeading) {
                VStack(spacing: 2) {
                    fileRow(L10n.text("年末交付包"), icon: NSWorkspace.shared.icon(for: .folder), isSelected: false)
                    fileRow(L10n.text("IMG_4081.HEIC 等 3 项"),
                            icon: NSWorkspace.shared.icon(for: UTType(filenameExtension: "heic") ?? .image),
                            isSelected: scene == .items)
                }
                .padding(7)

                MenuCard(model: model, scene: scene)
                    .frame(minWidth: 230, maxWidth: 268)
                    .padding(.leading, pointer.x + 4)
                    .padding(.top, pointer.y + 4)
                    .padding(.trailing, 8)
                    .padding(.bottom, 14)

                Image(nsImage: NSCursor.arrow.image)
                    .offset(x: pointer.x - NSCursor.arrow.hotSpot.x, y: pointer.y - NSCursor.arrow.hotSpot.y)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(PrismUI.shadeBg, in: shape)
            .overlay { shape.strokeBorder(PrismUI.line, lineWidth: 1) }

            Text(L10n.text("拖动可以换位置，点一下从菜单里拿掉。"))
                .font(.system(size: 11.5))
                .foregroundStyle(PrismUI.muted)
        }
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 15, style: .continuous) }

    private func fileRow(_ name: String, icon: NSImage, isSelected: Bool) -> some View {
        HStack(spacing: 6) {
            Image(nsImage: icon)
                .resizable()
                .frame(width: 18, height: 18)
            Text(name)
                .font(.system(size: 12))
                .foregroundStyle(isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(PrismUI.ink))
                .lineLimit(1)
            Spacer()
        }
        .padding(.horizontal, 8)
        .frame(height: 29)
        .background(isSelected ? Color(nsColor: .selectedContentBackgroundColor) : .clear,
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .accessibilityHidden(true)
    }
}

private struct MenuCard: View {
    @ObservedObject var model: ConfigModel
    let scene: MenuScene
    @State private var hovered: String?

    var body: some View {
        let blocks = MenuPreview(model.config, scene).blocks
        Group {
            if blocks.isEmpty {
                Text(L10n.text("超右的功能都被拿掉了"))
                    .font(.system(size: 12))
                    .foregroundStyle(PrismUI.muted)
                    .frame(maxWidth: .infinity, minHeight: MenuRow.height * 2)
            } else {
                ReorderableStack(items: blocks.map { .init(id: $0.id, height: $0.height) }, onMove: { id, index in
                    model.config.move(module: id, to: index, among: blocks.map(\.id))
                }, row: { id, isLifted in
                    if let index = blocks.firstIndex(where: { $0.id == id }) {
                        block(blocks[index], at: index, of: blocks, isLifted: isLifted)
                    }
                })
            }
        }
        .padding(5)
        .background(.regularMaterial, in: shape)
        .overlay { shape.strokeBorder(PrismUI.line, lineWidth: 0.8) }
        .shadow(color: .black.opacity(0.24), radius: 14, y: 6)
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 13, style: .continuous) }

    private func block(_ block: MenuPreview.Block, at index: Int, of blocks: [MenuPreview.Block],
                       isLifted: Bool) -> some View {
        let isHovered = hovered == block.id && !isLifted
        let order = blocks.map(\.id)
        return VStack(spacing: 0) {
            ForEach(block.entries.indices, id: \.self) { row in
                MenuRow(entry: block.entries[row], isHighlighted: isHovered, showsHide: isHovered && row == 0)
            }
        }
        .background {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isHovered ? AnyShapeStyle(Color(nsColor: .selectedContentBackgroundColor)) : AnyShapeStyle(.clear))
        }
        .background {
            if isLifted {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
                    .shadow(color: .black.opacity(0.28), radius: 7, y: 3)
            }
        }
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { hovered = block.id } else if hovered == block.id { hovered = nil }
        }
        .onTapGesture { hide(block.id) }
        .contextMenu {
            Button(L10n.text("上移")) { move(block.id, to: index - 1, order) }.disabled(index == 0)
            Button(L10n.text("下移")) { move(block.id, to: index + 1, order) }.disabled(index == blocks.count - 1)
            Divider()
            Button(L10n.text("从菜单里拿掉")) { hide(block.id) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(block.entries.map(\.title).joined(separator: L10n.text("、")))
        .accessibilityValue(L10n.text("第 %@ 项，共 %@ 项", index + 1, blocks.count))
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(L10n.text("从菜单里拿掉"))
        .accessibilityAction { hide(block.id) }
        .accessibilityAction(named: L10n.text("上移")) { move(block.id, to: index - 1, order) }
        .accessibilityAction(named: L10n.text("下移")) { move(block.id, to: index + 1, order) }
    }

    private func move(_ id: String, to index: Int, _ order: [String]) {
        guard order.indices.contains(index) else { return }
        model.config.move(module: id, to: index, among: order)
    }

    private func hide(_ id: String) {
        hovered = nil
        withAnimation(.snappy(duration: 0.22)) { model.config.modules[id] = false }
    }
}

private struct MenuRow: View {
    static let height: CGFloat = 27

    let entry: MenuEntry
    let isHighlighted: Bool
    let showsHide: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: entry.icon)
                .frame(width: 16, height: 16)
            Text(entry.title)
                .font(.system(size: 12.5))
                .lineLimit(1)
            Spacer(minLength: 8)
            if showsHide {
                Text(L10n.text("隐藏")).font(.system(size: 11.5))
            } else if !entry.submenu.isEmpty {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .opacity(isHighlighted ? 1 : 0.55)
            }
        }
        .foregroundStyle(isHighlighted ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
        .padding(.horizontal, 8)
        .frame(height: Self.height)
    }
}

// MARK: - 右栏：没放进菜单的 + 失效目录提醒

private struct HiddenModules: View {
    @ObservedObject var model: ConfigModel
    let scene: MenuScene
    let open: (Pane) -> Void

    var body: some View {
        let preview = MenuPreview(model.config, scene)
        let missingFolders = model.config.folders.filter { $0.isEnabled && $0.isMissing }
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.text("没放进菜单的"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(PrismUI.ink)

            VStack(spacing: 0) {
                if preview.hidden.isEmpty, preview.empty.isEmpty {
                    Text(L10n.text("已全部放入菜单"))
                        .font(.system(size: 12))
                        .foregroundStyle(PrismUI.muted)
                        .frame(maxWidth: .infinity, minHeight: 40)
                }
                ForEach(preview.hidden, id: \.self) { id in
                    HiddenRow(module: id) {
                        withAnimation(.snappy(duration: 0.22)) { model.config.modules[id] = true }
                    }
                    if id != (preview.hidden + preview.empty).last { Divider().overlay(PrismUI.line).padding(.horizontal, 10) }
                }
                ForEach(preview.empty, id: \.self) { id in
                    EmptyRow(module: id, open: open)
                    if id != preview.empty.last { Divider().overlay(PrismUI.line).padding(.horizontal, 10) }
                }
            }
            .background(PrismUI.cardBg, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(PrismUI.line, lineWidth: 1)
            }

            // 失效目录卡片（完整路径 + 前往重新选择）
            ForEach(missingFolders) { folder in
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.circle.fill")
                            .foregroundStyle(PrismUI.warn)
                        Text(L10n.text("%@未连接", folder.name))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(PrismUI.warn)
                    }
                    Text(folder.path)
                        .font(.system(size: 11))
                        .foregroundStyle(PrismUI.muted)
                        .lineLimit(2)
                    Button(L10n.text("前往重新选择…")) { open(.folders) }
                        .buttonStyle(.link)
                        .font(.system(size: 12, weight: .medium))
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.orange.opacity(0.28), lineWidth: 1)
                }
            }

            VStack(alignment: .leading, spacing: 5) {
                Text(L10n.text("两种右键菜单共用开关和顺序。"))
                if scene == .background {
                    Text(L10n.text("「粘贴到此处」和「取消剪切」只在剪切过文件后出现。"))
                }
            }
            .font(.system(size: 11.5))
            .foregroundStyle(PrismUI.muted)
        }
        .frame(maxWidth: 280, alignment: .leading)
    }
}

private struct HiddenRow: View {
    let module: String
    let restore: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: restore) {
            HStack(spacing: 8) {
                Image(nsImage: MenuIconFactory.functionIcon(module))
                    .frame(width: 16, height: 16)
                Text(MenuCatalog.name(of: module))
                    .font(.system(size: 12.5))
                    .foregroundStyle(PrismUI.ink)
                Spacer(minLength: 8)
                Image(systemName: "plus")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(PrismUI.blue)
            }
            .padding(.horizontal, 12)
            .frame(height: 36)
            .background(isHovered ? PrismUI.cardBg : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(L10n.text("放回菜单"))
        .accessibilityHint(L10n.text("放回菜单"))
    }
}

private struct EmptyRow: View {
    let module: String
    let open: (Pane) -> Void

    private var cause: (text: String, button: String, pane: Pane) {
        switch module {
        case "newFile": return (L10n.text("还没有开启任何文件类型"), L10n.text("去开启"), .templates)
        case "openTerminal": return (L10n.text("没有可用的终端"), L10n.text("去开启"), .openin)
        case "openEditor": return (L10n.text("没有可用的编辑器"), L10n.text("去开启"), .openin)
        default: return (L10n.text("还没有可用的文件夹"), L10n.text("去添加"), .folders)
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: MenuIconFactory.functionIcon(module)).opacity(0.55)
            VStack(alignment: .leading, spacing: 2) {
                Text(MenuCatalog.name(of: module))
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(PrismUI.ink)
                Text(cause.text)
                    .font(.system(size: 11.5))
                    .foregroundStyle(PrismUI.warn)
            }
            Spacer(minLength: 8)
            Button(cause.button) { open(cause.pane) }.controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }
}
