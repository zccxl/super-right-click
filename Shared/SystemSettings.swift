import AppKit

/// 打开「系统设置」里对应的那一页
enum SystemSettings {
    enum Page: String {
        case filesAndFolders = "Privacy_FilesAndFolders"
        case fullDiskAccess = "Privacy_AllFiles"
        case accessibility = "Privacy_Accessibility"
        case automation = "Privacy_Automation"
    }

    static func open(_ page: Page) {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(page.rawValue)") else { return }
        NSWorkspace.shared.open(url)
    }
}
