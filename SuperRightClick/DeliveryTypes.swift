import Foundation

/// 一个材料位置可以暂时没有原件。只在当前进程保留引用，换件时沿用位置的 id。
struct DeliveryItem {
    let id = UUID()
    var label: String
    var required = true
    var included = true
    var url: URL?
    var expected: FileIdentity?
    var version: FileIdentity.Version?
}

struct DeliveryRow {
    var item: DeliveryItem
    var pages = 0
    var range: ClosedRange<Int>?
    var error: String?
    var warning: String?
    var change: String?
    var previousURL: URL?
}

struct DeliveryReview {
    var rows: [DeliveryRow] = []
    var removedItems: [DeliveryRow] = []
    var pageCount = 0
    var totalBytes: Int64 = 0
    var missingCount = 0
    var canExport: Bool {
        pageCount > 0 && !rows.contains { $0.error != nil }
    }
}

/// 审核与导出之间只传不可变快照，保持用户确认的顺序。
struct DeliveryInput {
    let url: URL
    let version: FileIdentity.Version
    let pages: Int
}

struct DeliveryExport {
    let output: FileOps.Output
    let pageCount: Int
    let bytes: Int64
    let compressed: Bool
}

struct DeliveryReceipt {
    let url: URL
    let pageCount: Int
    let bytes: Int64
    let compressed: Bool
    let undoID: String?
    let review: DeliveryReview
}

struct DeliveryViewState {
    var review = DeliveryReview()
    var fileName = L10n.text("交付材料.pdf")
    var limitMB = "5"
    var compress = true
    var busy = false
    var exportProgress: Double?
    var message = ""
    var isError = false
    var receipt: DeliveryReceipt?
    var canUndo = false
}

/// 窗口只发送用户意图，文件检查、后台导出和撤销由主程序串接。
enum DeliveryAction {
    case append([URL])
    case addRequirement
    case rename(UUID, String)
    case required(UUID, Bool)
    case include(UUID, Bool)
    case replace(UUID, URL)
    case move(UUID, Int)
    case remove(UUID)
    case resetFiles
    case clear
    case check
    case fileName(String)
    case limitMB(String)
    case compress(Bool)
    case export(URL)
    case cancelExport
    case reveal(URL)
    case undo
}
