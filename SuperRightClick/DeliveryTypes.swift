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

/// 只有这次加入的文件和一个空位唯一匹配时，才提出补件建议。
struct DeliverySuggestion {
    let targetID: UUID
    let sourceID: UUID
    let fileName: String
    let label: String

    static func matches(in rows: [DeliveryRow], added: Set<UUID>) -> [DeliverySuggestion] {
        guard !added.isEmpty else { return [] }
        func key(_ text: String) -> String {
            text.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping.lowercased()
        }
        let empty = Dictionary(grouping: rows.filter { $0.item.url == nil }, by: { key($0.item.label) })
        guard !empty.isEmpty else { return [] }
        var choices: [DeliverySuggestion] = []
        var counts: [UUID: Int] = [:]
        for row in rows where added.contains(row.item.id) {
            guard let file = row.item.url, row.item.version != nil else { continue }
            let name = file.lastPathComponent
            let stem = file.deletingPathExtension().lastPathComponent
            let candidates = empty[key(name)] ?? empty[key(stem)] ?? []
            guard candidates.count == 1, let target = candidates.first?.item else { continue }
            counts[target.id, default: 0] += 1
            choices.append(DeliverySuggestion(targetID: target.id, sourceID: row.item.id,
                                              fileName: name, label: target.label))
        }
        return choices.filter { counts[$0.targetID] == 1 }
    }
}

struct DeliveryViewState {
    var review = DeliveryReview()
    var suggestion: DeliverySuggestion?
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
    case insert(Int, [URL])
    case acceptSuggestion
    case dismissSuggestion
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
    case split
    case fileName(String)
    case limitMB(String)
    case compress(Bool)
    case export(URL)
    case cancelExport
    case reveal(URL)
    case undo
}
