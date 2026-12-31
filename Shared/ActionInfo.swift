import Foundation

enum ActionKind: String, Codable {
    case newFile           // payload: 模板 id, urls[0]: 目标目录
    case newFileNamed      // payload: 完整文件名（如 clean.py）, urls[0]: 目标目录（快捷面板 W 原位新建）
    case openIn            // payload: OpenInApp id, urls: 要打开的路径
    case moveTo            // payload: 目标目录路径, urls: 选中项
    case copyTo            // payload: 目标目录路径, urls: 选中项
    case cut               // urls: 选中项
    case pasteHere         // urls[0]: 目标目录
    case cancelCut
    case copyPath          // urls: 选中项（完整路径，兼容旧版）
    case copyPathFormatted // payload: PathCopyFormat.rawValue, urls: 选中项
    case copyName          // urls: 选中项
    case toggleHidden
    case openFolder        // payload: 目录路径
    case compress          // urls: 选中项 → 压缩为 ZIP
    case extract           // urls: zip 文件 → 解压
    case trash             // urls: 选中项 → 移到废纸篓
    case deleteForever     // urls: 选中项 → 彻底删除（二次确认）
    case copyFile          // urls: 选中项 → 复制文件本体
    case fileInfo          // urls: 选中项 → 数量/大小统计
    case toggleHiddenItem  // urls: 选中项 → 隐藏/取消隐藏
    case batchRename       // urls: 选中项 → 打开批量改名工作台
    case convertImages     // payload: JSON(ImageConvertRequest), urls: 图片文件
    case mergePDFs         // urls: 按合并顺序排列的 PDF 文件
    case delivery          // 有选区时追加到当前交付清单，空选区重新打开
    case undo              // 撤销上一步可撤销操作
}

/// 点一个菜单项或面板键要做的事
struct ActionInfo {
    let kind: ActionKind
    var payload: String?
    var urls: [URL] = []
    /// 绑定打开菜单或面板时的选区，与点击去重和剪切批次分别校验。
    var selectionID: String?
    /// 菜单或快捷面板显示时记录的目录。后台开始传输时还需核对同一份身份。
    var confirmedFolder: FolderProbe.Status.Identity?
}

struct CutSummary: Codable, Equatable {
    let id: String
    let count: Int
    let movable: Int
}

// MARK: - 本地通道上的消息（一行 JSON 一条）

struct ChannelRequest: Codable {
    enum Op: String, Codable {
        /// 取配置、剪切状态和当前可撤销标题
        case sync
        /// 大选区在后台登记，避免把文件路径放进限时的菜单同步请求。
        case prepareSelection
        /// 执行一个动作
        case action
    }
    var op: Op
    /// 每点一次菜单生成一个，重发时不变；主程序靠它保证同一次点击只执行一次
    var id: String?
    var kind: ActionKind?
    var payload: String?
    var paths: [String]?
    var selectionID: String?
    var folder: String?
    var confirmedFolder: FolderProbe.Status.Identity?
    /// 扩展上次完整收下的配置版本。目录身份、剪切和撤销仍每次同步。
    var configRevision: UUID?
}

struct ChannelResponse: Codable {
    var op: ChannelRequest.Op
    var config: AppConfig?
    var configRevision: UUID?
    /// 当前可撤销操作的简短标题（例如「移动 2 项到「归档·2026项目」」），无则为 nil
    var undoTitle: String?
    var undoID: String?
    var cutSummary: CutSummary?
    var canDeleteForever: Bool?
    var folderStatus: [String: FolderProbe.Status]?
}
