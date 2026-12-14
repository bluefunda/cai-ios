import Foundation

/// The New Request form's optional lists, as the web's createUpdateChangeRequestForm loads
/// them: templates, teams (to narrow stage owners), applications (platforms) and an SAP
/// platform's systems. Closures so tests can supply just these.
struct NewRequestFormSources {
    var templates: () async throws -> [RQRequestTemplate]
    var teams: () async throws -> [RQAdminTeam]
    var applications: () async throws -> [ChangeRequestPlatform]
    var systems: (_ appId: String) async throws -> [RQSAPSystem]
    /// The organization's "Approvals for every request" switch: when on, the backend
    /// refuses a request without a template.
    var workflowSettings: () async throws -> RQWorkflowSettings
    /// The AI's name for the request, from its description (empty when it has none).
    var suggestTitle: (_ description: String) async throws -> String

    init(
        templates: @escaping () async throws -> [RQRequestTemplate] = { [] },
        teams: @escaping () async throws -> [RQAdminTeam] = { [] },
        applications: @escaping () async throws -> [ChangeRequestPlatform] = { [] },
        systems: @escaping (_ appId: String) async throws -> [RQSAPSystem] = { _ in [] },
        workflowSettings: @escaping () async throws -> RQWorkflowSettings = { RQWorkflowSettings(enforceWorkflow: false) },
        suggestTitle: @escaping (_ description: String) async throws -> String = { _ in "" }
    ) {
        self.templates = templates
        self.teams = teams
        self.applications = applications
        self.systems = systems
        self.workflowSettings = workflowSettings
        self.suggestTitle = suggestTitle
    }

    init(admin: AdminServicing, suggestTitle: @escaping (_ description: String) async throws -> String = { _ in "" }) {
        self.init(
            templates: { try await admin.templates() },
            teams: { try await admin.teams(search: "") },
            applications: { try await admin.applications() },
            systems: { try await admin.systems(appId: $0) },
            workflowSettings: { try await admin.workflowSettings() },
            suggestTitle: suggestTitle
        )
    }
}

/// One of the chosen template's stages, with the owner picked for it.
struct DraftStage: Identifiable, Equatable {
    let order: Int
    let description: String
    let statusCode: String
    let qaDeploy: Bool
    var ownerId: String?

    var id: Int { order }
}

/// Someone who can own a stage: a member of the chosen team, or any user.
struct StageOwnerChoice: Identifiable, Hashable {
    let id: String
    let name: String
}

@MainActor
final class NewChangeRequestViewModel: ObservableObject {
    /// The template picker (and with it the Stages section) is hidden for now: requests go
    /// in without a template or stages. The code stays; flip this to bring it back.
    nonisolated static let templatesEnabled = false
    /// The optional "Request number" field is hidden for now too: requests go in with an
    /// empty number (the backend assigns one). Flip this to bring it back.
    nonisolated static let requestNumberEnabled = false
    /// The "Request name" field is hidden too, as on the web: Description comes first and
    /// the name is made on Create (see `nameForCreate`). Flip this to bring it back.
    nonisolated static let requestNameEnabled = false
    /// How long Create waits for the AI's name before falling back (the web's 8 s).
    nonisolated static let titleSuggestionTimeout: Duration = .seconds(8)

    /// Priority and Type start on these (matched by name, ignoring case) when the lists
    /// have them; a list without one leaves its field empty.
    nonisolated static let defaultPriorityName = "Medium"
    nonisolated static let defaultTypeName = "Enhancement"

    /// The id in `options` whose name is `name`, trimmed and ignoring case.
    nonisolated static func defaultId<Option>(named name: String, in options: [Option],
                                              id: (Option) -> String, label: (Option) -> String) -> String? {
        let wanted = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return options.first {
            label($0).trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(wanted) == .orderedSame
        }.map(id)
    }

    private var defaultSeverityId: String? {
        Self.defaultId(named: Self.defaultPriorityName, in: severities, id: \.id, label: \.type)
    }
    private var defaultRequestTypeId: String? {
        Self.defaultId(named: Self.defaultTypeName, in: requestTypes, id: \.id, label: \.type)
    }

    /// Fills Priority and Type with their defaults, only where still empty.
    private func applyDefaultClassification() {
        if selectedSeverityId == nil { selectedSeverityId = defaultSeverityId }
        if selectedRequestTypeId == nil { selectedRequestTypeId = defaultRequestTypeId }
    }

    @Published var requestName = ""
    @Published var description = ""
    @Published var selectedProjectId: String? {
        didSet {
            guard oldValue != selectedProjectId else { return }
            if !repos.contains(selectedRepo) { selectedRepo = "" }
            refreshGitHubRepos()
        }
    }
    @Published var selectedRequestTypeId: String?
    @Published var selectedSeverityId: String?
    @Published var selectedOwnerId: String?
    /// Who the request is assigned to; optional, nobody by default.
    @Published var selectedAssigneeId: String?
    @Published var ticketUrl = ""
    @Published var requestNumber = ""

    /// Choosing a template lays out its stages; owners picked so far are dropped, as on
    /// the web.
    @Published var selectedTemplateId: String? {
        didSet {
            guard oldValue != selectedTemplateId else { return }
            let workflow = templates.first { $0.id == selectedTemplateId }?.workflow ?? []
            stages = workflow.enumerated().map { index, stage in
                DraftStage(
                    order: stage.order ?? index + 1,
                    description: stage.description,
                    statusCode: stage.statusCode.isEmpty ? stage.description : stage.statusCode,
                    qaDeploy: stage.qaDeploy
                )
            }
            refreshGitHubRepos()
        }
    }
    @Published var stages: [DraftStage] = []
    /// Narrows the stage owner choices to one team's members; nil offers every user.
    @Published var selectedTeamId: String?

    @Published var selectedPlatformIds: Set<String> = [] {
        didSet {
            guard oldValue != selectedPlatformIds else { return }
            if !hasSAPPlatform { selectedSystemId = nil; systems = []; systemsAppId = nil }
            if !hasGitPlatform { selectedRepo = "" }
            if hasSAPPlatform, let appId = firstSAPPlatformId, appId != systemsAppId {
                Task { await loadSystems(appId: appId) }
            }
        }
    }
    @Published var selectedSystemId: String?
    @Published var selectedRepo = ""
    @Published var qaBranch = NewChangeRequestPayload.DeploymentBranch(system: "qa")
    @Published var prdBranch = NewChangeRequestPayload.DeploymentBranch(system: "prd")

    // "Create GitHub issue" (trm's createCrGitHubIssueOption): only for a tech template
    // whose project has bound repos. The repos are read here, so the form is unchanged
    // when there are none or the integration is unavailable.
    @Published private(set) var githubRepos: [ProjectRepo] = []
    @Published private(set) var isLoadingGitHubRepos = false
    @Published var createGitHubIssue = false {
        didSet {
            guard oldValue != createGitHubIssue else { return }
            githubIssueRepoId = createGitHubIssue ? (githubIssueRepoId ?? githubRepos.first?.id) : nil
        }
    }
    @Published var githubIssueRepoId: String?
    /// Why the issue wasn't created, after a submit whose request was: shown on the new
    /// request's detail.
    private(set) var githubIssueNotice: String?
    private var githubReposRequest = 0

    @Published private(set) var projects: [RQProject] = []
    @Published private(set) var requestTypes: [RequestTypeOption] = []
    @Published private(set) var severities: [SeverityOption] = []
    @Published private(set) var users: [UserOption] = []
    @Published private(set) var templates: [RQRequestTemplate] = []
    @Published private(set) var teams: [RQAdminTeam] = []
    @Published private(set) var applications: [ChangeRequestPlatform] = []
    @Published private(set) var systems: [RQSAPSystem] = []
    private var systemsAppId: String?

    /// Approvals for every request are on, so a template must be chosen (the backend
    /// answers 422 template_required otherwise). Only asked for while templates are offered.
    @Published private(set) var templateRequired = false
    /// Whether the form offers a template (see `templatesEnabled`); tests turn it on.
    let offersTemplates: Bool
    /// Whether the form offers a request number (see `requestNumberEnabled`); tests turn it on.
    let offersRequestNumber: Bool
    /// Whether the form offers a request name (see `requestNameEnabled`); tests turn it on.
    let offersRequestName: Bool
    @Published private(set) var isLoadingOptions = false
    @Published private(set) var isSubmitting = false
    @Published var error: String?

    /// Set when launched from Project Detail — locks the Project picker to that project,
    /// matching how trm's own web form pre-fills (but still shows) the project field there.
    let lockedProjectId: String?

    // The draft (NewRequestDraft): restored once the options load, saved as the form
    // changes (the view calls `saveDraft()`), kept by Cancel > Save as draft, cleared on
    // Create, Discard draft or Cancel > Discard.
    private let draftStore: NewRequestDraftStore?
    /// The assistant answer this form started from, if any.
    private var prefill: NewRequestPrefill?
    /// Shows "Draft restored" with Discard draft.
    @Published private(set) var isDraftRestored = false
    /// The restore has run: saving before it would overwrite the draft with a blank form.
    private var isDraftReady = false
    /// Created or cancelled: nothing more is saved.
    private var isDraftFinished = false
    private var restoredConversationId: String?
    /// "Create GitHub issue" from a restored draft, applied once the project's repos load
    /// (the repo id, or "" for the first one).
    private var pendingGitHubIssueRepoId: String?

    private let changeRequestService: ChangeRequestServicing
    private let projectService: ProjectServicing
    private let referenceDataService: ReferenceDataServicing
    private let sources: NewRequestFormSources
    private let currentUserId: String?
    private let githubService: GitHubServicing?
    /// Hands the new request's id and the GitHub notice to whoever shows its detail.
    private let onGitHubIssueNotice: ((_ changeRequestId: String, _ notice: String) -> Void)?

    init(
        changeRequestService: ChangeRequestServicing,
        projectService: ProjectServicing,
        referenceDataService: ReferenceDataServicing,
        sources: NewRequestFormSources = NewRequestFormSources(),
        currentUserId: String?,
        lockedProjectId: String? = nil,
        draftStore: NewRequestDraftStore? = nil,
        githubService: GitHubServicing? = nil,
        onGitHubIssueNotice: ((_ changeRequestId: String, _ notice: String) -> Void)? = nil,
        offersTemplates: Bool = NewChangeRequestViewModel.templatesEnabled,
        offersRequestNumber: Bool = NewChangeRequestViewModel.requestNumberEnabled,
        offersRequestName: Bool = NewChangeRequestViewModel.requestNameEnabled
    ) {
        self.changeRequestService = changeRequestService
        self.projectService = projectService
        self.referenceDataService = referenceDataService
        self.sources = sources
        self.currentUserId = currentUserId
        self.lockedProjectId = lockedProjectId
        self.draftStore = draftStore
        self.githubService = githubService
        self.onGitHubIssueNotice = onGitHubIssueNotice
        self.offersTemplates = offersTemplates
        self.offersRequestNumber = offersRequestNumber
        self.offersRequestName = offersRequestName
    }

    /// Matches the real web form's own required-field set exactly (see the trm-ios plan's
    /// field-scope table). The ticket link is no longer on the form; it's sent empty.
    var isValid: Bool {
        // Without the name field, a missing name is made on Create.
        (!offersRequestName || !requestName.trimmingCharacters(in: .whitespaces).isEmpty)
            && !description.trimmingCharacters(in: .whitespaces).isEmpty
            && selectedProjectId != nil
            && selectedRequestTypeId != nil
            && selectedSeverityId != nil
            && selectedOwnerId != nil
            && (!offersTemplates || !templateRequired || selectedTemplateId != nil)
    }

    var selectedTemplate: RQRequestTemplate? { templates.first { $0.id == selectedTemplateId } }

    var isTechTemplate: Bool { selectedTemplate?.kind == .tech }

    /// The option shows for a tech template whose project has bound repos.
    var showsGitHubIssueOption: Bool { isTechTemplate && !githubRepos.isEmpty && githubService != nil }

    /// Reads the chosen project's bound repos when a tech template is picked; anything
    /// else (or a failed read) hides the option and turns it off.
    func refreshGitHubRepos() {
        githubReposRequest += 1
        let request = githubReposRequest
        githubRepos = []
        createGitHubIssue = false
        guard isTechTemplate, let projectId = selectedProjectId, let githubService else {
            isLoadingGitHubRepos = false
            return
        }
        isLoadingGitHubRepos = true
        Task {
            let repos = (try? await githubService.projectRepos(projectId: projectId)) ?? []
            guard request == githubReposRequest else { return }
            githubRepos = repos
            isLoadingGitHubRepos = false
            if let pending = pendingGitHubIssueRepoId {
                pendingGitHubIssueRepoId = nil
                if showsGitHubIssueOption {
                    createGitHubIssue = true
                    if repos.contains(where: { $0.id == pending }) { githubIssueRepoId = pending }
                }
            }
        }
    }

    /// Only active templates are offered, as the web lists them.
    var activeTemplates: [RQRequestTemplate] { templates.filter(\.isActive) }

    var selectedPlatforms: [ChangeRequestPlatform] {
        applications.filter { $0.id.map(selectedPlatformIds.contains) ?? false }
    }
    var hasSAPPlatform: Bool { selectedPlatforms.contains(where: \.isSAP) }
    var hasGitPlatform: Bool { selectedPlatforms.contains(where: \.usesGit) }
    private var firstSAPPlatformId: String? { selectedPlatforms.first(where: \.isSAP)?.id }

    /// The chosen project's repositories (the web's `projectData.repos`).
    var repos: [String] { projects.first { $0.id == selectedProjectId }?.repos ?? [] }

    /// The Project picker's choices: no archived projects, but the chosen one stays.
    var projectChoices: [RQProject] { projects.pickable(keeping: [selectedProjectId]) }
    /// The Request owner picker's choices: active users, but the chosen one stays.
    var requestOwnerChoices: [UserOption] { users.pickable(keeping: [selectedOwnerId]) }
    /// The Assigned to picker's choices: active users, but the chosen one stays.
    var assigneeChoices: [UserOption] { users.pickable(keeping: [selectedAssigneeId]) }

    /// The stage owners offered: the chosen team's active members, or every active user.
    var ownerChoices: [StageOwnerChoice] {
        StageOwnerChoice.choices(team: teams.first { $0.id == selectedTeamId }, users: users)
    }

    /// A stage's owner choices, keeping its owner so it still shows: an inactive one, or
    /// one picked from another team.
    func ownerChoices(for stage: DraftStage) -> [StageOwnerChoice] {
        let choices = StageOwnerChoice.choices(team: teams.first { $0.id == selectedTeamId }, users: users,
                                               keeping: [stage.ownerId])
        guard let id = stage.ownerId, !choices.contains(where: { $0.id == id }),
              let name = ownerName(for: stage) else { return choices }
        return [StageOwnerChoice(id: id, name: name)] + choices
    }

    /// Looked up among everyone, active or not, so a kept owner has its name.
    func ownerName(for stage: DraftStage) -> String? {
        guard let id = stage.ownerId else { return nil }
        let members = teams.first { $0.id == selectedTeamId }?.members
            .map { StageOwnerChoice(id: $0.id, name: $0.name) } ?? []
        return (members + users.map { StageOwnerChoice(id: $0.id, name: $0.name) })
            .first { $0.id == id }?.name
    }

    func setOwner(_ ownerId: String?, for order: Int) {
        guard let index = stages.firstIndex(where: { $0.order == order }) else { return }
        stages[index].ownerId = ownerId
    }

    func togglePlatform(_ platform: ChangeRequestPlatform) {
        guard let id = platform.id else { return }
        if selectedPlatformIds.contains(id) {
            selectedPlatformIds.remove(id)
        } else {
            selectedPlatformIds.insert(id)
        }
    }

    /// Fills the title and description from an assistant answer, keeping anything typed.
    /// A draft kept from the same answer's chat replaces it once the options load, so
    /// coming back to that answer resumes the edits instead of starting over.
    func applying(_ prefill: NewRequestPrefill) -> Self {
        self.prefill = prefill
        if requestName.isEmpty { requestName = prefill.title }
        if description.isEmpty { description = prefill.description }
        return self
    }

    // MARK: - Draft

    /// The chat to link to the new request: the answer's, or the restored draft's.
    var linkedConversationId: String? { prefill?.conversationId ?? restoredConversationId }

    /// The form as a draft.
    var currentDraft: NewRequestDraft {
        var draft = NewRequestDraft()
        draft.requestName = requestName
        draft.description = description
        draft.requestNumber = requestNumber
        draft.ticketUrl = ticketUrl
        draft.projectId = selectedProjectId
        // A default isn't the user's choice: it refills on open, and alone doesn't make a draft.
        draft.requestTypeId = selectedRequestTypeId == defaultRequestTypeId ? nil : selectedRequestTypeId
        draft.severityId = selectedSeverityId == defaultSeverityId ? nil : selectedSeverityId
        draft.ownerId = selectedOwnerId
        draft.assigneeId = selectedAssigneeId
        draft.templateId = selectedTemplateId
        draft.teamId = selectedTeamId
        draft.stageOwners = Dictionary(stages.compactMap { stage in stage.ownerId.map { (stage.order, $0) } },
                                       uniquingKeysWith: { first, _ in first })
        draft.platformIds = selectedPlatformIds.sorted()
        draft.systemId = selectedSystemId
        draft.repo = selectedRepo
        draft.qaSource = qaBranch.source
        draft.qaTarget = qaBranch.target
        draft.prdSource = prdBranch.source
        draft.prdTarget = prdBranch.target
        draft.createGitHubIssue = createGitHubIssue || pendingGitHubIssueRepoId != nil
        draft.githubIssueRepoId = githubIssueRepoId ?? pendingGitHubIssueRepoId.flatMap { $0.isEmpty ? nil : $0 }
        draft.conversationId = linkedConversationId
        return draft
    }

    /// Keeps the form as the draft, or clears it once there's nothing worth keeping.
    func saveDraft() {
        guard isDraftReady, !isDraftFinished, let draftStore else { return }
        let draft = currentDraft
        if draft.hasContent { draftStore.save(draft) } else { draftStore.clear() }
    }

    /// Cancel > Save as draft: the form closes with its latest state kept, restored next open.
    func keepDraft() {
        saveDraft()
    }

    /// Created, or cancelled on purpose: the draft has done its job.
    func finishDraft() {
        isDraftFinished = true
        draftStore?.clear()
    }

    /// Starts the form over: the draft is gone; the project and owner refill as on open.
    func discardDraft() {
        draftStore?.clear()
        requestName = ""
        description = ""
        requestNumber = ""
        ticketUrl = ""
        selectedProjectId = lockedProjectId
        selectedRequestTypeId = nil
        selectedSeverityId = nil
        selectedOwnerId = users.pickable().contains(where: { $0.id == currentUserId }) ? currentUserId : nil
        applyDefaultClassification()
        selectedAssigneeId = nil
        selectedTemplateId = nil
        selectedTeamId = nil
        selectedPlatformIds = []
        selectedSystemId = nil
        selectedRepo = ""
        qaBranch = NewChangeRequestPayload.DeploymentBranch(system: "qa")
        prdBranch = NewChangeRequestPayload.DeploymentBranch(system: "prd")
        pendingGitHubIssueRepoId = nil
        createGitHubIssue = false
        restoredConversationId = nil
        isDraftRestored = false
    }

    /// Once, after the options load (so restored choices have their lists). With an
    /// assistant answer, only a draft from that same chat is restored; any other draft is
    /// replaced by the answer as the form is saved.
    func restoreDraft() {
        guard !isDraftReady else { return }
        isDraftReady = true
        guard let saved = draftStore?.read() else { return }
        if let prefill {
            guard let conversationId = prefill.conversationId, saved.conversationId == conversationId else { return }
        }
        apply(saved)
        isDraftRestored = true
    }

    /// Choices whose list no longer offers them (gone, archived or inactive) are left
    /// empty rather than shown blank.
    private func apply(_ draft: NewRequestDraft) {
        requestName = draft.requestName
        description = draft.description
        // A hidden field restores nothing, so a saved number isn't sent unseen.
        if offersRequestNumber { requestNumber = draft.requestNumber }
        ticketUrl = draft.ticketUrl
        if lockedProjectId == nil, let id = draft.projectId, projects.pickable().contains(where: { $0.id == id }) {
            selectedProjectId = id
        }
        selectedRequestTypeId = draft.requestTypeId.flatMap { id in requestTypes.contains { $0.id == id } ? id : nil }
        selectedSeverityId = draft.severityId.flatMap { id in severities.contains { $0.id == id } ? id : nil }
        let offeredUsers = users.pickable()
        if let id = draft.ownerId, offeredUsers.contains(where: { $0.id == id }) { selectedOwnerId = id }
        selectedAssigneeId = draft.assigneeId.flatMap { id in offeredUsers.contains { $0.id == id } ? id : nil }
        selectedTeamId = draft.teamId.flatMap { id in teams.contains { $0.id == id } ? id : nil }
        if draft.createGitHubIssue { pendingGitHubIssueRepoId = draft.githubIssueRepoId ?? "" }
        if offersTemplates, let id = draft.templateId, templates.contains(where: { $0.id == id }) {
            selectedTemplateId = id
            for (order, ownerId) in draft.stageOwners { setOwner(ownerId, for: order) }
        }
        if selectedTemplateId == nil { pendingGitHubIssueRepoId = nil }
        selectedPlatformIds = Set(draft.platformIds.filter { id in applications.contains { $0.id == id } })
        // Kept if the platform's systems (loading now) still list it.
        if hasSAPPlatform { selectedSystemId = draft.systemId }
        if hasGitPlatform, repos.contains(draft.repo) { selectedRepo = draft.repo }
        qaBranch.source = draft.qaSource
        qaBranch.target = draft.qaTarget
        prdBranch.source = draft.prdSource
        prdBranch.target = draft.prdTarget
        restoredConversationId = draft.conversationId
    }

    func loadOptions() async {
        isLoadingOptions = true
        error = nil
        do {
            async let p = projectService.listProjects(forceRefresh: false)
            async let rt = referenceDataService.requestTypes(forceRefresh: false)
            async let sv = referenceDataService.severities(forceRefresh: false)
            async let us = referenceDataService.users(forceRefresh: false)
            (projects, requestTypes, severities, users) = try await (p, rt, sv, us)
            if let lockedProjectId { selectedProjectId = lockedProjectId }
            // Only someone the picker offers: an id it lacks shows as a blank picker.
            if selectedOwnerId == nil, let currentUserId, users.pickable().contains(where: { $0.id == currentUserId }) {
                selectedOwnerId = currentUserId
            }
        } catch {
            self.error = error.localizedDescription
        }
        // The optional sections: a list that fails to load leaves its section empty rather
        // than blocking the required fields. Without templates on offer none of them load.
        if offersTemplates {
            async let t = try? sources.templates()
            async let tm = try? sources.teams()
            async let w = try? sources.workflowSettings()
            let (loadedTemplates, loadedTeams, settings) = await (t, tm, w)
            // Unknown (the read failed) counts as off: the backend still has the final say.
            templateRequired = settings?.enforceWorkflow ?? false
            templates = loadedTemplates ?? []
            teams = loadedTeams ?? []
        }
        // Platforms aren't offered any more (as on the web), so none load and a request
        // goes in with none; a restored draft's platforms find nothing to match.
        isLoadingOptions = false
        restoreDraft()
        // After the draft, so a restored choice wins.
        applyDefaultClassification()
    }

    // MARK: - Name on Create

    /// The request's name: one already given (an assistant answer's title, a restored
    /// draft's, or typed) is kept with no AI call; otherwise the AI's suggestion from the
    /// description, waited for at most `titleSuggestionTimeout`, else `fallbackTitle`.
    func nameForCreate() async -> String {
        let given = requestName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !given.isEmpty { return given }
        let text = description.trimmingCharacters(in: .whitespacesAndNewlines)
        let suggest = sources.suggestTitle
        let suggested = await Self.firstValue(within: Self.titleSuggestionTimeout) { try await suggest(text) }
        let title = (suggested ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? Self.fallbackTitle(from: text) : title
    }

    /// `work`'s result, or nil when it fails or takes longer than `limit`.
    nonisolated static func firstValue(within limit: Duration,
                                       _ work: @escaping () async throws -> String) async -> String? {
        await withTaskGroup(of: String?.self) { group in
            group.addTask { try? await work() }
            group.addTask {
                try? await Task.sleep(for: limit)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    /// The name when the AI gives none, as the web's titleFromDescription: the
    /// description's first non-empty line, its first sentence (split after . ! ?) without
    /// the closing punctuation, at most 8 words ("…" when cut) and 80 characters.
    nonisolated static func fallbackTitle(from description: String) -> String {
        let firstLine = description.trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: "\n")
            .first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? ""
        var sentence = firstLine
        if let end = firstLine.range(of: #"[.!?]\s"#, options: .regularExpression) {
            sentence = String(firstLine[..<firstLine.index(after: end.lowerBound)])
        }
        sentence = sentence.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: #"[.!?]+$"#, with: "", options: .regularExpression)
        let words = sentence.split(whereSeparator: \.isWhitespace)
        let short = words.prefix(8).joined(separator: " ") + (words.count > 8 ? "…" : "")
        return short.count > 80 ? String(short.prefix(79)) + "…" : short
    }

    private func loadSystems(appId: String) async {
        systemsAppId = appId
        let loaded = (try? await sources.systems(appId)) ?? []
        guard systemsAppId == appId else { return }
        systems = loaded
        if !systems.contains(where: { $0.id == selectedSystemId }) { selectedSystemId = nil }
    }

    /// `name` overrides the typed name (the one Create made without the field).
    func makePayload(name: String? = nil) -> NewChangeRequestPayload? {
        guard isValid,
              let projectId = selectedProjectId.flatMap(Int.init),
              let requestType = selectedRequestTypeId,
              let severity = selectedSeverityId,
              let owner = selectedOwnerId,
              let currentUserId
        else { return nil }

        var payload = NewChangeRequestPayload(
            shortDescription: (name ?? requestName).trimmingCharacters(in: .whitespaces),
            description: description.trimmingCharacters(in: .whitespaces),
            projectId: projectId,
            requestType: requestType,
            severity: severity,
            requestedBy: owner,
            createdBy: currentUserId,
            ticketUrl: ticketUrl.trimmingCharacters(in: .whitespaces)
        )
        payload.platform = selectedPlatforms
        // Without templates on offer a request goes in with no template and no stages.
        if offersTemplates {
            payload.template = selectedTemplateId
            payload.stage = stages.enumerated().map { index, stage in
                NewChangeRequestPayload.Stage(
                    order: stage.order, description: stage.description, statusCode: stage.statusCode,
                    qaDeploy: stage.qaDeploy, owner: stage.ownerId, current: index == 0,
                    updatedBy: currentUserId)
            }
        }
        payload.assignedTo = selectedAssigneeId
        // Empty without the field, as the payload sends when no number was typed.
        if offersRequestNumber { payload.requestId = requestNumber.trimmingCharacters(in: .whitespaces) }
        if hasGitPlatform {
            payload.repo = selectedRepo
            payload.deploymentBranches = [qaBranch, prdBranch].map {
                var branch = $0
                branch.source = branch.source.trimmingCharacters(in: .whitespaces)
                branch.target = branch.target.trimmingCharacters(in: .whitespaces)
                return branch
            }
        }
        if hasSAPPlatform { payload.sapSourceSystemId = selectedSystemId }
        return payload
    }

    func submit() async -> ChangeRequest? {
        guard isValid, !isSubmitting else { return nil }

        isSubmitting = true
        error = nil
        defer { isSubmitting = false }

        // The button shows its busy state while the name is made.
        let name = await nameForCreate()
        guard let payload = makePayload(name: name) else { return nil }

        let created: ChangeRequest
        do {
            created = try await changeRequestService.create(payload)
        } catch {
            self.error = error.localizedDescription
            return nil
        }
        finishDraft()
        // The request exists now: a failed issue never undoes or blocks it. Its detail
        // shows why, and its GitHub tab is where to try again.
        githubIssueNotice = nil
        if createGitHubIssue, showsGitHubIssueOption, let githubService {
            if let repoId = githubIssueRepoId {
                do {
                    _ = try await githubService.addIssue(changeRequestId: created.id, .create(projectRepoId: repoId))
                } catch {
                    githubIssueNotice = GitHubIntegration.issueFailureNotice(
                        GitHubIntegration.issueErrorMessage(error, mode: .create))
                }
            }
            if let githubIssueNotice { onGitHubIssueNotice?(created.id, githubIssueNotice) }
        }
        return created
    }
}
