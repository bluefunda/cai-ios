import Foundation

/// Active/Archive tabs — maps directly to `ChangeRequestFilter.archive`, a real server-side
/// facet (trm's own "Active" tab default is archive=false; see that field's doc comment).
enum ChangeRequestArchiveTab: String, CaseIterable {
    case active, archived

    var displayName: String { self == .active ? "Active" : "Archive" }
}

/// The Filter sheet's server-side fields — Owner/Assignee/Severity/Type all map directly to
/// existing `ChangeRequestFilter` query params. Applied as a batch (one refetch) rather than
/// one fetch per field, since a sheet visit usually changes more than one at once.
struct ChangeRequestAdvancedFilters: Equatable {
    var ownerIsMe = true      // Request Owner: Me vs Anyone
    var assigneeIsMe = true   // Assignee: Me vs Anyone — both default true to match the
                               // app's original launch behavior (equivalent to the old `.mine`)
    /// A specific other person, when the Me toggle is off (the web's user lists); nil = Anyone.
    var ownerId: String?
    var assigneeId: String?
    /// Severity and request type ids, as the web's filter sends them: trm-backend-go parses
    /// both as UUIDs and answers an empty list for anything else. nil = Any.
    var severity: String?
    var requestTypeId: String?

    /// Everyone's requests: a project's list starts here, as on the web (its Filter
    /// narrows from there), while the Requests destination starts on Me/Me.
    static let anyone = ChangeRequestAdvancedFilters(ownerIsMe: false, assigneeIsMe: false)

    /// Narrowed past the Me/Anyone presets.
    var isCustom: Bool {
        severity != nil || requestTypeId != nil || (!ownerIsMe && ownerId != nil) || (!assigneeIsMe && assigneeId != nil)
    }
}

/// One active Owner / Assignee / Priority / Type filter, shown under the search field as a
/// removable chip. Status and the Active/Archive tab have their own controls.
struct ActiveFilterChip: Identifiable, Equatable {
    enum Field: CaseIterable { case owner, assignee, priority, type }
    let field: Field
    let label: String
    var id: Field { field }
}

/// What the list shows when nothing is left to show.
enum ChangeRequestEmptyState: Equatable {
    /// A filtered text search found nothing: offer to search all requests.
    case searchAll
    case noSearchResults
    case noFilterMatches
}

@MainActor
final class ChangeRequestListViewModel: ObservableObject {
    @Published private(set) var changeRequests: [ChangeRequest] = []
    @Published private(set) var isLoading = false
    @Published var error: String?
    /// A board drop that changed the status but not the stage, said as a note.
    @Published var notice: String?

    /// Server-side facets — changing either re-queries the server (matching trm's own
    /// architecture for these fields).
    @Published var archiveTab: ChangeRequestArchiveTab = .active {
        didSet {
            guard oldValue != archiveTab else { return }
            scheduleLoad()
        }
    }
    @Published var advancedFilters: ChangeRequestAdvancedFilters {
        didSet {
            guard oldValue != advancedFilters else { return }
            scheduleLoad()
        }
    }

    /// Cancels any still-in-flight load before starting a new one, so switching Active/Archive
    /// (or Filter-sheet fields) quickly can't let a slow, now-stale request's result — success
    /// or failure — land after a newer one and clobber what's already correctly on screen.
    private var loadTask: Task<Void, Never>?

    private func scheduleLoad() {
        loadTask?.cancel()
        loadTask = Task { await load() }
    }

    /// Status (List-mode chips or the Filter sheet) and search are server-side facets too,
    /// as on the web, so they reach every request and not just the loaded page. The loaded
    /// rows are also filtered in memory meanwhile, so results change as soon as you type;
    /// the debounced server query then replaces them.
    @Published private(set) var statusFilter: ChangeRequestStatus?
    @Published var searchText: String = "" {
        didSet {
            guard oldValue != searchText else { return }
            searchTask?.cancel()
            searchTask = Task { [weak self] in
                try? await Task.sleep(for: Self.searchDebounce)
                guard !Task.isCancelled else { return }
                self?.scheduleLoad()
            }
        }
    }
    private var searchTask: Task<Void, Never>?
    static let searchDebounce: Duration = .milliseconds(350)

    func setStatusFilter(_ status: ChangeRequestStatus?) {
        guard status != statusFilter else { return }
        statusFilter = status
        scheduleLoad()
    }

    /// How the search box maps onto the backend's facets: digits look up one request by
    /// id; other text goes as `description`, which the server matches against the title
    /// and the request number (so "CR-1030" finds its request too), not the description.
    static func serverSearch(for text: String) -> (description: String, id: String?) {
        let query = text.trimmingCharacters(in: .whitespaces)
        if query.isEmpty { return ("", nil) }
        if query.allSatisfy(\.isNumber) { return ("", query) }
        return (query, nil)
    }

    /// A search for one request by its number: digits (the id) or a display number like
    /// "CR-1030". It looks across every request, so it's sent with no filters at all.
    static func isNumberSearch(_ text: String) -> Bool {
        let query = text.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return false }
        return query.allSatisfy(\.isNumber)
            || query.range(of: #"^[A-Za-z]+-\d+$"#, options: .regularExpression) != nil
    }

    var isNumberSearch: Bool { Self.isNumberSearch(searchText) }

    /// A filtered text search that found nothing: the empty state offers to search all
    /// requests instead (the filters cleared, the search kept). The starting "Me" owner and
    /// assignee count as filters.
    var offersSearchAllRequests: Bool {
        !searchText.trimmingCharacters(in: .whitespaces).isEmpty && !isNumberSearch
            && isFiltered && filteredChangeRequests.isEmpty
    }

    /// The list's empty state (list and board alike), or nil while there are rows.
    var emptyState: ChangeRequestEmptyState? {
        guard filteredChangeRequests.isEmpty else { return nil }
        if offersSearchAllRequests { return .searchAll }
        return searchText.trimmingCharacters(in: .whitespaces).isEmpty ? .noFilterMatches : .noSearchResults
    }

    // MARK: Active filter chips

    /// Names for the ids the Filter sheet picked (people, priorities, types), so chips can
    /// show them. Kept as the sheet applies; ids aren't renamed by anything else.
    @Published private(set) var filterLabels: [String: String] = [:]

    func rememberFilterLabels(_ labels: [String: String]) {
        filterLabels.merge(labels) { _, new in new }
    }

    var activeFilterChips: [ActiveFilterChip] {
        Self.chips(for: advancedFilters, labels: filterLabels)
    }

    /// Owner and Assignee as Me or a person (Anyone shows nothing), then Priority and Type.
    static func chips(for filters: ChangeRequestAdvancedFilters, labels: [String: String]) -> [ActiveFilterChip] {
        func person(_ isMe: Bool, _ id: String?) -> String? {
            if isMe { return "Me" }
            return id.map { labels[$0] ?? "Someone" }
        }
        var chips: [ActiveFilterChip] = []
        if let owner = person(filters.ownerIsMe, filters.ownerId) {
            chips.append(ActiveFilterChip(field: .owner, label: "Owner: \(owner)"))
        }
        if let assignee = person(filters.assigneeIsMe, filters.assigneeId) {
            chips.append(ActiveFilterChip(field: .assignee, label: "Assignee: \(assignee)"))
        }
        if let severity = filters.severity {
            chips.append(ActiveFilterChip(field: .priority, label: "Priority: \(labels[severity] ?? "Selected")"))
        }
        if let type = filters.requestTypeId {
            chips.append(ActiveFilterChip(field: .type, label: "Type: \(labels[type] ?? "Selected")"))
        }
        return chips
    }

    /// A chip's ✕: clears that one filter (one refetch).
    func removeFilter(_ field: ActiveFilterChip.Field) {
        var filters = advancedFilters
        switch field {
        case .owner: filters.ownerIsMe = false; filters.ownerId = nil
        case .assignee: filters.assigneeIsMe = false; filters.assigneeId = nil
        case .priority: filters.severity = nil
        case .type: filters.requestTypeId = nil
        }
        advancedFilters = filters
    }

    /// "Clear all": every chip's filter at once.
    func clearAllFilters() {
        advancedFilters = .anyone
    }

    /// "Search all requests": clears every filter, keeping the search text.
    func searchAllRequests() {
        setStatusFilter(nil)
        advancedFilters = .anyone
    }

    var filteredChangeRequests: [ChangeRequest] {
        var result = changeRequests
        // A number search ignores the filters, so its result isn't filtered back out.
        if let statusFilter, !isNumberSearch {
            result = result.filter { $0.status == statusFilter }
        }
        let query = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        if !query.isEmpty {
            // The same fields the server search covers (title, request number, id), so
            // server results aren't filtered back out.
            result = result.filter {
                $0.title.lowercased().contains(query)
                    || $0.requestNumber.lowercased().contains(query)
                    || $0.id == query
            }
        }
        return result
    }

    private let service: ChangeRequestServicing
    private let workflowService: ChangeRequestWorkflowServicing?
    private let currentUserId: String?
    /// Scopes this list to one project's change requests — set only by Project Detail's
    /// embedded list, nil for the top-level Requests screen.
    private let projectId: String?

    /// Where the list starts: Me/Me for the Requests destination, anyone for a project's list.
    let defaultAdvancedFilters: ChangeRequestAdvancedFilters

    init(service: ChangeRequestServicing, workflowService: ChangeRequestWorkflowServicing? = nil,
         currentUserId: String?, projectId: String? = nil) {
        self.service = service
        self.workflowService = workflowService
        self.currentUserId = currentUserId
        self.projectId = projectId
        defaultAdvancedFilters = projectId == nil ? ChangeRequestAdvancedFilters() : .anyone
        advancedFilters = defaultAdvancedFilters
    }

    /// The Filter button shows as on whenever anything narrows the list, including the
    /// Requests list's starting Me/Me; the sheet's Reset clears it all (as the web's Clear filter).
    var isFiltered: Bool {
        statusFilter != nil || advancedFilters != .anyone
    }

    /// True once a load has finished (success or failure) — screens call
    /// `loadIfNeeded()` on appear, so switching back to a destination reconnects to
    /// data already on screen instead of refetching it (see RequestsState).
    @Published private(set) var hasLoaded = false

    func loadIfNeeded() async {
        guard !hasLoaded, !isLoading else { return }
        await load()
    }

    /// The web's CHANGE_REQUEST_PAGE_SIZE.
    static let pageSize = 50
    @Published private(set) var hasMore = false
    @Published private(set) var isLoadingMore = false
    /// Cards dropped on the board whose save hasn't finished: each shows in its new
    /// column with a spinner until the reload, and goes back if the save fails.
    @Published private(set) var moving: [String: ChangeRequestStatus] = [:]

    func load() async {
        isLoading = true
        error = nil
        do {
            let result = try await service.listChangeRequests(filter: filter(offset: 0))
            guard !Task.isCancelled else { return }
            changeRequests = result
            hasMore = result.count >= Self.pageSize
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
        guard !Task.isCancelled else { return }
        isLoading = false
        hasLoaded = true
    }

    /// The next page, as the web's List view loads on scroll. Rows already shown are
    /// skipped, in case the list shifted between pages.
    func loadMore() async {
        guard hasMore, !isLoading, !isLoadingMore else { return }
        isLoadingMore = true
        do {
            let page = try await service.listChangeRequests(filter: filter(offset: changeRequests.count))
            let known = Set(changeRequests.map(\.id))
            changeRequests += page.filter { !known.contains($0.id) }
            hasMore = page.count >= Self.pageSize
        } catch {
            self.error = error.localizedDescription
        }
        isLoadingMore = false
    }

    /// The board's drag and drop, as the web's Grid view does it on drop
    /// (changeRequestUpdateFunc → updatestatus): the status update, then the matching stage
    /// move (see `boardStageTarget`), then a reload so the card lands in its new column.
    /// Only the status update can fail the move: a refused stage move (workflow
    /// enforcement answers 409 workflow_enforced, which trm-gw turned into a bare 500)
    /// keeps the new status with the stage unchanged, as on trm and the web, and says so
    /// in `notice`.
    func move(_ id: String, to status: ChangeRequestStatus) async {
        guard moving[id] == nil,
              let current = changeRequests.first(where: { $0.id == id }),
              current.status.boardColumn != status else { return }
        moving[id] = status
        notice = nil
        defer { moving[id] = nil }
        do {
            try await service.update(ChangeRequestUpdatePayload(
                id: id,
                createdBy: currentUserId ?? "",
                updatedBy: currentUserId ?? "",
                status: status.rawValue
            ))
            var stageMoved = true
            if let workflowService, let userId = currentUserId, let numericId = Int(id),
               let stage = current.boardStageTarget(for: status) {
                do {
                    try await workflowService.moveStage(StageUpdatePayload(
                        stage: stage, changeRequestId: numericId, updatedBy: userId))
                } catch {
                    stageMoved = false
                }
            }
            await load()
            if !stageMoved {
                notice = "Moved \(current.requestNumber) to \(status.style.label). " +
                    "Its stage didn't change: it may need approvals first."
            }
        } catch {
            // Reload first: load() clears the error.
            await load()
            self.error = error.localizedDescription
        }
    }

    /// Same params as the web's getChangeRequestByFilter. A number search sends only the
    /// search (and the project, which is the page's scope rather than a filter): no
    /// owner/assignee, severity, type or status, and no `archive`, so archived requests
    /// are found too.
    func filter(offset: Int) -> ChangeRequestFilter {
        let search = Self.serverSearch(for: searchText)
        if isNumberSearch {
            return ChangeRequestFilter(
                description: search.description,
                id: search.id,
                archive: nil,
                projectId: projectId,
                limit: Self.pageSize,
                offset: offset
            )
        }
        return ChangeRequestFilter(
            description: search.description,
            id: search.id,
            archive: archiveTab == .archived,
            status: statusFilter?.rawValue,
            reqOwner: advancedFilters.ownerIsMe ? currentUserId : advancedFilters.ownerId,
            requestType: advancedFilters.requestTypeId,
            severity: advancedFilters.severity,
            assignee: advancedFilters.assigneeIsMe ? currentUserId : advancedFilters.assigneeId,
            projectId: projectId,
            limit: Self.pageSize,
            offset: offset
        )
    }
}
