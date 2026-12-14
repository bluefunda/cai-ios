import Foundation

// MARK: - Picker choices
// What the request forms' pickers offer, as the web lists them: no archived projects and
// no inactive users. A value a picker already holds (an existing request's project, owner
// or assignee) is kept even so, so editing never shows a blank picker.

extension Array where Element == RQProject {
    /// The projects a Project picker offers: those not archived, plus any in `keeping`.
    func pickable(keeping ids: [String?] = []) -> [RQProject] {
        filter { !$0.isArchived || ids.contains($0.id) }
    }
}

extension Array where Element == UserOption {
    /// The users an owner or assignee picker offers: active ones, plus any in `keeping`.
    func pickable(keeping ids: [String?] = []) -> [UserOption] {
        filter { $0.isActive || ids.contains($0.id) }
    }
}

extension StageOwnerChoice {
    /// A stage owner picker's choices: the team's members, or every user without a team.
    /// Only active people are offered (a member the users list marks inactive is hidden
    /// too), plus any in `keeping`.
    static func choices(team: RQAdminTeam?, users: [UserOption], keeping ids: [String?] = []) -> [StageOwnerChoice] {
        guard let team else {
            return users.pickable(keeping: ids).map { StageOwnerChoice(id: $0.id, name: $0.name) }
        }
        let inactive = Set(users.filter { !$0.isActive }.map(\.id))
        return team.members
            .filter { ($0.isActive && !inactive.contains($0.id)) || ids.contains($0.id) }
            .map { StageOwnerChoice(id: $0.id, name: $0.name) }
    }
}
