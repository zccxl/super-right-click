import Foundation

/// 内置文件模板内容。docx/xlsx/pptx 为最小合法 OOXML 包（已用 LibreOffice 验证），以 base64 资源内嵌。
enum TemplateContent {
    static func data(for key: String?) -> Data? {
        switch key {
        case "txt":
            return Data()
        case "md":
            return Data(L10n.text("# 标题\n\n").utf8)
        case "rtf":
            return Data("{\\rtf1\\ansi\\deff0{\\fonttbl{\\f0 Helvetica;}}\n\\f0\\fs24 \n}\n".utf8)
        case "docx", "xlsx", "pptx":
            return embedded(key!)
        default:
            return nil
        }
    }

    private static func embedded(_ name: String) -> Data? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "b64"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return Data(base64Encoded: text.replacingOccurrences(of: "\n", with: ""))
    }
}
