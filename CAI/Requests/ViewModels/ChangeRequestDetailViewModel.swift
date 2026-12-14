import Foundation

@MainActor
final class ChangeRequestDetailViewModel: ObservableObject {
    @Published private(set) var changeRequest: ChangeRequest?
    /// Goes up after every saved change (status, archive, edit, stage move, decision), so
    /// the request list can reload: it otherwise keeps its copy until a refresh.
    @Published private(set) var savedChanges = 0
    @Published private(set) var comments: [RQComment] = []
    @Published private(set) var crFiles: [CRFile] = []
    /// True once a load ran to the end. A load cut short (the screen's task cancelled while
    /// opening) leaves it false, so the next appearance loads again instead of showing an
    /// empty Files tab.
    private(set) var hasLoaded = false
    @Published private(set) var isLoading = false
    @Published private(set) var isPostingComment = false
    @Published private(set) var isUploadingFile = false
    @Published private(set) var isSaving = false
    @Published var error: String?
    /// Retry for `error` when it belongs to one action (a file upload or delete): Retry
    /// repeats that action instead of reloading the whole request. Only used while the
    /// banner still shows that same message.
    private var errorRetry: (message: String, run: () async -> Void)?
    /// The approval workflow; nil until loaded, or when the endpoint isn't there — both
    /// mean the legacy stage buttons, as on the web.
    @Published private(set) var workflow: RQWorkflow?
    @Published private(set) var isMovingStage = false
    @Published private(set) var isDeciding = false
    /// The project's people, minus you — who the comment box offers to @mention.
    @Published private(set) var mentionCandidates: [ProjectTeamMember] = []
    @Published private(set) var isRetryingMerge = false
    /// A failed merge's reasons from its pull requests ("repo#n: why"), read only when the
    /// request itself gives none.
    @Published private(set) var mergePullErrors: [String] = []

    let changeRequestId: String

    private let changeRequestService: ChangeRequestServicing
    private let workflowService: ChangeRequestWorkflowServicing
    private let commentService: CommentServicing
    private let attachmentService: AttachmentServicing
    private let crFileService: CRFileServicing
    /// Retry merge and a failed merge's pull request errors; nil leaves both out.
    private let githubService: GitHubServicing?
    /// The workspace's people, for Assign and the approval hand-off (the web's getUsers).
    private let usersSource: () async throws -> [UserOption]
    private let currentUserId: String?

    init(
        changeRequestId: String,
        changeRequestService: ChangeRequestServicing,
        workflowService: ChangeRequestWorkflowServicing,
        commentService: CommentServicing,
        attachmentService: AttachmentServicing,
        crFileService: CRFileServicing,
        githubService: GitHubServicing? = nil,
        users: @escaping () async throws -> [UserOption] = { [] },
        currentUserId: String?
    ) {
        self.changeRequestId = changeRequestId
        self.changeRequestService = changeRequestService
        self.workflowService = workflowService
        self.commentService = commentService
        self.attachmentService = attachmentService
        self.crFileService = crFileService
        self.githubService = githubService
        self.usersSource = users
        self.currentUserId = currentUserId
    }

    /// Comment attachments, flattened — these live on the Postgres `files` store (see
    /// AttachmentService), distinct from `crFiles` below (minio-backed CR Files tab).
    var attachments: [RQAttachment] {
        comments.flatMap(\.attachments)
    }

    /// How often an open request re-reads itself (see `refreshQuietly`).
    static let refreshInterval: Duration = .seconds(10)

    /// Something here is being saved, posted, uploaded or decided.
    var isBusy: Bool {
        isLoading || isSaving || isPostingComment || isUploadingFile || isMovingStage || isDeciding || isRetryingMerge
    }

    /// Re-reads the request, its comments and its workflow without a loading state, so
    /// another user's approval, stage move or comment shows up while it's open (the next
    /// approver's buttons appear without a reload). Skipped while anything is in flight;
    /// a failure keeps what's shown.
    func refreshQuietly() async {
        guard hasLoaded, !isBusy else { return }
        do {
            async let cr = changeRequestService.changeRequest(id: changeRequestId)
            async let commentList = commentService.comments(forChangeRequestId: changeRequestId)
            let (fresh, freshComments) = try await (cr, commentList)
            guard !isBusy else { return }
            changeRequest = fresh
            comments = freshComments
        } catch {
            return
        }
        if !isBusy { await loadWorkflow() }
        await loadMergeErrors()
    }

    func load() async {
        isLoading = true
        error = nil
        do {
            async let cr = changeRequestService.changeRequest(id: changeRequestId)
            async let commentList = commentService.comments(forChangeRequestId: changeRequestId)
            (changeRequest, comments) = try await (cr, commentList)
        } catch {
            self.error = error.localizedDescription
        }
        isLoading = false
        async let files: Void = loadFiles()
        async let steps: Void = loadWorkflow()
        async let people: Void = loadMentionCandidates()
        _ = await (files, steps, people)
        await loadMergeErrors()
        if !Task.isCancelled { hasLoaded = true }
    }

    func loadMentionCandidates() async {
        guard let projectId = changeRequest?.projectId,
              let people = try? await commentService.mentionCandidates(projectId: projectId) else { return }
        mentionCandidates = people.filter { $0.id != currentUserId }
    }

    /// Clears your unread comment count for this request, as opening the web's Comments
    /// tab does. Best effort: a failure changes nothing on screen.
    func markCommentsSeen() async {
        guard let currentUserId else { return }
        try? await commentService.markSeen(changeRequestId: changeRequestId, userId: currentUserId)
    }

    func loadWorkflow() async {
        workflow = try? await workflowService.workflow(changeRequestId: changeRequestId)
    }

    func loadFiles() async {
        guard let projectId = changeRequest?.projectId else { return }
        do {
            crFiles = try await crFileService.list(projectId: projectId, changeRequestId: changeRequestId)
        } catch {
            // A cancelled call isn't "no files": keep what's shown, the next load fills it.
            if Task.isCancelled || (error as? URLError)?.code == .cancelled || error is CancellationError { return }
            self.error = error.localizedDescription
        }
    }

    /// Uploads a file picked from the document picker. Opens its security scope here, so a
    /// Retry after a failure can read the file again.
    func uploadFile(url: URL) async {
        guard let projectId = changeRequest?.projectId else { return }
        isUploadingFile = true
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        do {
            let file = try await crFileService.upload(projectId: projectId, changeRequestId: changeRequestId, fileURL: url)
            crFiles.append(file)
        } catch {
            fail(error.localizedDescription) { [weak self] in await self?.uploadFile(url: url) }
        }
        isUploadingFile = false
    }

    /// Removes a file from the Files tab, as the web's delete icon does.
    func deleteFile(_ file: CRFile) async {
        guard let projectId = changeRequest?.projectId else { return }
        do {
            try await crFileService.delete(projectId: projectId, changeRequestId: changeRequestId, fileName: file.name)
            crFiles.removeAll { $0.id == file.id }
        } catch {
            fail(error.localizedDescription) { [weak self] in await self?.deleteFile(file) }
        }
    }

    private func fail(_ message: String, retry: @escaping () async -> Void) {
        error = message
        errorRetry = (message, retry)
    }

    /// The error banner's Retry: the failed file action again, or else a full reload.
    func retryAfterError() async {
        let retry = errorRetry?.message == error ? errorRetry?.run : nil
        error = nil
        errorRetry = nil
        if let retry { await retry() } else { await load() }
    }

    /// The error banner's dismiss: hides it and forgets its retry.
    func dismissError() {
        error = nil
        errorRetry = nil
    }

    /// People @mentioned in `body` (typed as "@Name" from `mentionCandidates`) are linked
    /// and notified the way the web's comment box does it.
    func postComment(_ body: String, attachments: [RQAttachment] = []) async {
        guard !body.isBlank || !attachments.isEmpty else { return }
        isPostingComment = true
        let mentioned = CommentComposition.mentions(in: body, from: mentionCandidates)
        do {
            let comment = try await commentService.postComment(
                CommentComposition.body(for: body, mentioning: mentioned), attachments: attachments,
                mentions: mentioned.map(\.id), forChangeRequestId: changeRequestId
            )
            comments.append(comment)
        } catch {
            self.error = error.localizedDescription
        }
        isPostingComment = false
    }

    func uploadCommentAttachment(url: URL) async throws -> RQAttachment {
        try await attachmentService.upload(fileURL: url)
    }

    func downloadCommentAttachment(id: String) async throws -> (data: Data, mimeType: String?, fileName: String) {
        try await attachmentService.download(id: id)
    }

    // MARK: - Edit / Status / Archive
    // All three call the same partial-update endpoint (see ChangeRequestUpdatePayload's doc
    // comment) and refetch afterward to pick up the backend's auto-written timeline entry.

    func applyEdit(
        shortDescription: String?,
        description: String?,
        requestType: String?,
        severity: String?,
        requestedBy: String?,
        ticketUrl: String?,
        projectId: String? = nil,
        stageOwners: [Int: String]? = nil,
        assignedTo: AssigneeChange? = nil
    ) async {
        await performUpdate(ChangeRequestUpdatePayload(
            id: changeRequestId,
            createdBy: currentUserId ?? "",
            updatedBy: currentUserId ?? "",
            shortDescription: shortDescription,
            description: description,
            requestType: requestType,
            severity: severity,
            requestedBy: requestedBy,
            ticketUrl: ticketUrl,
            projectId: projectId,
            stage: stageOwners.map(stagesWithOwners),
            assignedTo: assignedTo
        ))
    }

    /// The request's stages with the edited owners (by stage order); a stage missing from
    /// `owners` is unassigned.
    private func stagesWithOwners(_ owners: [Int: String]) -> [ChangeRequestUpdatePayload.Stage] {
        (changeRequest?.stages ?? []).map { stage in
            ChangeRequestUpdatePayload.Stage(
                order: stage.order, description: stage.description, statusCode: stage.statusCode,
                qaDeploy: stage.qaDeploy, owner: owners[stage.order], current: stage.current,
                completed: stage.completed, updatedBy: currentUserId ?? ""
            )
        }
    }

    func setStatus(_ status: ChangeRequestStatus) async {
        await performUpdate(ChangeRequestUpdatePayload(
            id: changeRequestId,
            createdBy: currentUserId ?? "",
            updatedBy: currentUserId ?? "",
            status: status.rawValue
        ))
    }

    func setArchived(_ archived: Bool) async {
        await performUpdate(ChangeRequestUpdatePayload(
            id: changeRequestId,
            createdBy: currentUserId ?? "",
            updatedBy: currentUserId ?? "",
            archive: archived
        ))
    }

    /// True once deleted, so the screen can close; on failure `error` is set and the
    /// request stays on screen.
    @discardableResult
    func delete() async -> Bool {
        guard let userId = currentUserId else { return false }
        isSaving = true
        error = nil
        defer { isSaving = false }
        do {
            try await changeRequestService.delete(id: changeRequestId, updatedBy: userId)
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    // MARK: - Stage Flow / Approvals

    var isWorkflowEnforced: Bool { workflow?.enforced == true }

    var stageActions: StageActions {
        changeRequest?.stageActions(workflowEnforced: isWorkflowEnforced) ?? .none
    }

    /// The web's push drawer: the optional comment is posted first, then the stage moves,
    /// then the status follows it. True once moved, so the sheet can close.
    @discardableResult
    func moveStage(_ move: StageMove, comment: String) async -> Bool {
        guard let userId = currentUserId, let numericId = Int(changeRequestId),
              let total = changeRequest?.stages.count, !move.needsWeb else { return false }
        isMovingStage = true
        error = nil
        defer { isMovingStage = false }
        do {
            if !comment.isBlank {
                let posted = try await commentService.postComment(comment, attachments: [], forChangeRequestId: changeRequestId)
                comments.append(posted)
            }
            try await workflowService.moveStage(StageUpdatePayload(
                move: move, changeRequestId: numericId, updatedBy: userId, totalStages: total))
            try await changeRequestService.update(ChangeRequestUpdatePayload(
                id: changeRequestId, createdBy: userId, updatedBy: userId, status: move.status.rawValue))
            savedChanges += 1
            changeRequest = try await changeRequestService.changeRequest(id: changeRequestId)
            return true
        } catch {
            self.error = error.localizedDescription
            // Whatever did land (the comment, or the stage without its status) shows up.
            if let refreshed = try? await changeRequestService.changeRequest(id: changeRequestId) {
                changeRequest = refreshed
            }
            return false
        }
    }

    /// Approve or reject the current step. On a refusal that means the step moved on,
    /// the workflow is reloaded so the screen shows the server's view. Returns the error
    /// message to show, or nil on success.
    /// `handTo` (Approve & hand off): once the approval is in, the request is assigned to
    /// that person (nil id: unassigned) when they aren't the assignee already, as the
    /// web's decide does. A failed assignment keeps the approval and says so in `error`.
    func decide(_ decision: WorkflowDecision, on step: RQWorkflowStep, comment: String,
                handTo: HandOff? = nil) async -> String? {
        isDeciding = true
        defer { isDeciding = false }
        do {
            try await workflowService.decide(
                changeRequestId: changeRequestId, order: step.order,
                WorkflowDecisionPayload(decision: decision, comment: comment.trimmingCharacters(in: .whitespacesAndNewlines)))
        } catch {
            if WorkflowDecisionError.needsRefresh(error) { await loadWorkflow() }
            return WorkflowDecisionError.message(for: error)
        }
        savedChanges += 1
        if let handTo, let change = AssigneeChange.from(changeRequest?.assignedToUserId, to: handTo.assigneeId) {
            do {
                try await changeRequestService.update(assignPayload(change))
            } catch {
                let who = handTo.assigneeId == nil ? "unassign the request" : "assign \(handTo.name ?? "the next step")"
                self.error = "Approved, but couldn’t \(who): \(error.localizedDescription)"
            }
        }
        await loadWorkflow()
        if let refreshed = try? await changeRequestService.changeRequest(id: changeRequestId) {
            changeRequest = refreshed
        }
        return nil
    }

    // MARK: - Assign

    /// Who the next step is handed to on approval: a user id, or nil for unassigned.
    struct HandOff: Equatable {
        let assigneeId: String?
        let name: String?
    }

    /// The people Assign and the hand-off offer: active users, keeping the current
    /// assignee (the picker's starting choice) even if inactive. A failure is thrown for
    /// the sheet to show.
    func assignableUsers() async throws -> [UserOption] {
        try await usersSource().pickable(keeping: [changeRequest?.assignedToUserId])
    }

    /// Only the assignee changes, as Edit sends it (null unassigns), then the request is
    /// read again. Returns why it failed, or nil once saved (or when nothing changed).
    func assign(_ assigneeId: String?) async -> String? {
        guard let change = AssigneeChange.from(changeRequest?.assignedToUserId, to: assigneeId) else { return nil }
        isSaving = true
        defer { isSaving = false }
        do {
            try await changeRequestService.update(assignPayload(change))
        } catch {
            return error.localizedDescription.isBlank ? "Couldn’t assign the request." : error.localizedDescription
        }
        savedChanges += 1
        if let refreshed = try? await changeRequestService.changeRequest(id: changeRequestId) {
            changeRequest = refreshed
        }
        return nil
    }

    private func assignPayload(_ change: AssigneeChange) -> ChangeRequestUpdatePayload {
        ChangeRequestUpdatePayload(id: changeRequestId, createdBy: currentUserId ?? "", updatedBy: currentUserId ?? "",
                                   assignedTo: change)
    }

    // MARK: - GitHub Merge

    /// Whether the request is at its template's merge step (see ChangeRequest.isAtMergeStep).
    var isAtMergeStep: Bool { changeRequest?.isAtMergeStep(workflow: workflow) ?? false }

    /// What shows under the header for a template with a merge step (the web's MergeStatus):
    /// approved at the merge step is merging; failed shows why, with Retry merge at the
    /// merge step. A failed request elsewhere shows only its reason.
    enum MergeBanner: Equatable {
        case merging
        case failed(reasons: [String], canRetry: Bool)
    }

    var mergeBanner: MergeBanner? {
        guard let changeRequest else { return nil }
        if changeRequest.status == .approved { return isAtMergeStep ? .merging : nil }
        guard changeRequest.status == .failed else { return nil }
        let reasons = changeRequest.failureReason.map { [$0] } ?? mergePullErrors
        return .failed(reasons: reasons, canRetry: isAtMergeStep && githubService != nil)
    }

    /// A failed merge with no reason of its own: the pull requests' merge errors instead.
    func loadMergeErrors() async {
        guard let githubService, let changeRequest, changeRequest.status == .failed,
              changeRequest.failureReason == nil, isAtMergeStep else {
            mergePullErrors = []
            return
        }
        guard let pulls = try? await githubService.pullRequests(changeRequestId: changeRequestId) else { return }
        mergePullErrors = pulls.compactMap { pull in
            pull.mergeError.map { "\(pull.repoFullName)#\(pull.number): \($0)" }
        }
    }

    /// Failed merge: POST merge-retry, then show where the request is now.
    func retryMerge() async {
        guard let githubService, !isRetryingMerge else { return }
        isRetryingMerge = true
        error = nil
        do {
            _ = try await githubService.retryMerge(changeRequestId: changeRequestId)
            savedChanges += 1
        } catch {
            self.error = GitHubIntegration.errorMessage(error, fallback: "Couldn’t retry the merge.")
        }
        if let refreshed = try? await changeRequestService.changeRequest(id: changeRequestId) {
            changeRequest = refreshed
        }
        await loadWorkflow()
        await loadMergeErrors()
        isRetryingMerge = false
    }

    private func performUpdate(_ payload: ChangeRequestUpdatePayload) async {
        isSaving = true
        error = nil
        do {
            try await changeRequestService.update(payload)
            savedChanges += 1
            changeRequest = try await changeRequestService.changeRequest(id: changeRequestId)
        } catch {
            self.error = error.localizedDescription
        }
        isSaving = false
    }
}
