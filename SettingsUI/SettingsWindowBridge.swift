import AppKit
import SwiftUI

/// C ABI 导出：主 App 在打开设置或批量改名时通过 dlopen/dlsym 调用，
/// 使 SwiftUI 及其依赖框架在启动时不加载（窗口关闭后主 App 保持约 20 MB 小内存）。
@_cdecl("src_createSettingsWindow")
public func createSettingsWindow() -> UnsafeMutableRawPointer {
    buildSettingsWindow(initialPane: Pane.initial)
}

@_cdecl("src_createSettingsWindowForPane")
public func createSettingsWindowForPane(_ paneName: UnsafePointer<CChar>) -> UnsafeMutableRawPointer {
    let raw = String(cString: paneName)
    let pane = Pane(rawValue: raw) ?? Pane.initial
    return buildSettingsWindow(initialPane: pane)
}

private func buildSettingsWindow(initialPane: Pane) -> UnsafeMutableRawPointer {
    let model = ConfigModel()
    let host = NSHostingController(rootView: SettingsView(initialPane: initialPane, model: model))
    let window = NSWindow(contentViewController: host)
    window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
    window.title = L10n.text("超右设置")
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    window.tabbingMode = .disallowed
    window.isReleasedWhenClosed = false
    window.minSize = NSSize(width: 616, height: 500)
    window.setContentSize(NSSize(width: 820, height: 584))
    window.center()
    window.setFrameAutosaveName("超右设置v3")
    return Unmanaged.passRetained(window).toOpaque()
}

/// S2 批量改名工作台窗口导出
@_cdecl("src_createBatchRenameWindow")
public func createBatchRenameWindow(_ pathsJSON: UnsafePointer<CChar>) -> UnsafeMutableRawPointer {
    L10n.apply(ConfigStore.load().language)
    let json = String(cString: pathsJSON)
    let paths = (try? JSONDecoder().decode([String].self, from: Data(json.utf8))) ?? []
    let urls = paths.map { URL(fileURLWithPath: $0) }

    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 740, height: 536),
        styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
        backing: .buffered,
        defer: false
    )
    window.title = L10n.text("批量改名")
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    window.tabbingMode = .disallowed
    window.isReleasedWhenClosed = false
    window.minSize = NSSize(width: 608, height: 510)

    let view = BatchRenameWindowView(urls: urls) { [weak window] in
        window?.close()
    }
    window.contentViewController = NSHostingController(rootView: view)
    window.setContentSize(NSSize(width: 740, height: 536))
    window.center()
    return Unmanaged.passRetained(window).toOpaque()
}
