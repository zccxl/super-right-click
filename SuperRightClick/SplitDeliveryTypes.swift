import Foundation

enum DeliveryAudience: String, CaseIterable, Hashable {
    case external, team

    var title: String {
        switch self {
        case .external: return L10n.text("对外版")
        case .team: return L10n.text("内部版")
        }
    }
}

struct DeliveryPart: Equatable {
    var name: String
    var limitMB: String
    var compress = true
    var order: [UUID] = []
    var attachments = Set<UUID>()

    var assigned: Bool { !order.isEmpty }
}

struct SplitDeliveryDraft {
    var items: [DeliveryItem]
    var restricted = Set<UUID>()
    var external = DeliveryPart(name: L10n.text("对外材料"), limitMB: "5")
    var team = DeliveryPart(name: L10n.text("内部材料"), limitMB: "5")
    var acknowledged = false

    subscript(_ audience: DeliveryAudience) -> DeliveryPart {
        get { audience == .external ? external : team }
        set {
            if audience == .external { external = newValue } else { team = newValue }
        }
    }
}

struct PartReview {
    var review = DeliveryReview()
    var materialIssues: [String] = []
    var configurationError: String?
    var privacy: [UUID: [String]] = [:]
    var warnings: [String] = []
    var estimate: Int64 = 0
    var limit: Int64?
    var changed = true
    var lastURL: URL?
    var lastBytes: Int64?

    var issues: [String] {
        guard let configurationError else { return materialIssues }
        return [configurationError] + materialIssues
    }
}

struct SplitDeliveryState {
    let reviewID = UUID()
    var draft = SplitDeliveryDraft(items: [])
    var parts: [DeliveryAudience: PartReview] = [:]
    var privacyCheck = SplitPrivacy()
    var busy = false
    var checking = false
    var progress: Double?
    var message = ""
    var isError = false
    var canUndo = false

    var needsAcknowledgment: Bool {
        guard draft.external.assigned, let external = parts[.external] else { return false }
        return external.changed && !external.warnings.isEmpty
    }

    var canExport: Bool {
        guard !busy, !checking, !needsAcknowledgment || draft.acknowledged else { return false }
        let active = DeliveryAudience.allCases.filter { draft[$0].assigned }
        return active.contains { parts[$0]?.changed == true }
            && active.allSatisfy { parts[$0]?.issues.isEmpty == true }
    }
}

enum SplitDeliveryAction {
    case assign(UUID, DeliveryAudience, Bool)
    case restrict(UUID, Bool)
    case attach(UUID, DeliveryAudience, Bool)
    case move(UUID, DeliveryAudience, Int)
    case configure(DeliveryAudience, name: String, limitMB: String, compress: Bool)
    case acknowledge(Bool)
    case check
    case export(URL)
    case cancel
    case reveal(URL)
    case undo
}

/// 每个分件的目录中包含合并后的 PDF 及用户指定的单独附件。
struct SplitOutput {
    let url: URL
    let bytes: Int64
    let snapshot: FileSnapshot
}

struct SplitExport {
    let folder: FileOps.Output
    let outputs: [DeliveryAudience: SplitOutput]
}
