import Foundation

// MARK: - Change request status and the GitHub merge
// A change request's status, including a GitHub merge's outcomes. A template's GitHub
// merge step (cai#404): approving it merges the request's linked pull requests. The
// request is approved while the merge runs, then moves to the next step (or completed),
// or is failed with a reason while the merge step stays current.

/// The full real status vocabulary, confirmed against trm's own Kanban board keys
/// (changeRequestHome.js's `taskList` state: blocked/planned/inprogress/completed) and its
/// list-view label mapping — only four values exist on the wire, not the larger guessed set
/// this used to carry.
enum ChangeRequestStatus: Hashable {
    case blocked
    case planned
    case inProgress
    case completed
    /// Anything the wire sends that doesn't match a known case — displayed as-is rather
    /// than silently dropped or crashing decode.
    case other(String)

    /// Matches trm's own Kanban column order (changeRequestHome.js's `taskList` state).
    static var allCases: [ChangeRequestStatus] {
        [.blocked, .planned, .inProgress, .completed]
    }

    init(raw: String) {
        let normalized = raw.lowercased()
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: " ", with: "")
        switch normalized {
        case "blocked": self = .blocked
        case "planned": self = .planned
        case "inprogress", "progress": self = .inProgress
        case "completed", "complete": self = .completed
        // A merge's two outcomes (RequestsMergeModels.swift), in one spelling for filters.
        case "approved", "failed": self = .other(normalized)
        default: self = .other(raw)
        }
    }

    /// The exact wire value — used to build server-side filter query params
    /// (matches trm's own lowercase, no-separator status strings).
    var rawValue: String {
        switch self {
        case .blocked: return "blocked"
        case .planned: return "planned"
        case .inProgress: return "inprogress"
        case .completed: return "completed"
        case .other(let raw): return raw
        }
    }

    /// Matches trm's own list-view label mapping exactly: `inprogress` → "In Progress",
    /// everything else shown as-is with CSS `text-transform: capitalize`.
    var displayName: String {
        switch self {
        case .blocked: return "Blocked"
        case .planned: return "Planned"
        case .inProgress: return "In Progress"
        case .completed: return "Completed"
        case .other(let raw): return raw.isBlank ? "Unknown" : raw.capitalized
        }
    }
}

extension ChangeRequestStatus {
    /// A request at its template's GitHub merge step whose approval is merging the linked
    /// pull requests (trm-backend-go CrStatusApproved).
    static let approved = ChangeRequestStatus.other("approved")
    /// A request whose merge failed; it stays at its merge step until retried.
    static let failed = ChangeRequestStatus.other("failed")

    /// The list's status chips: the board's columns, then a merge's two outcomes (the
    /// web's FILTER_STATUSES).
    static var filterCases: [ChangeRequestStatus] { allCases + [.approved, .failed] }

    /// The board column a request shows in: approved (merging) and failed have no column
    /// of their own and show under In progress, each with its own pill on the card (the
    /// web's BOARD_COLUMN_OF). Every other status is its own column (or Other).
    var boardColumn: ChangeRequestStatus {
        self == .approved || self == .failed ? .inProgress : self
    }

    /// True for a status that sits in another status's board column.
    var hasBorrowedBoardColumn: Bool { boardColumn != self }
}

/// One step of the envelope's `templateData.workflow`: only what tells the merge step
/// apart, its order and type.
struct ChangeRequestTemplateStep: Decodable {
    let order: Int?
    let type: String?
}

extension ChangeRequest {
    /// Whether the request is at its merge step: from the workflow's current step when
    /// there is one, else from the template's merge step and the current stage (the web's
    /// isAtMergeStep). Approved (merging) and failed both leave the merge step current.
    func isAtMergeStep(workflow: RQWorkflow?) -> Bool {
        if let step = workflow?.currentStep { return step.isMergeStep }
        guard let mergeStepOrder, let currentStage else { return false }
        return currentStage.order == mergeStepOrder
    }

    /// The order of the template's merge step, or its position when it has no order.
    static func mergeStepOrder(_ steps: [ChangeRequestTemplateStep]) -> Int? {
        guard let index = steps.firstIndex(where: { $0.type == RQTemplateStage.mergeStepType }) else { return nil }
        return steps[index].order.flatMap { $0 > 0 ? $0 : nil } ?? index + 1
    }

    /// The first reason that isn't blank (failureReason, statusReason, then mergeError).
    static func firstReason(_ reasons: [String?]) -> String? {
        reasons.lazy.compactMap { $0 }.first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
}
