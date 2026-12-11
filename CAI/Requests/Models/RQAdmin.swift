import Foundation

// MARK: - Admin & Git models
// What trm's web admin screens (src/components/adminConfig/*) and Git screens
// (src/components/git/*) read, decoded leniently like the rest of the Requests models:
// a missing or mistyped field falls back instead of failing the whole list.

extension KeyedDecodingContainer {
    /// The value at `key`, or nil when it's missing, null or a different type.
    func lenient<T: Decodable>(_ key: Key) -> T? {
        (try? decodeIfPresent(T.self, forKey: key)) ?? nil
    }

    /// A string that may arrive as a number (ids do, depending on the table).
    func lenientString(_ key: Key) -> String? {
        if let string: String = lenient(key) { return string }
        if let int: Int = lenient(key) { return String(int) }
        return nil
    }

    /// A user's `status`: a bool, or text ("active" / "in-active"), read as the web does:
    /// false, or "in-active" / "inactive" / "false" / "disabled" (any case), is inactive.
    /// Missing or unreadable counts as active, so nobody is hidden by mistake.
    func lenientIsActive(_ key: Key) -> Bool {
        if let flag: Bool = lenient(key) { return flag }
        if let text: String = lenient(key) {
            return !["in-active", "inactive", "false", "disabled"].contains(text.lowercased())
        }
        return true
    }
}

/// `GET /user` row — User Management's list and detail, and Manage Teams' "Add User" list.
struct RQAdminUser: Identifiable, Decodable, Hashable {
    let id: String
    let name: String
    let email: String
    let firstName: String
    let lastName: String
    let department: String
    let role: String
    let isActive: Bool
    let teamNames: [String]
    /// Team ids, on the single-user (`?id=`) response.
    let teamIds: [String]
    let lastSeen: String?
    let profileImage: String?
    let workPlace: String

    private enum CodingKeys: String, CodingKey {
        case id, name, email, firstName, lastName, department, role, status, teamName, team, teams
        case lastSeen, profileImage, workPlace
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lenientString(.id) ?? ""
        name = c.lenient(.name) ?? ""
        email = c.lenient(.email) ?? ""
        firstName = c.lenient(.firstName) ?? ""
        lastName = c.lenient(.lastName) ?? ""
        department = c.lenient(.department) ?? ""
        role = c.lenient(.role) ?? ""
        isActive = c.lenientIsActive(.status)
        let names: [String]? = c.lenient(.teamName)
        let teams: [String]? = c.lenient(.teams)
        teamNames = names ?? teams ?? []
        teamIds = c.lenient(.team) ?? []
        lastSeen = c.lenient(.lastSeen)
        profileImage = (c.lenient(.profileImage) as String?).flatMap { $0.isEmpty ? nil : $0 }
        workPlace = c.lenient(.workPlace) ?? ""
    }
}

/// A `{id, name}` option — departments (`/group`) and roles (`/role`).
struct RQNamedOption: Identifiable, Decodable, Hashable {
    let id: String
    let name: String

    private enum CodingKeys: String, CodingKey { case id, name }

    init(id: String, name: String) {
        self.id = id
        self.name = name
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lenientString(.id) ?? UUID().uuidString
        name = c.lenient(.name) ?? ""
    }
}

/// A template's kind. trm-backend-go makes a template with a GitHub merge step `tech`
/// (workflow.MergeTemplate), and only requests from a tech template have GitHub links.
enum RQTemplateKind: String, CaseIterable, Identifiable {
    case standard, tech
    var id: String { rawValue }
    var title: String { self == .tech ? "Tech" : "Standard" }
}

/// One step of a request template's workflow: just a name on the form. A step can be the
/// template's one GitHub merge step (`type: "github_merge"`): approving it merges the
/// request's linked pull requests. Older steps may carry a department and role, no longer
/// on the form; an edit keeps them.
struct RQTemplateStage: Codable, Hashable, Identifiable {
    /// The step type that merges the linked pull requests (the web's MERGE_STEP_TYPE).
    static let mergeStepType = "github_merge"

    var id = UUID()
    var description: String
    var department: String
    var role: String
    var qaDeploy: Bool
    /// From a saved template's workflow; a stage being edited has neither yet.
    var order: Int?
    var statusCode = ""
    /// Approving this step merges the request's linked pull requests. Any other stored
    /// type (an older GitHub gate) reads as a plain step, as on the web.
    var mergesPullRequests = false

    private enum CodingKeys: String, CodingKey { case description, department, role, qaDeploy, order, statusCode, type }

    init(description: String = "", department: String = "", role: String = "", qaDeploy: Bool = false,
         mergesPullRequests: Bool = false) {
        self.description = description
        self.department = department
        self.role = role
        self.qaDeploy = qaDeploy
        self.mergesPullRequests = mergesPullRequests
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        description = c.lenient(.description) ?? ""
        department = c.lenient(.department) ?? ""
        role = c.lenient(.role) ?? ""
        qaDeploy = c.lenient(.qaDeploy) ?? false
        order = c.lenient(.order)
        statusCode = c.lenient(.statusCode) ?? ""
        mergesPullRequests = (c.lenient(.type) as String?) == Self.mergeStepType
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(description, forKey: .description)
        try c.encode(department, forKey: .department)
        try c.encode(role, forKey: .role)
        try c.encode(qaDeploy, forKey: .qaDeploy)
        try c.encodeIfPresent(order, forKey: .order)
        try c.encode(statusCode, forKey: .statusCode)
        if mergesPullRequests { try c.encode(Self.mergeStepType, forKey: .type) }
    }

    /// A step with no name is left out when the template is saved.
    var hasName: Bool { !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

struct RQRequestTemplate: Identifiable, Decodable, Hashable {
    let id: String
    let name: String
    let isActive: Bool
    let workflow: [RQTemplateStage]
    var kind: RQTemplateKind = .standard
    /// Requests from this template move only through its approval steps.
    var requireApproval = false
    /// The user who made it: with admins, the one who may delete it.
    var createdBy = ""

    private enum CodingKeys: String, CodingKey { case id, name, status, workflow, kind, requireApproval, createdBy }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lenientString(.id) ?? UUID().uuidString
        name = c.lenient(.name) ?? ""
        isActive = c.lenient(.status) ?? true
        workflow = c.lenient(.workflow) ?? []
        kind = (c.lenient(.kind) as String?).flatMap(RQTemplateKind.init(rawValue:)) ?? .standard
        requireApproval = c.lenient(.requireApproval) ?? false
        createdBy = c.lenientString(.createdBy) ?? ""
    }

    /// The step that merges the linked pull requests, or nil.
    var mergeStepIndex: Int? { workflow.firstIndex(where: \.mergesPullRequests) }

    var stepCountLabel: String { workflow.count == 1 ? "1 step" : "\(workflow.count) steps" }
}

/// The template editor's rules, as the web's RequestTemplates.js has them.
enum RQTemplateRules {
    /// The merge toggle's label and its help text.
    static let mergeLabel = "Merge GitHub PRs on approval"
    static let mergeHelp = "When this step is approved, the request’s linked pull requests are merged to main."

    /// Deleting (archiving) a template is for its creator or an admin or super-admin
    /// (the web's canDeleteTemplate; trm-backend-go mayDeleteTemplate enforces it).
    static func canDelete(createdBy: String, userId: String?, roles: [String]) -> Bool {
        if roles.contains(where: { ["admin", "super-admin"].contains($0) }) { return true }
        guard let userId, !createdBy.isEmpty else { return false }
        return createdBy == userId
    }

    /// Once one step merges, the others show no toggle until it's turned off.
    static func showsMergeToggle(for stage: RQTemplateStage, in stages: [RQTemplateStage]) -> Bool {
        stage.mergesPullRequests || !stages.contains(where: \.mergesPullRequests)
    }

    /// Turns the merge on for the step `id` (and off for every other), or off for it.
    static func settingMerge(_ on: Bool, for id: UUID, in stages: [RQTemplateStage]) -> [RQTemplateStage] {
        stages.map { stage in
            var stage = stage
            stage.mergesPullRequests = on && stage.id == id
            return stage
        }
    }

    /// A template can be saved with a name and at least one named step.
    static func canSave(name: String, stages: [RQTemplateStage]) -> Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && stages.contains(where: \.hasName)
    }
}

/// A Manage Teams row (`GET /teams`) with full member details.
struct RQAdminTeam: Identifiable, Decodable, Hashable {
    let id: String
    let name: String
    let members: [RQAdminUser]

    private enum CodingKeys: String, CodingKey { case id, name, membersDetails }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lenientString(.id) ?? UUID().uuidString
        name = c.lenient(.name) ?? ""
        members = c.lenient(.membersDetails) ?? []
    }
}

/// Configurations' simple lists: priorities (`/severity`), request types, project types —
/// all `{type, description}`; applications use `description` only.
struct RQConfigItem: Identifiable, Decodable, Hashable {
    let id: String
    let label: String

    private enum CodingKeys: String, CodingKey { case id, type, description, name }

    /// The first non-empty of type, description and name; a row with none still shows.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let candidates: [String?] = [c.lenient(.type), c.lenient(.description), c.lenient(.name)]
        let found = candidates.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
        // The web shows an application's description (configurations.js); a record saved
        // with none appears blank there, and "Untitled" here.
        label = found ?? "Untitled"
        id = c.lenientString(.id) ?? label
    }
}

struct RQSAPSystem: Identifiable, Decodable, Hashable {
    let id: String
    let sid: String
    let name: String
    let description: String
    let host: String
    let user: String
    let clients: [String]

    private enum CodingKeys: String, CodingKey { case id, sid, name, description, host, user, client }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lenientString(.id) ?? UUID().uuidString
        sid = c.lenient(.sid) ?? ""
        name = c.lenient(.name) ?? ""
        description = c.lenient(.description) ?? ""
        host = c.lenient(.host) ?? ""
        user = c.lenient(.user) ?? ""
        clients = c.lenient(.client) ?? []
    }
}

/// A Git repo (`GET /rest/git/sap/v1/repo`).
struct RQGitRepo: Identifiable, Decodable, Hashable {
    let id: String
    let url: String
    let package: String
    let branch: String
    let displayName: String
    let labels: String

    private enum CodingKeys: String, CodingKey { case key, url, package, branchname, localSettings }
    private enum LocalKeys: String, CodingKey { case displayName, labels }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lenientString(.key) ?? UUID().uuidString
        url = c.lenient(.url) ?? ""
        package = c.lenient(.package) ?? ""
        branch = c.lenient(.branchname) ?? ""
        let local = try? c.nestedContainer(keyedBy: LocalKeys.self, forKey: .localSettings)
        displayName = local?.lenient(.displayName) ?? ""
        labels = local.flatMap { Self.labels(in: $0) } ?? ""
    }

    /// `labels` is a string on some repos and an array on others.
    private static func labels(in container: KeyedDecodingContainer<LocalKeys>) -> String? {
        if let text: String = container.lenient(.labels) { return text }
        let list: [String]? = container.lenient(.labels)
        return list?.joined(separator: ", ")
    }

    var title: String { displayName.isEmpty ? (url.split(separator: "/").last.map(String.init) ?? url) : displayName }
    /// The web's Branch/Tag column: the last segment of `branchname` (refs/heads/main → main).
    var branchShortName: String { branch.split(separator: "/").last.map(String.init) ?? branch }
}

// MARK: - Response envelopes

/// `{"<key>": [...]}` — every admin list response. Missing or null decodes as empty.
struct RQListEnvelope<Item: Decodable>: Decodable, EmptyDecodableResponse {
    let items: [Item]

    static var empty: Self { .init(items: []) }

    init(items: [Item]) { self.items = items }

    private struct AnyKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    /// Takes the first array-valued key, so one type serves `users`, `teams`, `roles`…
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        for key in c.allKeys.sorted(by: { $0.stringValue < $1.stringValue }) {
            if let items = try? c.decode([Item].self, forKey: key) {
                self.items = items
                return
            }
        }
        items = []
    }
}

// MARK: - Request bodies

struct RQUserPayload: Encodable {
    var email: String
    var department: String
    var role: String
    var team: [String]
    var firstName: String
    var lastName: String
    var workPlace: String
    var notification = true
    var createdBy: String?
    var updatedBy: String?
    var roleName: String?
    var departmentName: String?
}

/// PUT /update-user's body for activating or deactivating a user.
struct RQSetUserEnabled: Encodable {
    let updatedBy: String
    let enabled: Bool
}

/// GET/PUT /settings/workflow (trm-backend-go settingsWorkflow.go) — the tenant's
/// workflow enforcement switch.
struct RQWorkflowSettings: Codable, Equatable {
    var enforceWorkflow: Bool
}

/// POST /admin/template and PUT /admin/template/update-template/{id}, as the web's
/// buildTemplatePayload sends it: the steps with a name, numbered in order; a department
/// and role only when the step has them; `type: "github_merge"` on the one step that
/// merges (the first such, should more than one carry it). No kind or approvals:
/// trm-backend-go works them out from the merge step.
struct RQTemplatePayload: Encodable {
    struct Stage: Encodable, Equatable {
        let order: Int
        let statusCode: String
        let description: String
        let qaDeploy: Bool
        let department: String?
        let role: String?
        let type: String?
    }

    let name: String
    let workflow: [Stage]
    let status = true
    let createdBy: String

    private enum CodingKeys: String, CodingKey { case name, workflow, status, createdBy }

    init(name: String, stages: [RQTemplateStage], createdBy: String) {
        self.name = name
        self.createdBy = createdBy
        let named = stages.filter(\.hasName)
        let mergeIndex = named.firstIndex(where: \.mergesPullRequests)
        workflow = named.enumerated().map { index, stage in
            let description = stage.description.trimmingCharacters(in: .whitespacesAndNewlines)
            let hasDepartment = !stage.department.trimmingCharacters(in: .whitespaces).isEmpty
            let hasRole = !stage.role.trimmingCharacters(in: .whitespaces).isEmpty
            return Stage(order: index + 1, statusCode: description, description: description,
                         qaDeploy: stage.qaDeploy,
                         department: hasDepartment ? stage.department : nil,
                         role: hasRole ? stage.role : nil,
                         type: index == mergeIndex ? RQTemplateStage.mergeStepType : nil)
        }
    }
}

/// Deleting a template archives it: the same update with `status: false` only. It leaves
/// the list and the pickers; requests already made from it keep their steps.
struct RQTemplateArchivePayload: Encodable, Equatable {
    var status = false
}

struct RQTeamPayload: Encodable {
    var id: String?
    let name: String
    let createdBy: String
    let updatedBy: String
    var members: [String]?
}

struct RQTypePayload: Encodable {
    let type: String
    let description: String
}

struct RQApplicationPayload: Encodable {
    struct Landscape: Encodable {
        let sourceSID: String
        let targetSID: String
    }

    let description: String
    let createdBy: String
    let git: Bool
    let sap: Bool
    let transports: Bool
    let landscape: [Landscape]
}

struct RQNewGitRepo: Encodable {
    let url: String
    let package: String
    let branchname: String
}
