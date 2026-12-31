import Foundation

// MARK: - Releases
// The web's Releases v2 (requests/releases/ReleasesList.js) in three tabs. Ready: completed
// requests whose pull requests are all merged, one card per project; inside a project each
// request has Release (a sheet picks the versions and Release now or a date and time) and a
// menu to mark it released without deploying or hide it from Releases. Scheduled: planned
// releases by day, with how far each deploy got and Retry once it failed. Released: the
// history, newest first. A request with a platform stays on the web, which deploys it as
// part of scheduling.
//
// While a release deploys, the releases are fetched again every 10 seconds (only while the
// app is active), and a toast says when one is released or failed.

/// What the release sheet is for: a ready request, or a planned release to move.
enum ReleaseTarget: Identifiable {
    case request(ChangeRequest)
    case release(RQRelease)

    var id: String {
        switch self {
        case .request(let request): return "request-\(request.id)"
        case .release(let release): return "release-\(release.changeRequestId)"
        }
    }

    var changeRequestId: Int? {
        switch self {
        case .request(let request): return Int(request.id)
        case .release(let release): return Int(release.changeRequestId)
        }
    }

    var title: String {
        switch self {
        case .request(let request): return request.title.isBlank ? request.requestNumber : request.title
        case .release(let release): return release.title
        }
    }

    var isReschedule: Bool {
        if case .release = self { return true }
        return false
    }

    /// The planned release's own start, for Reschedule.
    var currentDate: Date? {
        if case .release(let release) = self { return release.startsAt }
        return nil
    }

    var currentHasTime: Bool {
        if case .release(let release) = self { return release.hasTime }
        return false
    }

    /// The versions a planned release deploys, kept when the versions can't be loaded.
    var storedItems: [RQDeployItem] {
        if case .release(let release) = self { return release.deployment?.items ?? [] }
        return []
    }

    /// Where the sheet's date and time start: a planned release's own start while it is
    /// still ahead (its day at the next full hour when it has no time), else the next full hour.
    func initialStart(now: Date = Date(), calendar: Calendar = .current) -> Date {
        let fallback = ReleaseDates.nextFullHour(after: now, calendar: calendar)
        guard let current = currentDate else { return fallback }
        if !currentHasTime {
            guard calendar.startOfDay(for: current) >= calendar.startOfDay(for: now) else { return fallback }
            let hour = calendar.component(.hour, from: fallback)
            let start = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: current) ?? fallback
            return start > now ? start : fallback
        }
        return current > now ? current : fallback
    }
}

/// A message at the bottom of Releases; `undoIds` offers Undo for a hide.
struct ReleaseToast: Identifiable, Equatable {
    let id = UUID()
    let message: String
    var undoIds: [Int]?
}

@MainActor
final class ReleasesListViewModel: ObservableObject {
    /// nil until the first load.
    @Published private(set) var releases: [RQRelease]?
    /// Completed, merged requests with no release yet.
    @Published private(set) var ready: [ChangeRequest] = []
    @Published private(set) var isLoading = false
    @Published var searchText: String = ""
    @Published var error: String?
    @Published var view: ReleaseView = .ready {
        didSet { if oldValue != view { project = Self.allProjects } }
    }
    /// The Project filter, or the open project on Ready; `allProjects` for none.
    @Published var project: String = ReleasesListViewModel.allProjects
    @Published private(set) var isScheduling = false
    @Published var toast: ReleaseToast?
    /// Releases just started with Release now -> when, for the Starting… chip.
    @Published private(set) var starting: [String: Date] = [:]
    @Published private(set) var now = Date()

    static let allProjects = "all"
    /// How often the releases are fetched while one deploys.
    static let pollInterval: TimeInterval = 10
    /// How long a release just started shows Starting… at most.
    static let startingWindow: TimeInterval = 120
    /// The backend takes at most 200 ids per bulk call.
    static let bulkChunk = 200
    private static let readyPageSize = 200

    private let service: ReleaseServicing
    private let changeRequestService: ChangeRequestServicing?
    private let currentUserId: String?
    /// Releases just started that the backend does not list yet: id -> (release, when).
    private var pending: [String: (release: RQRelease, at: Date)] = [:]
    private var releasesCall = 0

    init(service: ReleaseServicing, changeRequestService: ChangeRequestServicing? = nil, currentUserId: String? = nil) {
        self.service = service
        self.changeRequestService = changeRequestService
        self.currentUserId = currentUserId
    }

    // MARK: Lists

    var scheduled: [RQRelease] { ReleaseLists.scheduled(releases ?? []) }
    var released: [RQRelease] { ReleaseLists.released(releases ?? []) }

    /// The Project filter's choices for the current tab.
    var projectOptions: [(key: String, name: String)] {
        switch view {
        case .ready: return ReleaseLists.projectOptions(ready.map { (id: $0.projectId, name: $0.projectName) })
        case .scheduled: return ReleaseLists.projectOptions(scheduled.map { (id: $0.projectId, name: $0.projectName) })
        case .released: return ReleaseLists.projectOptions(released.map { (id: $0.projectId, name: $0.projectName) })
        }
    }

    /// A project not in this tab (or gone after a refresh) shows all.
    var activeProject: String {
        projectOptions.contains { $0.key == project } ? project : Self.allProjects
    }

    private var query: String { searchText.trimmingCharacters(in: .whitespaces).lowercased() }

    var visibleReady: [ChangeRequest] {
        let active = activeProject
        return ready.filter { request in
            (active == Self.allProjects || ReleaseLists.projectKey(request.projectId) == active)
                && (query.isEmpty || request.title.lowercased().contains(query)
                    || request.requestNumber.lowercased().contains(query))
        }
    }

    var visibleReleases: [RQRelease] {
        let active = activeProject
        return (view == .released ? released : scheduled).filter { release in
            (active == Self.allProjects || ReleaseLists.projectKey(release.projectId) == active)
                && (query.isEmpty || release.title.lowercased().contains(query)
                    || (release.requestId?.lowercased().contains(query) ?? false))
        }
    }

    var readyGroups: [ReadyProjectGroup] { ReleaseLists.groupByProject(visibleReady) }
    var readyTotals: [String: Int] {
        Dictionary(uniqueKeysWithValues: ReleaseLists.groupByProject(ready).map { ($0.key, $0.requests.count) })
    }
    var scheduledDays: [ReleaseDayGroup] { ReleaseLists.groupByDay(visibleReleases) }

    /// Ready with a project picked: that project's requests.
    var openProject: ReadyProjectGroup? {
        guard view == .ready, activeProject != Self.allProjects else { return nil }
        let name = projectOptions.first { $0.key == activeProject }?.name ?? ""
        return readyGroups.first ?? ReadyProjectGroup(key: activeProject, name: name, requests: [])
    }

    var isVisibleEmpty: Bool { view == .ready ? visibleReady.isEmpty : visibleReleases.isEmpty }
    var isFiltered: Bool { !query.isEmpty || activeProject != Self.allProjects }

    func count(for tab: ReleaseView) -> Int? {
        switch tab {
        case .ready: return releases == nil && error == nil ? nil : ready.count
        case .scheduled: return releases == nil ? nil : scheduled.count
        case .released: return nil
        }
    }

    // MARK: Deploy progress

    func isStarting(_ release: RQRelease) -> Bool {
        guard let since = starting[release.id] else { return false }
        return now.timeIntervalSince(since) < Self.startingWindow && release.status == .planned
            && (release.deployment == nil || release.deployment?.state == .scheduled)
    }

    /// A release is on its way: just started, deploying, or starting within a minute.
    var isInProgress: Bool {
        starting.values.contains { now.timeIntervalSince($0) < Self.startingWindow }
            || (releases ?? []).contains { ReleaseLists.isDeployInProgress($0, now: now) }
    }

    /// Runs while the screen is shown and the app active: every 10 seconds the clock moves
    /// on (so a release scheduled for later starts polling a minute before it starts) and,
    /// while one deploys, the releases are fetched again.
    func autoRefresh() async {
        now = Date()
        if isInProgress { await refreshReleases() }
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: UInt64(Self.pollInterval * 1_000_000_000))
            guard !Task.isCancelled else { return }
            now = Date()
            if isInProgress { await refreshReleases() }
        }
    }

    // MARK: Loading

    /// True once a load has finished (success or failure) — screens call
    /// `loadIfNeeded()` on appear, so switching back to a destination reconnects to
    /// data already on screen instead of refetching it (see RequestsState).
    @Published private(set) var hasLoaded = false

    func loadIfNeeded() async {
        guard !hasLoaded, !isLoading else { return }
        await load()
    }

    func load() async {
        isLoading = true
        error = nil
        releasesCall += 1
        let call = releasesCall
        async let fetchedReleases = fetchReleases()
        async let fetchedReady = loadReady()
        let (releasesResult, readyResult) = await (fetchedReleases, fetchedReady)
        switch releasesResult {
        case .success(let list):
            if call == releasesCall { applyReleases(list) }
        case .failure(let failure):
            error = failure.localizedDescription
        }
        if let readyResult { ready = readyResult }
        isLoading = false
        hasLoaded = true
    }

    private func fetchReleases() async -> Result<[RQRelease], Error> {
        do {
            return .success(try await service.listReleases(limit: nil))
        } catch {
            return .failure(error)
        }
    }

    /// Only the releases, while one deploys; Ready once a release finishes.
    func refreshReleases() async {
        releasesCall += 1
        let call = releasesCall
        guard let list = try? await service.listReleases(limit: nil), call == releasesCall else { return }
        if applyReleases(list), let fresh = await loadReady() { ready = fresh }
    }

    /// Completed, merged requests, every page. The backend leaves out ones with a release;
    /// filtered here too, for a backend that ignores `status` or `merged`.
    private func loadReady() async -> [ChangeRequest]? {
        guard let changeRequestService else { return nil }
        var all: [ChangeRequest] = []
        var offset = 0
        do {
            for _ in 0..<20 {
                let filter = ChangeRequestFilter(archive: nil, status: ChangeRequestStatus.completed.rawValue,
                                                 limit: Self.readyPageSize, offset: offset, merged: true)
                let page = try await changeRequestService.listChangeRequests(filter: filter)
                all += page.filter { item in !all.contains { $0.id == item.id } }
                guard page.count >= Self.readyPageSize else { break }
                offset += page.count
            }
        } catch {
            return all.isEmpty ? nil : all.filter(ReleaseLists.isReadyToRelease)
        }
        return all.filter(ReleaseLists.isReadyToRelease)
    }

    /// Shows fetched releases (an older backend sends no `merged`: those are hidden), keeping
    /// the ones just started that are not listed yet. Answers whether a release finished
    /// since the last fetch, after a toast for it.
    @discardableResult
    private func applyReleases(_ fetched: [RQRelease]) -> Bool {
        let at = Date()
        let merged = fetched.filter(\.merged)
        let ids = Set(merged.map(\.id))
        var kept: [RQRelease] = []
        for (id, entry) in pending {
            if ids.contains(id) || at.timeIntervalSince(entry.at) >= Self.startingWindow {
                pending[id] = nil
            } else {
                kept.append(entry.release)
            }
        }
        let next = merged + kept
        let before = Dictionary((releases ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let finished = next.filter { release in
            ReleaseLists.isDeployFinished(release) && before[release.id] != nil
                && !ReleaseLists.isDeployFinished(before[release.id])
        }
        releases = next
        now = at
        starting = starting.filter { id, since in
            let release = next.first { $0.id == id }
            let movedOn = release.map { $0.status != .planned || ($0.deployment.map { $0.state != .scheduled } ?? false) } ?? false
            return !movedOn && at.timeIntervalSince(since) < Self.startingWindow
        }
        if !finished.isEmpty {
            toast = ReleaseToast(message: finished.map(ReleaseLists.finishedMessage).joined(separator: " · "))
        }
        return !finished.isEmpty
    }

    // MARK: Releasing

    /// The versions each repo of the target can be released at.
    func versions(for target: ReleaseTarget) async throws -> [RQVersionRepo] {
        guard let id = target.changeRequestId else { return [] }
        return try await service.versions(changeRequestId: id)
    }

    /// Schedules or moves the target to start at `when` (now, for Release now), deploying
    /// `deploy` when given. Returns the error to show, or nil.
    func schedule(_ target: ReleaseTarget, at when: Date, deploy: ReleaseDeployPayload? = nil) async -> String? {
        guard let userId = currentUserId, let id = target.changeRequestId else { return "Sign in to schedule releases." }
        isScheduling = true
        do {
            switch target {
            case .request:
                try await service.schedule(ReleaseSchedulePayload(
                    changeRequestId: id, description: target.title,
                    plannedOn: ReleaseSchedulePayload.plannedOn(when), createdBy: userId, deploy: deploy))
            case .release(let release):
                try await service.reschedule(ReleaseSchedulePayload(
                    changeRequestId: id, description: release.description ?? release.title,
                    plannedOn: ReleaseSchedulePayload.plannedOn(when), updatedBy: userId, deploy: deploy))
            }
        } catch {
            isScheduling = false
            return error.localizedDescription
        }
        isScheduling = false
        if when <= Date().addingTimeInterval(ReleaseLists.soon) { startRelease(target, at: when, deploy: deploy) }
        await load()
        return nil
    }

    /// Right after Release now: the row with Starting…, before the backend lists it.
    private func startRelease(_ target: ReleaseTarget, at when: Date, deploy: ReleaseDeployPayload?) {
        guard let id = target.changeRequestId.map(String.init) else { return }
        let at = Date()
        var list = releases ?? []
        if let index = list.firstIndex(where: { $0.id == id }) {
            var release = list[index]
            release.status = .planned
            release.plannedOn = when
            release.hasTime = true
            if var deployment = release.deployment {
                deployment.state = .scheduled
                deployment.scheduledFor = when
                deployment.reason = ""
                release.deployment = deployment
            }
            list[index] = release
        } else {
            var release = RQRelease(changeRequestId: id, requestId: nil, name: target.title, description: nil,
                                    status: .planned, plannedOn: when, merged: true, hasTime: true)
            if case .request(let request) = target {
                release = RQRelease(changeRequestId: id, requestId: request.requestNumber, name: target.title,
                                    description: nil, status: .planned, plannedOn: when, merged: true,
                                    projectId: request.projectId, projectName: request.projectName, hasTime: true)
            }
            if let deploy, !deploy.items.isEmpty {
                release.deployment = RQDeployment(state: .scheduled, scheduledFor: when, items: deploy.items.map {
                    RQDeployItem(repoFullName: $0.repoFullName, tag: $0.tag)
                })
            }
            pending[id] = (release, at)
            list.append(release)
        }
        releases = list
        starting[id] = at
        now = at
    }

    /// A failed deploy again, with the versions it had.
    func retry(_ release: RQRelease) async {
        guard let id = Int(release.changeRequestId) else { return }
        isScheduling = true
        do {
            try await service.retry(changeRequestId: id)
        } catch {
            isScheduling = false
            self.error = error.localizedDescription
            return
        }
        isScheduling = false
        await load()
    }

    /// Released without deploying: out of Ready, into Released.
    func markReleased(_ ids: [Int]) async {
        isScheduling = true
        do {
            let result = try await runBulk(ids) { try await self.service.markReleased($0, note: "") }
            toast = ReleaseToast(message: Self.withSkipped("Marked \(result.done.count) as released", result.skipped))
        } catch {
            toast = ReleaseToast(message: error.localizedDescription)
        }
        isScheduling = false
        await load()
    }

    /// Out of Releases without releasing; Undo in the toast brings them back.
    func hide(_ ids: [Int]) async {
        isScheduling = true
        do {
            let result = try await runBulk(ids) { try await self.service.hide($0) }
            toast = ReleaseToast(message: Self.withSkipped("Hid \(result.done.count) from Releases", result.skipped),
                                 undoIds: result.done.isEmpty ? nil : result.done)
        } catch {
            toast = ReleaseToast(message: error.localizedDescription)
        }
        isScheduling = false
        await load()
    }

    func undoHide(_ ids: [Int]) async {
        toast = nil
        do {
            _ = try await runBulk(ids) { try await self.service.unhide($0) }
            toast = ReleaseToast(message: "Back in Ready")
        } catch {
            toast = ReleaseToast(message: error.localizedDescription)
        }
        await load()
    }

    /// Runs a bulk call in chunks of 200, one at a time (each is one transaction on the
    /// backend); answers the ids it did (every id sent when the answer has none) and the
    /// ones it skipped.
    private func runBulk(_ ids: [Int], _ call: ([Int]) async throws -> ReleaseBulkResponse)
        async throws -> (done: [Int], skipped: [ReleaseBulkResponse.Skipped]) {
        var done: [Int] = []
        var skipped: [ReleaseBulkResponse.Skipped] = []
        var start = 0
        while start < ids.count {
            let chunk = Array(ids[start..<min(start + Self.bulkChunk, ids.count)])
            let response = try await call(chunk)
            done += response.done ?? chunk
            skipped += response.skipped
            start += Self.bulkChunk
        }
        return (done, skipped)
    }

    private static func withSkipped(_ message: String, _ skipped: [ReleaseBulkResponse.Skipped]) -> String {
        skipped.isEmpty ? message : "\(message) (\(skipped.count) skipped)"
    }

    // MARK: Release settings

    @Published private(set) var releaseCycle: RQReleaseCycle?
    @Published private(set) var customReleases: [RQCustomRelease] = []

    func loadSettings() async -> String? {
        do {
            releaseCycle = try await service.releaseCycle() ?? .default
            customReleases = (try? await service.customReleases()) ?? []
            return nil
        } catch {
            releaseCycle = .default
            return error.localizedDescription
        }
    }

    func saveReleaseCycle(_ cycle: RQReleaseCycle) async -> String? {
        guard let userId = currentUserId else { return "Sign in to change release settings." }
        if !cycle.frequency.usesWeekday, cycle.dayOfMonth == nil { return "Pick the day of the month." }
        isScheduling = true
        defer { isScheduling = false }
        do {
            try await service.saveReleaseCycle(ReleaseCyclePayload(cycle, createdBy: userId))
            releaseCycle = cycle
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func addCustomRelease(on day: Date, at time: ReleaseTime) async -> String? {
        guard let userId = currentUserId else { return "Sign in to add a release date." }
        isScheduling = true
        defer { isScheduling = false }
        do {
            try await service.addCustomRelease(CustomReleasePayload(day: day, time: time, createdBy: userId))
            customReleases = (try? await service.customReleases()) ?? customReleases
            return nil
        } catch {
            return error.localizedDescription
        }
    }

}
