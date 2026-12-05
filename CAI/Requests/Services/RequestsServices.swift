import SwiftUI

// MARK: - Requests Services
// One shared RequestsAPIClient (and its token-provider closure) backing every
// BlueRequests domain service, so services never need their own token-refresh logic —
// they all defer to cai's AuthManager, the app's single identity (P1). Ported from
// trm-ios's AppServices.

struct RequestsServices {
    let changeRequestService: ChangeRequestServicing
    let workflowService: ChangeRequestWorkflowServicing
    let commentService: CommentServicing
    let notificationsService: NotificationsServicing
    let inboxService: InboxServicing
    let profileService: ProfileServicing
    let projectService: ProjectServicing
    let releaseService: ReleaseServicing
    let referenceDataService: ReferenceDataServicing
    let attachmentService: AttachmentServicing
    let crFileService: CRFileServicing
    let teamService: TeamServicing
    let messagesService: MessagesServicing
    let adminService: AdminServicing
    let githubService: GitHubServicing
    let deviceService: DeviceServicing
    let a4hService: A4HServicing
    /// The signed-in user's Keycloak realm, read when needed (it can change on sign-in):
    /// the first path segment of the request's web link (see ChangeRequest.webURL).
    let realm: @MainActor () -> String
    /// A suggested name for a new change request, from its description (cai-bff's
    /// /requests/suggest-title, through the same BFF base URL and token as chat).
    let suggestRequestTitle: (_ description: String) async throws -> String

    init(authManager: AuthManager, useFixtures: Bool = BFFeatureFlags.requestsFixtures) {
        realm = { [weak authManager] in authManager?.realm ?? "individual" }
        if useFixtures {
            // No suggestion: the form falls back to the description's first sentence.
            suggestRequestTitle = { _ in "" }
            projectService = FixtureProjectService()
            changeRequestService = FixtureChangeRequestService()
            workflowService = FixtureChangeRequestWorkflowService()
            commentService = FixtureCommentService()
            notificationsService = FixtureNotificationsService()
            inboxService = FixtureInboxService()
            profileService = FixtureProfileService()
            releaseService = FixtureReleaseService()
            referenceDataService = FixtureReferenceDataService()
            attachmentService = FixtureAttachmentService()
            crFileService = FixtureCRFileService()
            teamService = FixtureTeamService()
            messagesService = FixtureMessagesService()
            adminService = FixtureAdminService()
            githubService = FixtureGitHubService()
            deviceService = FixtureDeviceService()
            a4hService = FixtureA4HService()
            return
        }

        // validAccessToken() refreshes when near expiry. A nil here means there's no
        // usable session at all; this client never ends one itself (see RequestsAPIError).
        let client = RequestsAPIClient(baseURL: AppConfig.requestsBaseURL) { [weak authManager] in
            guard let token = await authManager?.validAccessToken() else {
                throw RequestsAPIError.notSignedIn
            }
            return token
        }
        let currentUserProvider: @Sendable () async -> User? = { [weak authManager] in await authManager?.currentUser }
        let bff = BFFAPIService.make(baseURL: AppConfig.bffBaseURL, authManager: authManager)
        suggestRequestTitle = { try await bff.suggestRequestTitle(description: $0) }

        projectService = ProjectService(client: client)
        changeRequestService = ChangeRequestService(client: client, projectService: projectService)
        workflowService = ChangeRequestWorkflowService(client: client)
        commentService = CommentService(client: client, currentUserProvider: currentUserProvider)
        notificationsService = NotificationsService(client: client, currentUserProvider: currentUserProvider)
        inboxService = InboxService(client: client)
        profileService = ProfileService(client: client)
        releaseService = ReleaseService(client: client)
        referenceDataService = ReferenceDataService(client: client)
        attachmentService = AttachmentService(client: client, currentUserProvider: currentUserProvider)
        crFileService = CRFileService(client: client)
        teamService = TeamService(client: client)
        messagesService = MessagesService(client: client, currentUserProvider: currentUserProvider)
        adminService = AdminService(client: client)
        githubService = GitHubService(client: client)
        deviceService = DeviceService(client: client)
        a4hService = A4HService(client: client)
    }
}

// MARK: - Environment Injection

private struct RequestsServicesKey: EnvironmentKey {
    /// No default instance on purpose: CAIApp sets this explicitly, and a missing value
    /// should fail loudly in previews/tests rather than silently talk to the network
    /// with no auth.
    static let defaultValue: RequestsServices? = nil
}

extension EnvironmentValues {
    var requestsServices: RequestsServices? {
        get { self[RequestsServicesKey.self] }
        set { self[RequestsServicesKey.self] = newValue }
    }
}

/// Whether the signed-in user has the Requests space (flag + an organization), for views that
/// can't take WorkspaceStore as an environment object — Settings is presented from more
/// than one place, and a missing environment object crashes (cai-ios#254). Defaults to
/// false, so anything that doesn't set it simply hides Requests UI.
private struct IsRequestsAvailableKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var isRequestsAvailable: Bool {
        get { self[IsRequestsAvailableKey.self] }
        set { self[IsRequestsAvailableKey.self] = newValue }
    }
}
