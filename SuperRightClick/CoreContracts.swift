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

    /// 只打开预览或选择界面，确认前不改动任何文件。读取访达期间只有这些键可以先按。
    var opensPreview: Bool {
        switch self {
        case .q, .w, .r, .s, .f, .g, .c: return true
        case .e, .t, .a, .d, .z, .x, .v, .b: return false
        }
    }

    /// 和访达选中项无关，读取期间或读取失败后都能直接用
    var worksWithoutSelection: Bool { self == .z || self == .b }
}

/// 读取访达期间记下的预览，只保留最后一个。会改动文件的操作一律不延后执行。
enum PendingPreview: Equatable {
    case key(QuickKey)
    case search(String)
    case delivery
}

/// 没读到访达选中项的原因。哪一种都不能当成「空白处」。
enum FinderReadFailure: Equatable {
    case permissionDenied, timedOut, unreadable
}

/// 快捷面板异步读取到的访达上下文快照
struct QuickPanelContext {
    enum SelectionKind {
        case images, pdfs, zips, other
    }

    enum PasteState: Equatable {
        case nothingCut
        /// 旧版留下的记录没有编号，无法核对
        case needsRecut
        case alreadyHere
        case ready(Int)
    }

    private struct Media {
        let kind: SelectionKind
        let images: [URL]
        let pdfs: [URL]

        init(_ urls: [URL]) {
            let groups = MediaFileClassifier.grouped(urls)
            images = groups.images
            pdfs = groups.pdfs
            if urls.isEmpty { kind = .other }
            else if images.count == urls.count { kind = .images }
            else if pdfs.count == urls.count { kind = .pdfs }
            else if groups.zips.count == urls.count { kind = .zips }
            else { kind = .other }
        }
    }

    var generation: UInt64
    var isLoading: Bool
    var timedOut: Bool
    /// timedOut 为 true 时说明具体原因
    var readFailure: FinderReadFailure? = nil
    // 标题、推荐键和各键的可用状态共用一次分类。
    var selection: [URL] {
        didSet { media = Media(selection) }
    }
    private var media: Media
    /// 选区身份编号，随移动、复制、剪切、删除和粘贴传回主程序核对
    var selectionID: String? = nil
    var canDeleteForever = false
    var needsRecut = false
    var folder: URL?
    var totalBytes: Int64?
    var config: AppConfig
    var cutPaths: [String]
    var undoTitle: String?
    var undoID: String?
    /// 剪切记录的编号，粘贴和取消剪切时传回核对
    var cutID: String? = nil
    /// 剪切的文件里有几项可以移到当前文件夹，nil 表示没有算
    var movableCutCount: Int? = nil
    var cutCount: Int = 0

    init(generation: UInt64, isLoading: Bool, timedOut: Bool, selection: [URL], folder: URL?,
         totalBytes: Int64?, config: AppConfig, cutPaths: [String], undoTitle: String?, undoID: String? = nil) {
        self.generation = generation
        self.isLoading = isLoading
        self.timedOut = timedOut
        self.selection = selection
        self.media = Media(selection)
        self.folder = folder
        self.totalBytes = totalBytes
        self.config = config
        self.cutPaths = cutPaths
        self.undoTitle = undoTitle
        self.undoID = undoID
    }

    var isBlank: Bool { selection.isEmpty }
    var selectionKind: SelectionKind { media.kind }
    /// 选区里的图片和 PDF，保持访达中的顺序。混选时只处理这一部分，和右键菜单一致。
    var images: [URL] { media.images }
    var pdfs: [URL] { media.pdfs }

    var pasteState: PasteState {
        if cutCount <= 0 { return .nothingCut }
        if cutID == nil || needsRecut { return .needsRecut }
        if movableCutCount == 0 { return .alreadyHere }
        return .ready(movableCutCount ?? cutCount)
    }

    /// 单选文件夹时就是它自己。读取选区时已核实过类型并写进 URL，这里不再访问磁盘。
    var workingFolder: URL? {
        if selection.count == 1, selection[0].hasDirectoryPath { return selection[0] }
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
    var isChecking = false
}

/// 合并按钮和回车共用这一个判断
enum PDFMergeState: Equatable {
    case checking
    case tooFew
    case locked(Int)
    /// 打不开，或一页都没有
    case unreadable(Int)
    case ready(pages: Int)

    init(_ items: [PDFItemInfo]) {
        let locked = items.lazy.filter(\.isLocked).count
        let unreadable = items.lazy.filter { !$0.isLocked && $0.pageCount <= 0 }.count
        if items.count < 2 { self = .tooFew }
        else if items.contains(where: \.isChecking) { self = .checking }
        else if locked > 0 { self = .locked(locked) }
        else if unreadable > 0 { self = .unreadable(unreadable) }
        else { self = .ready(pages: items.reduce(0) { $0 + $1.pageCount }) }
    }

    var canMerge: Bool {
        if case .ready = self { return true }
        return false
    }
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
