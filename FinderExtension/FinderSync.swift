import AppKit
import FinderSync

class FinderSync: FIFinderSync {
    override init() {
        super.init()
        watchAllVolumes()
        ExtensionState.shared.start()
    }

    /// 右键菜单要在任何目录都可用。"/" 只管启动磁盘，外接磁盘和磁盘映像要逐个加上
    private func watchAllVolumes() {
        func update() {
            let mounted = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil,
                                                                options: [.skipHiddenVolumes]) ?? []
            FIFinderSyncController.default().directoryURLs = Set(mounted).union([URL(fileURLWithPath: "/")])
        }
        update()
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { _ in update() }
        }
    }

    override func menu(for menuKind: FIMenuKind) -> NSMenu {
        let state = ExtensionState.shared
        let controller = FIFinderSyncController.default()
        let isItems = menuKind == .contextualMenuForItems
        // 右键空白处时，访达可能把当前文件夹也报成选中项。
        let selection = isItems ? controller.selectedItemURLs() ?? [] : []
        let target = controller.targetedURL()
        let folder = MenuContext.workingFolder(selection: selection, fallback: target)
        let id = UUID().uuidString
        state.refresh(selection: selection, folder: folder, id: id)
        return MenuBuilder.build(
            MenuContext(scene: isItems ? .items : .background,
                        config: state.config,
                        availableFolders: state.menuFolders,
                        cut: state.cut, selectionID: id, canDeleteForever: state.canDeleteForever,
                        undoTitle: state.undoTitle, undoID: state.undoID,
                        folder: target, selection: selection),
            target: self
        )
    }

    @objc func handleMenuItem(_ sender: NSMenuItem) {
        ExtensionState.shared.runAction(tag: sender.tag)
    }
}
