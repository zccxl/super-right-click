import AppKit

/// 右键的两种场合
enum MenuScene: String, CaseIterable {
    /// 右键文件或文件夹
    case items
    /// 右键文件夹（或桌面）的空白处
    case background
}

/// 每次构建菜单或设置预览时新建，所有菜单项共享这次选区的计算结果。
final class MenuContext {
    let scene: MenuScene
    let config: AppConfig
    let availableFolders: [FolderItem]?
    let cut: CutSummary?
    let selectionID: String?
    let canDeleteForever: Bool
    /// 当前可撤销操作的简短标题（nil 表示没有可撤销的操作）
    let undoTitle: String?
    let undoID: String?
    /// 右键空白处：当前文件夹
    let folder: URL?
    /// 右键文件：选中的那些。空白处一律当作没有选中项，
    /// 免得把「当前文件夹」本身剪切、移走甚至删掉
    let selection: [URL]

    init(scene: MenuScene, config: AppConfig, availableFolders: [FolderItem]? = nil,
         cut: CutSummary? = nil, selectionID: String? = nil, canDeleteForever: Bool? = nil,
         undoTitle: String? = nil, undoID: String? = nil,
         folder: URL? = nil, selection: [URL] = []) {
        self.scene = scene
        self.config = config
        self.availableFolders = availableFolders
        self.cut = cut
        self.selectionID = selectionID
        self.canDeleteForever = canDeleteForever ?? !selection.contains(where: \.hasDirectoryPath)
        self.undoTitle = undoTitle
        self.undoID = undoID
        self.folder = folder
        self.selection = selection
    }

    var newFileFolder: URL? { selection.count <= 1 ? workingFolder : nil }

    /// 右键单个文件夹就是它自己，其余情况是选中项所在的文件夹
    private(set) lazy var workingFolder: URL? = {
        guard scene == .items else { return folder }
        return Self.workingFolder(selection: selection, fallback: folder)
    }()

    static func workingFolder(selection: [URL], fallback: URL?) -> URL? {
        if selection.count == 1, isFolder(selection[0]) { return selection[0] }
        return selection.first?.deletingLastPathComponent() ?? fallback
    }

    fileprivate lazy var media = MediaFileClassifier.grouped(selection)
    fileprivate lazy var usableFolders = availableFolders ?? config.orderedFoldersForQuickAccess()

    /// 只遍历一次选区。按完整路径分量查找，避免把 /Work 和 /Workshop 当成父子目录。
    fileprivate lazy var destinations: [FolderItem] = {
        guard !selection.isEmpty, !usableFolders.isEmpty else { return [] }
        if selection.count == 1 {
            let path = selection[0].path
            let prefix = path + "/"
            return usableFolders.filter { $0.path != path && !$0.path.hasPrefix(prefix) }
        }
        let paths = Set(selection.lazy.map(\.path))
        return usableFolders.filter { folder in
            var candidate = folder.path[...]
            while !candidate.isEmpty {
                if paths.contains(String(candidate)) { return false }
                guard let slash = candidate.lastIndex(of: "/") else { break }
                candidate = candidate[..<slash]
            }
            return true
        }
    }()

    /// .app 之类看起来是一个文件的包不算文件夹
    static func isFolder(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        return values?.isDirectory == true && values?.isPackage != true
    }
}

/// 菜单里的一行
struct MenuEntry {
    var title: String
    var icon: NSImage
    /// 有子菜单的行没有动作
    var action: ActionInfo?
    var submenu: [MenuEntry] = []

    init(_ title: String, _ icon: NSImage, _ action: ActionInfo) {
        self.title = title
        self.icon = icon
        self.action = action
    }

    init(_ title: String, _ icon: NSImage, submenu: [MenuEntry]) {
        self.title = title
        self.icon = icon
        self.submenu = submenu
    }
}

/// 右键菜单里有什么。真正的右键菜单和设置里的预览都从这里取，所以两边永远一致。
enum MenuCatalog {
    /// 设置里对一项功能的叫法
    static func name(of module: String) -> String {
        switch module {
        case "newFile": return L10n.text("新建文件")
        case "openTerminal": return L10n.text("用终端打开")
        case "openEditor": return L10n.text("用编辑器打开")
        case "batchRename": return L10n.text("批量改名")
        case "media": return L10n.text("图片和 PDF")
        case "delivery": return L10n.text("交付清单")
        case "compress": return L10n.text("压缩 / 解压")
        case "copyFile": return L10n.text("复制文件")
        case "moveTo": return L10n.text("移动到")
        case "copyTo": return L10n.text("复制到")
        case "cutPaste": return L10n.text("剪切 / 粘贴")
        case "undo": return L10n.text("撤销上一步")
        case "delete": return L10n.text("移到废纸篓 / 彻底删除")
        case "quickFolders": return L10n.text("常用目录")
        case "tools": return L10n.text("小工具")
        default: return module
        }
    }

    /// 这项功能会不会出现在这种场合的菜单里
    static func appears(_ module: String, in scene: MenuScene) -> Bool {
        switch module {
        case "newFile", "openTerminal", "openEditor", "cutPaste", "undo", "tools", "delivery": return true
        case "quickFolders": return scene == .background
        default: return scene == .items
        }
    }

    /// 一项功能在菜单里占的行（可能是零行、一行或两行）。不管开关，开关由调用方判断
    static func entries(for module: String, in context: MenuContext) -> [MenuEntry] {
        guard appears(module, in: context.scene) else { return [] }
        switch module {
        case "newFile": return newFile(context)
        case "openTerminal": return openTerminal(context)
        case "openEditor": return openEditor(context)
        case "batchRename": return batchRename(context)
        case "media": return media(context)
        case "delivery":
            let add = !context.selection.isEmpty
            guard !add || !context.media.images.isEmpty || !context.media.pdfs.isEmpty else { return [] }
            let title = add ? L10n.text("加入交付清单") : L10n.text("打开交付清单…")
            return [MenuEntry(title, MenuIconFactory.functionIcon("delivery"),
                              ActionInfo(kind: .delivery, urls: context.selection))]
        case "compress": return compress(context)
        case "copyFile": return copyFile(context)
        case "moveTo": return moveTo(context)
        case "copyTo": return copyTo(context)
        case "cutPaste": return cutPaste(context)
        case "undo": return undo(context)
        case "delete": return delete(context)
        case "quickFolders": return quickFolders(context)
        case "tools": return tools(context)
        default: return []
        }
    }

    // MARK: - 各功能

    private static func newFile(_ context: MenuContext) -> [MenuEntry] {
        guard let folder = context.newFileFolder else { return [] }
        return parent(L10n.text("新建文件"), "newFile", context.config.templates.filter(\.isEnabled).map {
            MenuEntry($0.title, MenuIconFactory.templateIcon(ext: $0.ext),
                      ActionInfo(kind: .newFile, payload: $0.id, urls: [folder]))
        })
    }

    private static func openTerminal(_ context: MenuContext) -> [MenuEntry] {
        guard let folder = context.workingFolder else { return [] }
        let items = apps("terminal", context, urls: [folder])
        // 如果只有 1 个可用终端，直接一级展示；多个时置顶主力并在子菜单展示
        if items.count == 1 {
            let only = items[0]
            return [MenuEntry(L10n.text("用 %@ 打开", only.title), only.icon, only.action!)]
        }
        return parent(L10n.text("用终端打开"), "openTerminal", items)
    }

    private static func openEditor(_ context: MenuContext) -> [MenuEntry] {
        let urls = context.scene == .items ? context.selection : [context.folder].compactMap { $0 }
        guard !urls.isEmpty else { return [] }
        let items = apps("editor", context, urls: urls)
        if items.count == 1 {
            let only = items[0]
            return [MenuEntry(L10n.text("用 %@ 打开", only.title), only.icon, only.action!)]
        }
        return parent(L10n.text("用编辑器打开"), "openEditor", items)
    }

    private static func apps(_ category: String, _ context: MenuContext, urls: [URL]) -> [MenuEntry] {
        let enabled = context.config.openInApps.filter { $0.isEnabled && $0.category == category }
        // 取图标时已经核实安装状态，不再为选择主力应用重复查询 Launch Services。
        var installed = enabled.compactMap { app -> (app: OpenInApp, icon: NSImage)? in
            guard let icon = MenuIconFactory.appIcon(bundleID: app.bundleID) else { return nil }
            return (app, icon)
        }
        if let primary = context.config.primaryApp(category: category, among: installed.map(\.app)),
           let index = installed.firstIndex(where: { $0.app.id == primary.id }), index != 0 {
            let first = installed.remove(at: index)
            installed.insert(first, at: 0)
        }
        return installed.map { app, icon in
            MenuEntry(app.name, icon, ActionInfo(kind: .openIn, payload: app.id, urls: urls))
        }
    }

    private static func batchRename(_ context: MenuContext) -> [MenuEntry] {
        guard !context.selection.isEmpty else { return [] }
        return [MenuEntry(L10n.text("批量改名…"), MenuIconFactory.functionIcon("batchRename"),
                          ActionInfo(kind: .batchRename, urls: context.selection))]
    }

    private static func media(_ context: MenuContext) -> [MenuEntry] {
        let imgs = context.media.images
        let pdfs = context.media.pdfs
        var sub: [MenuEntry] = []
        if !imgs.isEmpty {
            for preset in ImageProcessPreset.allCases {
                let req = ImageConvertRequest(preset: preset)
                let icon = preset == .compressStandard || preset == .compressSmall
                    ? MenuIconFactory.symbol("arrow.down.right.and.arrow.up.left", MenuIconFactory.purple)
                    : MenuIconFactory.symbol("photo", MenuIconFactory.indigo)
                sub.append(MenuEntry(preset.title, icon,
                                     ActionInfo(kind: .convertImages, payload: req.encodedPayload(), urls: imgs)))
            }
        }
        if pdfs.count >= 2 {
            sub.append(MenuEntry(L10n.text("合并为一份 PDF（%@ 份）", pdfs.count),
                                 MenuIconFactory.symbol("doc.on.doc", MenuIconFactory.purple),
                                 ActionInfo(kind: .mergePDFs, urls: pdfs)))
        }
        return parent(L10n.text("图片和 PDF"), "media", sub)
    }

    private static func compress(_ context: MenuContext) -> [MenuEntry] {
        let urls = context.selection
        guard !urls.isEmpty else { return [] }
        var entries = [MenuEntry(L10n.text("压缩为 ZIP"), MenuIconFactory.functionIcon("compress"),
                                 ActionInfo(kind: .compress, urls: urls))]
        let archives = context.media.zips
        if !archives.isEmpty {
            entries.append(MenuEntry(L10n.text("解压到文件夹"), MenuIconFactory.symbol("archivebox", MenuIconFactory.orange),
                                     ActionInfo(kind: .extract, urls: archives)))
        }
        return entries
    }

    private static func copyFile(_ context: MenuContext) -> [MenuEntry] {
        guard !context.selection.isEmpty else { return [] }
        return [MenuEntry(L10n.text("复制文件"), MenuIconFactory.functionIcon("copyFile"),
                          ActionInfo(kind: .copyFile, urls: context.selection))]
    }

    private static func moveTo(_ context: MenuContext) -> [MenuEntry] {
        // 本来就在里面的文件夹不用再列出来；前 2 项按近期使用置顶
        var folders = context.destinations
        if let parent = context.selection.first?.deletingLastPathComponent().path,
           folders.contains(where: { $0.path == parent }),
           context.selection.dropFirst().allSatisfy({ $0.deletingLastPathComponent().path == parent }) {
            folders.removeAll { $0.path == parent }
        }
        return parent(L10n.text("移动到"), "moveTo", rows(folders, .moveTo, context.selection))
    }

    private static func copyTo(_ context: MenuContext) -> [MenuEntry] {
        parent(L10n.text("复制到"), "copyTo", rows(context.destinations, .copyTo, context.selection))
    }

    private static func quickFolders(_ context: MenuContext) -> [MenuEntry] {
        parent(L10n.text("常用目录"), "quickFolders", rows(context.usableFolders, .openFolder, []))
    }

    private static func rows(_ folders: [FolderItem], _ kind: ActionKind, _ urls: [URL]) -> [MenuEntry] {
        folders.map {
            MenuEntry($0.name, MenuIconFactory.symbol("folder.fill", MenuIconFactory.folderBlue),
                      ActionInfo(kind: kind, payload: $0.path, urls: urls))
        }
    }

    private static func cutPaste(_ context: MenuContext) -> [MenuEntry] {
        var entries: [MenuEntry] = []
        if !context.selection.isEmpty {
            entries.append(MenuEntry(L10n.text("剪切"), MenuIconFactory.functionIcon("cutPaste"),
                                     ActionInfo(kind: .cut, urls: context.selection)))
        }
        if let cut = context.cut {
            if cut.movable > 0, let folder = context.workingFolder {
                entries.append(MenuEntry(L10n.text("粘贴到此处（%@ 项）", cut.movable),
                                         MenuIconFactory.symbol("arrow.down.doc", MenuIconFactory.green),
                                         ActionInfo(kind: .pasteHere, payload: cut.id, urls: [folder])))
            }
            entries.append(MenuEntry(L10n.text("取消剪切"), MenuIconFactory.symbol("arrow.uturn.backward", MenuIconFactory.gray),
                                     ActionInfo(kind: .cancelCut, payload: cut.id)))
        }
        return entries
    }

    private static func undo(_ context: MenuContext) -> [MenuEntry] {
        guard let title = context.undoTitle, !title.isEmpty else { return [] }
        return [MenuEntry(L10n.text("撤销：%@", title), MenuIconFactory.functionIcon("undo"),
                          ActionInfo(kind: .undo, payload: context.undoID))]
    }

    private static func delete(_ context: MenuContext) -> [MenuEntry] {
        guard !context.selection.isEmpty else { return [] }
        let trash = MenuEntry(L10n.text("移到废纸篓"), MenuIconFactory.functionIcon("delete"),
                              ActionInfo(kind: .trash, urls: context.selection))
        guard context.canDeleteForever else { return [trash] }
        return [trash, MenuEntry(L10n.text("彻底删除…"), MenuIconFactory.symbol("trash.slash", MenuIconFactory.red),
                                 ActionInfo(kind: .deleteForever, urls: context.selection))]
    }

    private static func tools(_ context: MenuContext) -> [MenuEntry] {
        let blue = MenuIconFactory.blue, gray = MenuIconFactory.gray
        let showHidden = MenuEntry(L10n.text("切换显示隐藏文件"), MenuIconFactory.symbol("eye", MenuIconFactory.orange),
                                   ActionInfo(kind: .toggleHidden))
        let targets = context.scene == .background ? [context.folder].compactMap { $0 } : context.selection
        let copyPathEntries: [MenuEntry] = targets.isEmpty ? [] : [
            MenuEntry(context.scene == .background ? L10n.text("复制此文件夹路径") : L10n.text("复制路径"),
                      MenuIconFactory.symbol("link", blue),
                      submenu: PathCopyFormat.allCases.map { fmt in
                          MenuEntry(fmt.title, MenuIconFactory.symbol("link", blue),
                                    ActionInfo(kind: .copyPathFormatted, payload: fmt.rawValue, urls: targets))
                      }),
        ]
        if context.scene == .background {
            let info = targets.isEmpty ? [] : [
                MenuEntry(L10n.text("此文件夹的信息"), MenuIconFactory.symbol("info.circle", blue),
                          ActionInfo(kind: .fileInfo, urls: targets)),
            ]
            return parent(L10n.text("小工具"), "tools", copyPathEntries + info + [showHidden])
        }
        guard !targets.isEmpty else { return parent(L10n.text("小工具"), "tools", [showHidden]) }
        return parent(L10n.text("小工具"), "tools", copyPathEntries + [
            MenuEntry(L10n.text("复制文件名"), MenuIconFactory.symbol("textformat", gray), ActionInfo(kind: .copyName, urls: targets)),
            showHidden,
            MenuEntry(L10n.text("选中项信息"), MenuIconFactory.symbol("info.circle", blue), ActionInfo(kind: .fileInfo, urls: targets)),
            MenuEntry(L10n.text("隐藏/取消隐藏选中项"), MenuIconFactory.symbol("eye.slash", gray),
                      ActionInfo(kind: .toggleHiddenItem, urls: targets)),
        ])
    }

    private static func parent(_ title: String, _ module: String, _ submenu: [MenuEntry]) -> [MenuEntry] {
        submenu.isEmpty ? [] : [MenuEntry(title, MenuIconFactory.functionIcon(module), submenu: submenu)]
    }
}
