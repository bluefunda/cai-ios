import Foundation

// MARK: - Request timeline
// A request's Timeline tab, as the web (detail/detailModel.js): the history entries and the
// comments together ("Nirmal added a comment"), newest first, "{user} {verb} {detail}" with
// readable field names. Columns the backend rewrites on every save are left out, and a
// completion the backend made itself (after the last approval) is shown, credited to the system.

struct RequestTimelineItem: Identifiable, Equatable {
    enum Kind: Equatable { case change, comment }

    let id: String
    let kind: Kind
    let userName: String
    let userImageURL: String?
    let verb: String
    let detail: String?
    let createdAt: Date?
    /// A status change's target, for the dot's color.
    let toStatus: String?
}

enum RequestTimeline {
    private static let systemFields: Set<String> = ["updatedBy", "updatedAt", "modifiedBy", "modifiedAt"]
    private static let fieldLabels: [String: String] = [
        "createdBy": "requester", "requestedBy": "requester", "assignedTo": "assignee", "severity": "priority",
        "shortDescription": "title", "requestType": "type", "projectId": "project", "ticketUrl": "ticket link",
        "archive": "archive"
    ]

    static func isSystemEntry(_ entry: ChangeRequestTimelineEntry) -> Bool {
        systemFields.contains(entry.fieldName ?? "")
    }

    /// "createdBy" -> "requester", "pullRequest" -> "pull request".
    static func fieldLabel(_ name: String?) -> String {
        guard let name, !name.isEmpty else { return "" }
        if let label = fieldLabels[name] { return label }
        return name.replacingOccurrences(of: "([a-z0-9])([A-Z])", with: "$1 $2", options: .regularExpression)
            .replacingOccurrences(of: "[_-]+", with: " ", options: .regularExpression)
            .lowercased()
    }

    static func verb(_ entry: ChangeRequestTimelineEntry) -> String { entry.actionVerb }

    static func detail(_ entry: ChangeRequestTimelineEntry, stages: [RQStage] = []) -> String? {
        switch entry.fieldName {
        case "status", "owner": return entry.actionDetail
        case "stage", "order":
            guard var name = entry.toStatus, !name.isEmpty else { return nil }
            if name.hasPrefix("stage-") { name = String(name.dropFirst("stage-".count)) }
            return stages.first {
                $0.description.caseInsensitiveCompare(name) == .orderedSame
                    || $0.statusCode.caseInsensitiveCompare(name) == .orderedSame
            }?.description ?? name
        default:
            let label = fieldLabel(entry.fieldName)
            return label.isEmpty ? nil : label
        }
    }

    /// Same moment: a status change is the result of the edits made with it (newest), and the
    /// creation entry is always the oldest.
    private static func rank(_ entry: ChangeRequestTimelineEntry) -> Int {
        entry.fieldName == "status" ? (entry.fromStatus == "created" ? 0 : 2) : 1
    }

    static func items(for request: ChangeRequest, comments: [RQComment]) -> [RequestTimelineItem] {
        let entries = request.timeline.enumerated().filter { !isSystemEntry($0.element) }
        var items: [(item: RequestTimelineItem, rank: Int, index: Int)] = entries.map { index, entry in
            (RequestTimelineItem(id: "t\(index)", kind: .change, userName: entry.userName ?? "Someone",
                                 userImageURL: nil, verb: verb(entry), detail: detail(entry, stages: request.stages),
                                 createdAt: entry.createdAt,
                                 toStatus: entry.fieldName == "status" ? entry.toStatus : nil),
             rank(entry), index)
        }
        for (index, comment) in comments.enumerated() where comment.createdAt != nil {
            items.append((RequestTimelineItem(id: "c\(comment.id)-\(index)", kind: .comment,
                                              userName: comment.authorName ?? "Someone", userImageURL: comment.authorImageURL,
                                              verb: "added a comment", detail: nil, createdAt: comment.createdAt,
                                              toStatus: nil), 1, index))
        }
        if let completion = completionItem(request, logged: entries.map(\.element)) {
            items.append((completion, 2, entries.count + 1))
        }
        return items.sorted { lhs, rhs in
            let left = lhs.item.createdAt ?? .distantPast, right = rhs.item.createdAt ?? .distantPast
            if left != right { return left > right }
            if lhs.rank != rhs.rank { return lhs.rank > rhs.rank }
            return lhs.index > rhs.index
        }.map(\.item)
    }

    /// The backend completes a request itself once its last step is approved and logs no
    /// entry; then one is shown, dated when the request was last updated.
    private static func completionItem(_ request: ChangeRequest, logged: [ChangeRequestTimelineEntry]) -> RequestTimelineItem? {
        guard request.status == .completed else { return nil }
        let hasCompletion = logged.contains {
            $0.fieldName == "status" && ChangeRequestStatus(raw: $0.toStatus ?? "") == .completed
        }
        guard !hasCompletion else { return nil }
        let newest = logged.compactMap(\.createdAt).max()
        let at: Date?
        if let updated = request.updatedAt, newest.map({ updated >= $0 }) ?? true { at = updated } else { at = newest }
        guard let at else { return nil }
        return RequestTimelineItem(id: "completed", kind: .change, userName: "System", userImageURL: nil, verb: "edited",
                                   detail: "status to completed", createdAt: at, toStatus: "completed")
    }
}
