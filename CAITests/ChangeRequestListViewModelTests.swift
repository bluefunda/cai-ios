import XCTest
@testable import CAI

@MainActor
final class ChangeRequestListViewModelTests: XCTestCase {
    private func makeChangeRequest(
        id: String, status: ChangeRequestStatus, requestedByUserId: String? = nil
    ) -> ChangeRequest {
        ChangeRequest(
            id: id, requestNumber: "CR-\(id)", title: "Test", description: nil,
            status: status, severity: nil, requestTypeLabel: nil,
            requestedByUserId: requestedByUserId, createdByName: nil,
            projectId: nil, projectName: nil, platforms: [], timeline: [], createdAt: nil,
            stage: nil, totalStages: nil, stageStatus: nil
        )
    }

    func testLoadPopulatesChangeRequests() async {
        let cr = makeChangeRequest(id: "1", status: .planned)
        let service = MockChangeRequestService(listResult: .success([cr]))
        let model = ChangeRequestListViewModel(service: service, currentUserId: nil)

        await model.load()

        XCTAssertEqual(model.changeRequests.count, 1)
        XCTAssertNil(model.error)
    }

    func testLoadSurfacesError() async {
        let service = MockChangeRequestService(
            listResult: .failure(RequestsAPIError.requestsUnavailable(statusCode: 401))
        )
        let model = ChangeRequestListViewModel(service: service, currentUserId: nil)

        await model.load()

        XCTAssertTrue(model.changeRequests.isEmpty)
        XCTAssertNotNil(model.error)
    }

    func testStatusFilterIsAppliedClientSide() async {
        let requests = [
            makeChangeRequest(id: "1", status: .planned),
            makeChangeRequest(id: "2", status: .completed)
        ]
        let service = MockChangeRequestService(listResult: .success(requests))
        let model = ChangeRequestListViewModel(service: service, currentUserId: nil)

        await model.load()
        model.setStatusFilter(.completed)

        XCTAssertEqual(model.filteredChangeRequests.map(\.id), ["2"])

        model.setStatusFilter(nil)
        XCTAssertEqual(model.filteredChangeRequests.count, 2)
    }

    func testArchiveTabChangeRefetches() async {
        let requests = [makeChangeRequest(id: "1", status: .planned)]
        let service = MockChangeRequestService(listResult: .success(requests))
        let model = ChangeRequestListViewModel(service: service, currentUserId: nil)

        await model.load()
        XCTAssertEqual(model.archiveTab, .active)

        model.archiveTab = .archived
        // `didSet` kicks off an async Task; give it a tick to run.
        try? await Task.sleep(nanoseconds: 50_000_000)

        XCTAssertEqual(model.changeRequests.count, 1)
    }

    // MARK: Server-side search and status

    // Each filter change starts a load on its own task, and the async service methods run
    // off the main actor, so overlapping loads call listChangeRequests concurrently. The lock
    // keeps those calls (and the test's reads) from racing on the arrays, which crashed or
    // hung the test host on CI ("Restarting after unexpected exit, crash, or test timeout").
    private final class FilterRecordingService: ChangeRequestServicing, @unchecked Sendable {
        private let lock = NSLock()
        private var _filters: [ChangeRequestFilter] = []
        private var _rows: [ChangeRequest] = []

        var filters: [ChangeRequestFilter] { lock.withLock { _filters } }
        var rows: [ChangeRequest] {
            get { lock.withLock { _rows } }
            set { lock.withLock { _rows = newValue } }
        }

        func listChangeRequests(filter: ChangeRequestFilter) async throws -> [ChangeRequest] {
            lock.withLock {
                _filters.append(filter)
                return _rows
            }
        }
        func changeRequest(id: String) async throws -> ChangeRequest { rows[0] }
        func create(_ payload: NewChangeRequestPayload) async throws -> ChangeRequest { rows[0] }
        func update(_ payload: ChangeRequestUpdatePayload) async throws {}
        func delete(id: String, updatedBy: String) async throws {}
    }

    private func waitForLoad(_ service: FilterRecordingService, count: Int) async {
        for _ in 0..<100 where service.filters.count < count {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    private func query(_ filter: ChangeRequestFilter?) -> [String: String] {
        Dictionary(uniqueKeysWithValues: (filter?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
    }

    func testServerSearchMapping() {
        XCTAssertEqual(ChangeRequestListViewModel.serverSearch(for: "  ").description, "")
        XCTAssertEqual(ChangeRequestListViewModel.serverSearch(for: "login bug").description, "login bug")
        XCTAssertEqual(ChangeRequestListViewModel.serverSearch(for: "32").id, "32")
        XCTAssertEqual(ChangeRequestListViewModel.serverSearch(for: "32").description, "")
        let number = ChangeRequestListViewModel.serverSearch(for: "CR-1030")
        XCTAssertEqual(number.description, "CR-1030", "the server matches the request number too")
        XCTAssertNil(number.id)
    }

    // MARK: Active filter chips

    func testChipsForTheDefaultMeMeAndForPickedFilters() {
        XCTAssertEqual(ChangeRequestListViewModel.chips(for: ChangeRequestAdvancedFilters(), labels: [:]).map(\.label),
                       ["Owner: Me", "Assignee: Me"], "the starting Me / Me is two chips")
        XCTAssertTrue(ChangeRequestListViewModel.chips(for: .anyone, labels: [:]).isEmpty, "Anyone shows nothing")

        var filters = ChangeRequestAdvancedFilters(ownerIsMe: true, assigneeIsMe: false)
        filters.assigneeId = "u-phani"
        filters.severity = "sv-high"
        filters.requestTypeId = "rt-bug"
        let labels = ["u-phani": "Phani", "sv-high": "High", "rt-bug": "Bug"]
        XCTAssertEqual(ChangeRequestListViewModel.chips(for: filters, labels: labels).map(\.label),
                       ["Owner: Me", "Assignee: Phani", "Priority: High", "Type: Bug"])
        XCTAssertEqual(ChangeRequestListViewModel.chips(for: filters, labels: [:]).map(\.label),
                       ["Owner: Me", "Assignee: Someone", "Priority: Selected", "Type: Selected"],
                       "an id without a name still shows")

        var ownerPicked = ChangeRequestAdvancedFilters(ownerIsMe: true, assigneeIsMe: false)
        ownerPicked.ownerId = "u-stale"
        XCTAssertEqual(ChangeRequestListViewModel.chips(for: ownerPicked, labels: [:]).map(\.label), ["Owner: Me"],
                       "Me wins over a leftover person, as the query does")
    }

    func testRemovingAChipClearsThatFilterAndRefetches() async {
        let service = FilterRecordingService()
        let model = ChangeRequestListViewModel(service: service, currentUserId: "u-me")
        await model.load()
        var filters = ChangeRequestAdvancedFilters(ownerIsMe: true, assigneeIsMe: false)
        filters.assigneeId = "u-phani"
        filters.severity = "sv-high"
        filters.requestTypeId = "rt-bug"
        model.rememberFilterLabels(["u-phani": "Phani"])
        model.advancedFilters = filters
        XCTAssertEqual(model.activeFilterChips.map(\.field), [.owner, .assignee, .priority, .type])

        model.removeFilter(.assignee)
        XCTAssertEqual(model.activeFilterChips.map(\.field), [.owner, .priority, .type])
        XCTAssertNil(model.advancedFilters.assigneeId)
        model.removeFilter(.priority)
        XCTAssertNil(model.advancedFilters.severity)
        model.removeFilter(.owner)
        XCTAssertFalse(model.advancedFilters.ownerIsMe)
        XCTAssertEqual(model.activeFilterChips.map(\.field), [.type])
        await waitForLoad(service, count: 2)
        XCTAssertNil(query(service.filters.last)["reqOwner"])

        model.advancedFilters = ChangeRequestAdvancedFilters()
        model.clearAllFilters()
        XCTAssertTrue(model.activeFilterChips.isEmpty)
        XCTAssertEqual(model.advancedFilters, .anyone)
    }

    func testPickedPeopleAreSentAsOwnerAndUserIds() {
        let model = ChangeRequestListViewModel(service: MockChangeRequestService(), currentUserId: "u-me")
        var filters = ChangeRequestAdvancedFilters(ownerIsMe: false, assigneeIsMe: false)
        filters.ownerId = "u-ann"
        filters.assigneeId = "u-phani"
        model.advancedFilters = filters
        let sent = query(model.filter(offset: 0))
        XCTAssertEqual(sent["reqOwner"], "u-ann")
        XCTAssertEqual(sent["user"], "u-phani")

        model.advancedFilters = ChangeRequestAdvancedFilters(ownerIsMe: true, assigneeIsMe: true)
        XCTAssertEqual(query(model.filter(offset: 0))["user"], "u-me")
        model.advancedFilters = .anyone
        XCTAssertNil(query(model.filter(offset: 0))["user"])
        XCTAssertNil(query(model.filter(offset: 0))["reqOwner"])
    }

    /// The list and the board share one empty state.
    func testEmptyStateKinds() async {
        let service = FilterRecordingService()
        let model = ChangeRequestListViewModel(service: service, currentUserId: "u-me")
        await model.load()
        XCTAssertEqual(model.emptyState, .noFilterMatches)
        model.searchText = "login"
        XCTAssertEqual(model.emptyState, .searchAll, "a filtered text search found nothing")
        model.searchAllRequests()
        XCTAssertEqual(model.emptyState, .noSearchResults)

        service.rows = [makeChangeRequest(id: "1", status: .planned)]
        model.searchText = ""
        await model.load()
        XCTAssertNil(model.emptyState)
    }

    func testIsNumberSearch() {
        for text in ["1030", " 1030 ", "CR-1030", "cr-7"] {
            XCTAssertTrue(ChangeRequestListViewModel.isNumberSearch(text), text)
        }
        for text in ["", "  ", "login", "CR-", "CR-10a", "CR 1030", "login-bug", "10 30"] {
            XCTAssertFalse(ChangeRequestListViewModel.isNumberSearch(text), text)
        }
    }

    /// A number search ignores every filter (and the Archive tab), keeping only the
    /// project scope; a text search keeps them all.
    func testNumberSearchSendsNoFilterParams() {
        for projectId in [nil, "14"] as [String?] {
            let model = ChangeRequestListViewModel(service: MockChangeRequestService(), currentUserId: "u-me",
                                                   projectId: projectId)
            var filters = ChangeRequestAdvancedFilters(ownerIsMe: true, assigneeIsMe: true)
            filters.severity = "sv-high"
            filters.requestTypeId = "rt-bug"
            model.advancedFilters = filters
            model.setStatusFilter(.completed)
            let scope = projectId.map { ["projectId": $0] } ?? [:]

            model.searchText = "CR-1030"
            XCTAssertEqual(query(model.filter(offset: 0)),
                           ["description": "CR-1030", "limit": "50"].merging(scope) { $1 })
            model.searchText = "1030"
            XCTAssertEqual(query(model.filter(offset: 0)), ["id": "1030", "limit": "50"].merging(scope) { $1 })

            model.searchText = "login"
            let text = query(model.filter(offset: 0))
            XCTAssertEqual(text["description"], "login")
            XCTAssertEqual(text["archive"], "false")
            XCTAssertEqual(text["status"], "completed")
            XCTAssertEqual(text["reqOwner"], "u-me")
            XCTAssertEqual(text["user"], "u-me")
            XCTAssertEqual(text["severity"], "sv-high")
            XCTAssertEqual(text["requestType"], "rt-bug")
        }
    }

    func testNumberSearchResultIsNotFilteredOutByStatus() async {
        let service = FilterRecordingService()
        service.rows = [makeChangeRequest(id: "1030", status: .planned)]
        let model = ChangeRequestListViewModel(service: service, currentUserId: nil)
        await model.load()
        model.setStatusFilter(.completed)
        XCTAssertTrue(model.filteredChangeRequests.isEmpty)

        model.searchText = "CR-1030"
        XCTAssertEqual(model.filteredChangeRequests.map(\.id), ["1030"])
        model.searchText = "1030"
        XCTAssertEqual(model.filteredChangeRequests.map(\.id), ["1030"])
    }

    func testEmptyFilteredTextSearchOffersSearchAllRequests() async {
        let service = FilterRecordingService()
        let model = ChangeRequestListViewModel(service: service, currentUserId: "u-me")
        await model.load()
        XCTAssertTrue(model.isFiltered, "starts on Me/Me")
        XCTAssertFalse(model.offersSearchAllRequests, "no search")

        model.searchText = "login"
        XCTAssertTrue(model.offersSearchAllRequests)
        model.searchText = "CR-1030"
        XCTAssertFalse(model.offersSearchAllRequests, "a number search already ignores the filters")

        model.searchText = "login"
        model.searchAllRequests()
        XCTAssertFalse(model.isFiltered)
        XCTAssertEqual(model.searchText, "login", "the search is kept")
        XCTAssertFalse(model.offersSearchAllRequests)

        service.rows = [makeChangeRequest(id: "1", status: .planned)]
        model.advancedFilters = ChangeRequestAdvancedFilters()
        await model.load()
        model.searchText = "test"
        XCTAssertFalse(model.offersSearchAllRequests, "only when nothing was found")
    }

    func testStatusFilter_requeriesServerWithStatus() async {
        let service = FilterRecordingService()
        let model = ChangeRequestListViewModel(service: service, currentUserId: nil)
        await model.load()

        model.setStatusFilter(.completed)
        await waitForLoad(service, count: 2)
        XCTAssertEqual(query(service.filters.last)["status"], "completed")

        model.setStatusFilter(.completed)
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(service.filters.count, 2, "the same status again doesn't refetch")
    }

    func testSearch_isDebouncedThenSentAsDescription() async {
        let service = FilterRecordingService()
        let model = ChangeRequestListViewModel(service: service, currentUserId: nil)

        model.searchText = "lo"
        model.searchText = "login"
        await waitForLoad(service, count: 1)
        try? await Task.sleep(nanoseconds: 100_000_000)

        XCTAssertEqual(service.filters.count, 1, "typing quickly sends one query")
        XCTAssertEqual(query(service.filters.last)["description"], "login")
    }

    func testSearchByDigits_queriesById() async {
        let service = FilterRecordingService()
        let model = ChangeRequestListViewModel(service: service, currentUserId: nil)
        model.searchText = "32"
        await waitForLoad(service, count: 1)
        XCTAssertEqual(query(service.filters.last)["id"], "32")
        XCTAssertNil(query(service.filters.last)["description"])
    }

    /// Search covers the title and request number (and an exact id), as the server does —
    /// not the description any more.
    func testSearchMatchesTitleAndNumberNotDescription() async {
        let row = ChangeRequest(
            id: "5", requestNumber: "CR-1030", title: "Nightly report times out", description: "Fix the login flow",
            status: .planned, severity: nil, requestTypeLabel: nil, requestedByUserId: nil,
            createdByName: nil, projectId: nil, projectName: nil, platforms: [], timeline: [],
            createdAt: nil, stage: nil, totalStages: nil, stageStatus: nil
        )
        let service = FilterRecordingService()
        service.rows = [row]
        let model = ChangeRequestListViewModel(service: service, currentUserId: nil)
        await model.load()

        model.searchText = "nightly REPORT"
        XCTAssertEqual(model.filteredChangeRequests.map(\.id), ["5"], "title, ignoring case")
        model.searchText = "cr-1030"
        XCTAssertEqual(model.filteredChangeRequests.map(\.id), ["5"], "request number")
        model.searchText = "5"
        XCTAssertEqual(model.filteredChangeRequests.map(\.id), ["5"], "exact id")
        model.searchText = "login"
        XCTAssertTrue(model.filteredChangeRequests.isEmpty, "the description isn't searched")
    }

    func testFilterSheetFieldsAreSentAsTheWebSendsThem() {
        let model = ChangeRequestListViewModel(service: MockChangeRequestService(), currentUserId: "u-me")
        var filters = ChangeRequestAdvancedFilters(ownerIsMe: false, assigneeIsMe: true)
        filters.ownerId = "u-ann"
        filters.severity = "sv-high"
        filters.requestTypeId = "rt-bug"
        model.advancedFilters = filters

        let sent = query(model.filter(offset: 0))
        XCTAssertEqual(sent["reqOwner"], "u-ann", "a specific owner")
        XCTAssertEqual(sent["user"], "u-me", "assignee Me")
        XCTAssertEqual(sent["severity"], "sv-high", "severity goes as its id; the backend parses a UUID")
        XCTAssertEqual(sent["requestType"], "rt-bug")

        filters.ownerIsMe = true
        model.advancedFilters = filters
        XCTAssertEqual(query(model.filter(offset: 0))["reqOwner"], "u-me", "Me wins over a remembered person")
        filters.ownerIsMe = false
        filters.ownerId = nil
        model.advancedFilters = filters
        XCTAssertNil(query(model.filter(offset: 0))["reqOwner"], "Anyone")
    }

    func testAdvancedFiltersDefaultToMine() {
        let model = ChangeRequestListViewModel(
            service: MockChangeRequestService(), currentUserId: "u-me"
        )

        XCTAssertTrue(model.advancedFilters.ownerIsMe)
        XCTAssertTrue(model.advancedFilters.assigneeIsMe)
    }
}
