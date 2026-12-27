import AppKit

/// 把菜单目录里的内容变成访达能显示的菜单
enum MenuBuilder {
    static func build(_ context: MenuContext, target: AnyObject) -> NSMenu {
        ExtensionState.shared.beginMenu(selectionID: context.selectionID)
        let menu = NSMenu()
        // 按用户排的顺序依次添加，各功能连续排列（不加内部分隔符）
        for module in context.config.moduleOrder where context.config.modules[module] {
            for entry in MenuCatalog.entries(for: module, in: context) {
                menu.addItem(item(for: entry, target))
            }
        }
        return menu
    }

    private static func item(for entry: MenuEntry, _ target: AnyObject) -> NSMenuItem {
        let item = NSMenuItem(title: entry.title, action: nil, keyEquivalent: "")
        item.image = entry.icon
        // 撤销标题可能很长，悬停时给出完整文案
        item.toolTip = entry.title
        if let action = entry.action {
            item.action = #selector(FinderSync.handleMenuItem(_:))
            item.target = target
            // 自定义对象传不过访达的 XPC，只有 tag 能原样带回来，凭它找回动作
            item.tag = ExtensionState.shared.registerAction(action)
        } else {
            let submenu = NSMenu()
            entry.submenu.forEach { submenu.addItem(self.item(for: $0, target)) }
            item.submenu = submenu
        }
        return item
    }
}
