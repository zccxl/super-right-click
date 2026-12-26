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
        // 每次弹出前取一次最新配置（本机通道，不到 1 毫秒；取不到就用上次的），改了设置马上生效
        let state = ExtensionState.shared
        state.refresh()
        let controller = FIFinderSyncController.default()
        let isItems = menuKind == .contextualMenuForItems
        return MenuBuilder.build(
            MenuContext(scene: isItems ? .items : .background,
                        config: state.config,
                        availableFolders: state.menuFolders,
                        cutPaths: state.cutPaths,
                        undoTitle: state.undoTitle, undoID: state.undoID,
                        folder: controller.targetedURL(),
                        // 右键空白处时，访达可能把当前文件夹也报成「选中项」，不能当真
                        selection: isItems ? controller.selectedItemURLs() ?? [] : []),
            target: self
        )
    }

    @objc func handleMenuItem(_ sender: NSMenuItem) {
        ExtensionState.shared.runAction(tag: sender.tag)
    }
}
