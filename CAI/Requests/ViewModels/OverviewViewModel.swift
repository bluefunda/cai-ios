import Foundation

// MARK: - Overview
// What the Overview loads on every visit, live: every change request (both tabs, paged like
// the list), the projects and the releases. Releases only feed a card note and a panel, so
// their failure isn't the page's. A project's Overview loads that project's requests, its
// repositories and the releases of its requests.

@MainActor
final class OverviewViewModel: ObservableObject {
    @Published private(set) var rows: [ChangeRequest] = []
    @Published private(set) var projects: [RQProject] = []
    @Published private(set) var releases: [RQRelease] = []
    /// The project's repositories (project Overview), nil when they couldn't be loaded.
    @Published private(set) var repos: [ProjectRepo]?
    @Published private(set) var capped = false
    @Published private(set) var isLoading = false
    @Published private(set) var hasLoaded = false
    @Published var error: String?
    @Published private(set) var loadedAt: Date?
    @Published var now = Date()
    @Published var days: Int {
        didSet { if projectId == nil { UserDefaults.standard.set(days, forKey: Self.rangeKey) } }
    }

    static let pageSize = 50
    static let rangeKey = "requests.overviewRange"

    let projectId: String?
    private let changeRequestService: ChangeRequestServicing
    private let projectService: ProjectServicing?
    private let releaseService: ReleaseServicing?
    private let githubService: GitHubServicing?

    init(changeRequestService: ChangeRequestServicing, projectService: ProjectServicing?,
         releaseService: ReleaseServicing?, githubService: GitHubServicing? = nil, projectId: String? = nil) {
        self.changeRequestService = changeRequestService
        self.projectService = projectService
        self.releaseService = releaseService
        self.githubService = githubService
        self.projectId = projectId
        if projectId == nil {
            let saved = UserDefaults.standard.integer(forKey: Self.rangeKey)
            days = OverviewMetrics.ranges.contains(saved) ? saved : OverviewMetrics.defaultRange
        } else {
            days = OverviewMetrics.defaultRange
        }
    }

    var maxPages: Int { projectId == nil ? 40 : 20 }

    var projectNames: [String: String] {
        Dictionary(projects.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
    }

    func loadIfNeeded() async {
        guard !hasLoaded, !isLoading else { return }
        await load()
    }

    func load() async {
        isLoading = true
        error = nil
        defer {
            isLoading = false
            hasLoaded = true
        }
        do {
            if let projectService, projectId == nil {
                projects = try await projectService.listProjects(forceRefresh: false)
            }
            async let fetchedReleases = loadReleases()
            async let fetchedRepos = loadRepos()
            let (loaded, wasCapped) = try await loadRows()
            var names = projectNames
            if names.isEmpty, let projectService {
                names = Dictionary(((try? await projectService.listProjects(forceRefresh: false)) ?? [])
                    .map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
            }
            rows = loaded.map { request in
                var request = request
                if request.projectName == nil, let id = request.projectId { request.projectName = names[id] }
                return request
            }
            capped = wasCapped
            let allReleases = await fetchedReleases
            if projectId != nil {
                let ids = Set(rows.map(\.id))
                releases = allReleases.filter { ids.contains($0.changeRequestId) }
            } else {
                releases = allReleases
            }
            repos = await fetchedRepos
            loadedAt = Date()
            now = Date()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func loadRows() async throws -> ([ChangeRequest], Bool) {
        var all: [ChangeRequest] = []
        var seen = Set<String>()
        for page in 0..<maxPages {
            // archive: nil sends neither tab, so archived completed work still counts.
            let filter = ChangeRequestFilter(archive: nil, projectId: projectId, limit: Self.pageSize,
                                             offset: page * Self.pageSize)
            let pageRows = try await changeRequestService.listChangeRequests(filter: filter)
            let fresh = pageRows.filter { seen.insert($0.id).inserted }
            all += fresh
            // A short page is the last; a page with nothing new means the offset was ignored.
            if pageRows.count < Self.pageSize || fresh.isEmpty { return (all, false) }
        }
        return (all, true)
    }

    private func loadReleases() async -> [RQRelease] {
        (try? await releaseService?.listReleases(limit: nil)) ?? []
    }

    private func loadRepos() async -> [ProjectRepo]? {
        guard let projectId, let githubService else { return nil }
        return try? await githubService.projectRepos(projectId: projectId)
    }
}
