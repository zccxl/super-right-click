import AppKit

/// 快捷面板左手 15 键（固定 3×5 排布，右手无需离开鼠标）
enum QuickKey: String, CaseIterable {
    // 第一排
    case q = "Q", w = "W", e = "E", r = "R", t = "T"
    // 第二排
    case a = "A", s = "S", d = "D", f = "F", g = "G"
    // 第三排
    case z = "Z", x = "X", c = "C", v = "V", b = "B"

    static let rows: [[QuickKey]] = [
        [.q, .w, .e, .r, .t],
        [.a, .s, .d, .f, .g],
        [.z, .x, .c, .v, .b],
    ]

    /// 对应 macOS 虚拟键码（用于物理键位路由，不受中文输入法干扰）
    static func from(keyCode: UInt16) -> QuickKey? {
        switch keyCode {
        case 12: return .q
        case 13: return .w
        case 14: return .e
        case 15: return .r
        case 17: return .t
        case 0: return .a
        case 1: return .s
        case 2: return .d
        case 3: return .f
        case 5: return .g
        case 6: return .z
        case 7: return .x
        case 8: return .c
        case 9: return .v
        case 11: return .b
        default: return nil
        }
    }
}

/// 快捷面板异步读取到的访达上下文快照
struct QuickPanelContext {
    enum SelectionKind {
        case images, pdfs, zips, other

        init(_ urls: [URL]) {
            if urls.isEmpty { self = .other }
            else if urls.allSatisfy(MediaFileClassifier.isImage) { self = .images }
            else if urls.allSatisfy(MediaFileClassifier.isPDF) { self = .pdfs }
            else if urls.allSatisfy(MediaFileClassifier.isZip) { self = .zips }
            else { self = .other }
        }
    }

    var generation: UInt64
    var isLoading: Bool
    var timedOut: Bool
    // 标题、推荐键和各键的可用状态共用一次分类，混选时不生成临时文件数组。
    var selection: [URL] {
        didSet { selectionKind = SelectionKind(selection) }
    }
    private(set) var selectionKind: SelectionKind
    var folder: URL?
    var totalBytes: Int64?
    var config: AppConfig
    var cutPaths: [String]
    var undoTitle: String?
    var undoID: String?

    init(generation: UInt64, isLoading: Bool, timedOut: Bool, selection: [URL], folder: URL?,
         totalBytes: Int64?, config: AppConfig, cutPaths: [String], undoTitle: String?, undoID: String? = nil) {
        self.generation = generation
        self.isLoading = isLoading
        self.timedOut = timedOut
        self.selection = selection
        self.selectionKind = SelectionKind(selection)
        self.folder = folder
        self.totalBytes = totalBytes
        self.config = config
        self.cutPaths = cutPaths
        self.undoTitle = undoTitle
        self.undoID = undoID
    }

    var isBlank: Bool { selection.isEmpty }

    var workingFolder: URL? {
        if selection.count == 1, MenuContext.isFolder(selection[0]) { return selection[0] }
        return selection.first?.deletingLastPathComponent() ?? folder
    }

    /// 棱光导引的目标键：图片/PDF → F，压缩包 → A，空白处 → W，其他选中项 → Q
    var recommendedKey: QuickKey {
        if timedOut { return .r }
        if isBlank { return .w }
        if selectionKind == .images || (selectionKind == .pdfs && selection.count >= 2) { return .f }
        if selectionKind == .zips { return .a }
        return .q
    }

    static func loading(generation: UInt64, config: AppConfig, cutPaths: [String], undoTitle: String?, undoID: String? = nil) -> QuickPanelContext {
        QuickPanelContext(generation: generation, isLoading: true, timedOut: false,
                          selection: [], folder: nil, totalBytes: nil,
                          config: config, cutPaths: cutPaths, undoTitle: undoTitle, undoID: undoID)
    }
}

/// 单张图片输出体积估算（供 S3 图片处理预览）
struct ImageEstimate: Equatable {
    var sourceURL: URL
    var outputName: String
    var originalBytes: Int64
    var estimatedBytes: Int64

    var savedBytes: Int64 { max(0, originalBytes - estimatedBytes) }
}

/// 单份 PDF 检查信息（供 S3 PDF 合并排序列表）
struct PDFItemInfo: Identifiable, Equatable {
    var id: URL { url }
    var url: URL
    var pageCount: Int
    var fileSize: Int64
    var isLocked: Bool
}

/// 正在运行的后台任务快照（菜单栏弹层与图标状态使用，无轮询，事件推送）
struct RunningJobSnapshot: Identifiable, Equatable {
    var id: Int
    var title: String
    var progress: Double? // 0.0...1.0，nil 表示不确定
}

enum FolderUsageKind {
    case move, copy, open
}

/// 内核引擎对 UI 层暴露的稳定契约（ActionServer.shared 实现）
protocol AppEngineProtocol: AnyObject {
    var runningJobs: [RunningJobSnapshot] { get }
    var undoTitle: String? { get }
    var cutPaths: [String] { get }
    /// 状态（运行任务 / 撤销栈 / 剪切板）变化时在主线程回调，驱动菜单栏零轮询更新
    var onStateChanged: (() -> Void)? { get set }

    func perform(_ action: ActionInfo)
    func performUndo(expectedID: String?, completion: ((Result<String, Problem>) -> Void)?)
    func readFinderContext(generation: UInt64, completion: @escaping (QuickPanelContext) -> Void)
    func inspectPDFs(_ urls: [URL], completion: @escaping ([PDFItemInfo]) -> Void)
    func estimateImages(_ urls: [URL], preset: ImageProcessPreset, quality: Double,
                        completion: @escaping ([ImageEstimate]) -> Void)
    func recordFolderUsage(_ path: String, kind: FolderUsageKind)
    func recordLastPathFormat(_ format: PathCopyFormat)
    func recordLastImageChoice(preset: ImageProcessPreset, quality: Double)
    func openBatchRename(urls: [URL])
    func openSettings(pane: String?)
}
