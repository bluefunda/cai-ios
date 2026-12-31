import SwiftUI

// MARK: - Requests State
// Everything the Requests space keeps alive while the user moves between destinations
// and spaces. Owned by AppShell, like trm-ios's per-section view-model boxes: only one
// destination's view (and its one NavigationStack) is ever mounted (see AppShell.content
// and P6), so the loaded view models live here instead of in the views, and switching
// back reconnects to data that's already on screen rather than refetching it.
//
// The sidebar reads it too: quick filters drive `changeRequests`, and recently viewed
// rows push onto `requestsPath`.

enum ChangeRequestViewMode: String, CaseIterable {
    case list, grid

    /// The profile's spelling: "list" or "board".
    var wireValue: String { self == .grid ? "board" : "list" }

    init?(wire: String?) {
        switch wire {
        case "board": self = .grid
        case "list": self = .list
        default: return nil
        }
    }
}

/// The stack a change request's detail was pushed on. Back, and closing it after a
/// delete, return there — a request opened (or created) from a project returns to that
/// project, not the Requests list (web #322).
enum RequestDetailOrigin: Equatable {
    case requests, project, release
}

@MainActor
final class RequestsState: ObservableObject {
    @Published private(set) var changeRequests: ChangeRequestListViewModel?
    @Published private(set) var projects: ProjectsListViewModel?
    @Published private(set) var releases: ReleasesListViewModel?
    @Published private(set) var teams: TeamsListViewModel?
    @Published private(set) var a4h: A4HSessionViewModel?
    @Published private(set) var messages: MessagesListViewModel?
    @Published private(set) var overview: OverviewViewModel?

    /// The Requests destination's NavigationStack path (change request ids).
    @Published var requestsPath: [String] = []
    /// The Projects destination's path (a project, then its requests), kept here like
    /// `requestsPath` so switching to the Assistant and back returns to the same screen.
    @Published var projectsPath = NavigationPath()
    /// The paths put aside while another destination is on screen (see `leave` / `enter`).
    private var parkedRequestsPath: [String] = []
    private var parkedProjectsPath = NavigationPath()
    /// Goes up when a request is saved or deleted, so lists that aren't the Requests
    /// destination's own (a project's requests) reload too.
    @Published var requestsChanged = 0
    /// The one List / Board choice for every request list, saved on the profile
    /// (`preferences.viewMode`) so every device shows the same one; a local copy opens on it at once.
    @Published var viewMode: ChangeRequestViewMode = RequestsState.storedViewMode() {
        didSet {
            guard viewMode != oldValue, !isApplyingSavedViewMode else { return }
            viewModeChosen = true
            UserDefaults.standard.set(viewMode.wireValue, forKey: Self.viewModeKey)
            saveViewMode()
        }
    }
    static let viewModeKey = "requests.viewMode"
    private var isApplyingSavedViewMode = false
    /// The user's own switch this session: a late profile answer mustn't undo it.
    private var viewModeChosen = false
    private var viewModeSave: Task<Void, Never>?

    static func storedViewMode(defaults: UserDefaults = .standard) -> ChangeRequestViewMode {
        ChangeRequestViewMode(wire: defaults.string(forKey: viewModeKey)) ?? .grid
    }

    /// The profile's saved choice wins over the local copy, unless the user already switched.
    func applySavedViewMode(_ wire: String?) {
        guard !viewModeChosen, let mode = ChangeRequestViewMode(wire: wire), mode != viewMode else { return }
        isApplyingSavedViewMode = true
        viewMode = mode
        isApplyingSavedViewMode = false
        UserDefaults.standard.set(mode.wireValue, forKey: Self.viewModeKey)
    }

    private func saveViewMode() {
        viewModeSave?.cancel()
        guard let services, let userId = currentUserId else { return }
        let mode = viewMode.wireValue
        viewModeSave = Task {
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard !Task.isCancelled else { return }
            try? await services.profileService.saveViewMode(mode, userId: userId)
        }
    }

    private func loadSavedViewMode() {
        guard let services, let userId = currentUserId else { return }
        Task { [weak self] in
            let profile = try? await services.profileService.fetchProfile(userId: userId)
            self?.applySavedViewMode(profile?.viewMode)
        }
    }
    /// Set by ⌘N (or the toolbar) while the Requests space is active.
    @Published var isCreatingRequest = false
    /// New Request from an assistant answer ("Create change request…"), from any space.
    @Published var newRequestPrefill: NewRequestPrefill?
    /// Why a new request's GitHub issue wasn't created, by change request id: its detail
    /// shows the notice until dismissed.
    @Published var githubIssueNotices: [String: String] = [:]

    let recents: RecentRequestsStore

    private(set) var services: RequestsServices?
    private(set) var currentUserId: String?

    /// `nil` builds the standard store here rather than in a default argument — default
    /// arguments are evaluated outside the main actor, and the store is main-actor bound.
    init(recents: RecentRequestsStore? = nil) {
        self.recents = recents ?? RecentRequestsStore()
    }

    /// Builds the view models for this user. Cheap — nothing loads until a screen asks.
    /// A different user (or no user) drops everything, including recently viewed, so one
    /// account's requests never linger into another's session.
    func configure(services: RequestsServices?, currentUserId: String?) {
        let servicesChanged = (self.services == nil) != (services == nil)
        guard currentUserId != self.currentUserId || servicesChanged else { return }
        let userChanged = self.currentUserId != nil && currentUserId != self.currentUserId
        self.services = services
        self.currentUserId = currentUserId
        requestsPath = []
        projectsPath = NavigationPath()
        parkedRequestsPath = []
        parkedProjectsPath = NavigationPath()
        githubIssueNotices = [:]
        if userChanged { recents.removeAll() }

        guard let services, currentUserId != nil else {
            changeRequests = nil
            projects = nil
            releases = nil
            teams = nil
            a4h = nil
            messages = nil
            overview = nil
            return
        }
        viewModeChosen = false
        loadSavedViewMode()
        overview = OverviewViewModel(changeRequestService: services.changeRequestService,
                                     projectService: services.projectService, releaseService: services.releaseService)
        changeRequests = ChangeRequestListViewModel(
            service: services.changeRequestService,
            workflowService: services.workflowService,
            currentUserId: currentUserId
        )
        projects = ProjectsListViewModel(service: services.projectService)
        releases = ReleasesListViewModel(
            service: services.releaseService, changeRequestService: services.changeRequestService,
            currentUserId: currentUserId)
        teams = TeamsListViewModel(service: services.teamService)
        a4h = A4HSessionViewModel(service: services.a4hService)
        messages = MessagesListViewModel(service: services.messagesService, currentUserId: currentUserId,
                                         attachmentService: services.attachmentService)
    }

    /// New Request's form, with its draft (per user, and per project when started from one).
    func makeNewRequestModel(lockedProjectId: String? = nil) -> NewChangeRequestViewModel? {
        guard let services else { return nil }
        return NewChangeRequestViewModel(
            changeRequestService: services.changeRequestService,
            projectService: services.projectService,
            referenceDataService: services.referenceDataService,
            sources: NewRequestFormSources(admin: services.adminService,
                                           suggestTitle: services.suggestRequestTitle),
            currentUserId: currentUserId,
            lockedProjectId: lockedProjectId,
            draftStore: draftStore(projectId: lockedProjectId),
            githubService: services.githubService,
            onGitHubIssueNotice: { [weak self] id, notice in self?.githubIssueNotices[id] = notice }
        )
    }

    func makeNewConversationModel() -> NewConversationViewModel? {
        guard let services else { return nil }
        let adminService = services.adminService
        let changeRequests = services.changeRequestService
        let userId = currentUserId
        return NewConversationViewModel(
            messagesService: services.messagesService,
            searchUsers: { _ in try await adminService.allUsers() },
            currentUserId: currentUserId,
            // `#` in the topic: the user's own requests first, then everyone's.
            searchRequests: { query in
                var filter = ChangeRequestFilter(archive: false, limit: 20)
                if let number = Int(query) { filter.id = String(number) } else { filter.description = query }
                let all = (try? await changeRequests.listChangeRequests(filter: filter)) ?? []
                let mine = all.filter { $0.requestedByUserId == userId || $0.assignedToUserId == userId }
                return Array((mine + all.filter { request in !mine.contains { $0.id == request.id } }).prefix(8))
            }
        )
    }

    /// Where New Request keeps its draft. Injectable so tests use their own defaults.
    var draftDefaults: UserDefaults = .standard

    func draftStore(projectId: String?) -> NewRequestDraftStore? {
        guard let currentUserId else { return nil }
        return NewRequestDraftStore(userId: currentUserId, projectId: projectId, defaults: draftDefaults)
    }

    /// Opens a change request on the Requests destination's stack.
    func openRequest(id: String) {
        requestsPath = [id]
    }

    // MARK: Leaving and coming back

    /// The shell went from one destination to another: an open request never stays on
    /// screen over the next one, and is back when its destination is.
    func moved(from old: SidebarDestination, to new: SidebarDestination) {
        if case .requests(let left) = old { leave(left) }
        if case .requests(let entered) = new { enter(entered) }
    }

    /// Another destination replaces `destination`. iPad/Mac's split view keeps a screen
    /// pushed on the detail column's stack on show over whatever replaces that stack (a chat
    /// picked from the Assistant stayed hidden behind the request), so the stack is emptied,
    /// its path put aside for `enter`.
    func leave(_ destination: RequestsDestination) {
        switch destination {
        case .requests:
            parkedRequestsPath = requestsPath
            requestsPath = []
        case .projects:
            parkedProjectsPath = projectsPath
            projectsPath = NavigationPath()
        default:
            break
        }
    }

    /// `destination` is back on screen: it returns to the screen it was left on, unless
    /// something already opened another (`openRequest`, a link).
    func enter(_ destination: RequestsDestination) {
        switch destination {
        case .requests:
            if requestsPath.isEmpty { requestsPath = parkedRequestsPath }
            parkedRequestsPath = []
        case .projects:
            if projectsPath.isEmpty { projectsPath = parkedProjectsPath }
            parkedProjectsPath = NavigationPath()
        default:
            break
        }
    }

    // MARK: Messages badge and opening a conversation

    /// Conversations with unread messages, for the sidebar's Messages badge (as on the
    /// web: three unread messages from one person count as 1).
    /// Conversations with unread messages, as last read from the server.
    @Published private(set) var unreadConversationIds: Set<String> = []
    /// The conversation open on screen, which never counts: it's being read, so the badge
    /// drops the moment it opens rather than once the server has recorded the read.
    @Published var openConversationId: String?
    var unreadConversations: Int {
        unreadConversationIds.subtracting(openConversationId.map { [$0] } ?? []).count
    }
    /// A conversation to open on the Messages destination (from the notifications bell);
    /// MessagesView opens it and clears this.
    @Published var pendingConversationId: String?

    /// Re-reads the conversation list for the badge. CAI's sidebar calls it on a timer
    /// while BlueRequests is available and the app is in the foreground.
    func refreshMessagesBadge() async {
        guard let messages else {
            unreadConversationIds = []
            return
        }
        if messages.hasLoaded {
            await messages.refreshQuietly()
        } else {
            await messages.loadIfNeeded()
        }
        unreadConversationIds = messages.unreadConversationIds
    }

    func openConversation(id: String) {
        pendingConversationId = id
    }

    /// After a request is deleted from its detail: it leaves recently viewed, and the
    /// lists reload. Back on the Requests list, an archived request's list opens on the
    /// Archive tab, where it was (web #320); a project's list just drops it.
    func didDeleteRequest(id: String, wasArchived: Bool, origin: RequestDetailOrigin) async {
        recents.remove(id: id)
        requestsChanged += 1
        if origin == .requests, wasArchived, let changeRequests, changeRequests.archiveTab != .archived {
            // Changing the tab reloads the list.
            changeRequests.archiveTab = .archived
        } else {
            await changeRequests?.load()
        }
    }

    /// ⌘R and pull-to-refresh: reloads whichever list `destination` shows.
    func refresh(_ destination: RequestsDestination) async {
        switch destination {
        case .overview: await overview?.load()
        case .requests: await changeRequests?.load()
        case .projects: await projects?.load(forceRefresh: true)
        case .releases: await releases?.load()
        case .teams: await teams?.load(forceRefresh: true)
        case .messages: await messages?.load()
        case .a4h: await a4h?.refresh()
        // These screens own their state and reload on pull-to-refresh.
        case .git, .userManagement, .requestTemplates, .manageTeams, .configurations: break
        }
    }
}
