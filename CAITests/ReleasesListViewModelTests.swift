import XCTest
@testable import CAI

private final class MockReleaseService: ReleaseServicing {
    var result: Result<[RQRelease], Error> = .success([])
    var scheduled: [ReleaseSchedulePayload] = []
    var rescheduled: [ReleaseSchedulePayload] = []
    var marked: [[Int]] = []
    var hidden: [[Int]] = []
    var unhidden: [[Int]] = []
    var retried: [Int] = []
    var loads = 0

    init(result: Result<[RQRelease], Error> = .success([])) { self.result = result }

    func listReleases(limit: Int? = nil) async throws -> [RQRelease] {
        loads += 1
        return try result.get()
    }

    func schedule(_ payload: ReleaseSchedulePayload) async throws { scheduled.append(payload) }
    func reschedule(_ payload: ReleaseSchedulePayload) async throws { rescheduled.append(payload) }
    func releaseCycle() async throws -> RQReleaseCycle? { .default }
    func saveReleaseCycle(_ payload: ReleaseCyclePayload) async throws {}
    func customReleases() async throws -> [RQCustomRelease] { [] }
    func addCustomRelease(_ payload: CustomReleasePayload) async throws {}
    func versions(changeRequestId: Int) async throws -> [RQVersionRepo] { [] }
    func retry(changeRequestId: Int) async throws { retried.append(changeRequestId) }

    func markReleased(_ ids: [Int], note: String) async throws -> ReleaseBulkResponse {
        marked.append(ids)
        return ReleaseBulkResponse(done: ids, skipped: [])
    }

    func hide(_ ids: [Int]) async throws -> ReleaseBulkResponse {
        hidden.append(ids)
        return ReleaseBulkResponse(done: ids, skipped: [.init(id: 9, reason: "released")])
    }

    func unhide(_ ids: [Int]) async throws -> ReleaseBulkResponse {
        unhidden.append(ids)
        return ReleaseBulkResponse(done: nil, skipped: [])
    }
}

private func makeRelease(_ id: String, status: ReleaseStatus = .planned, plannedOn: Date? = nil, merged: Bool = true,
                     deployment: RQDeployment? = nil, project: String? = nil) -> RQRelease {
    RQRelease(changeRequestId: id, requestId: "CR-\(id)", name: "Release \(id)", description: nil, status: status,
              plannedOn: plannedOn, merged: merged, deployment: deployment, projectId: project,
              projectName: project.map { "Project \($0)" }, hasTime: plannedOn != nil)
}

private func makeRequest(_ id: String, project: String? = nil, merged: Bool = true, createdAt: Date? = nil,
                     platforms: [ChangeRequestPlatform] = []) -> ChangeRequest {
    var request = ChangeRequest(
        id: id, requestNumber: "CR-\(id)", title: "Request \(id)", description: nil, status: .completed,
        severity: nil, requestTypeLabel: nil, requestedByUserId: nil, createdByName: nil,
        projectId: project, projectName: project.map { "P\($0)" }, platforms: platforms, timeline: [],
        createdAt: createdAt, stage: nil, totalStages: nil, stageStatus: nil)
    request.merged = merged
    return request
}

@MainActor
final class ReleasesListViewModelTests: XCTestCase {
    func testScheduledGroupsByDayAndSortsUndatedLast() async {
        let day1 = Date().addingTimeInterval(3600)
        let day2 = day1.addingTimeInterval(86400)
        let service = MockReleaseService(result: .success([
            makeRelease("1", plannedOn: day2), makeRelease("2", plannedOn: day1), makeRelease("3"),
            makeRelease("4", status: .released, plannedOn: day1), makeRelease("5", status: .skipped, plannedOn: day1),
            makeRelease("6", plannedOn: day1, merged: false)
        ]))
        let model = ReleasesListViewModel(service: service)
        model.view = .scheduled

        await model.load()

        let days = model.scheduledDays
        XCTAssertEqual(days.count, 3)
        XCTAssertEqual(days[0].releases.map(\.changeRequestId), ["2"])
        XCTAssertEqual(days[1].releases.map(\.changeRequestId), ["1"])
        XCTAssertNil(days[2].date)
        XCTAssertEqual(model.released.map(\.changeRequestId), ["4"], "hidden and unmerged ones are left out")
        XCTAssertEqual(model.count(for: .scheduled), 3)
    }

    func testReleaseNowSendsTheMomentAndDeployAndShowsStarting() async throws {
        let service = MockReleaseService()
        let model = ReleasesListViewModel(service: service, changeRequestService: MockChangeRequestService(),
                                          currentUserId: "u-1")
        let ready = makeRequest("12")
        let deploy = ReleaseDeployPayload(items: [.init(repoFullName: "bluefunda/cai-bff", tag: "v1.0.0")],
                                          allowDowngrade: false)
        let now = Date()

        let error = await model.schedule(.request(ready), at: now, deploy: deploy)

        XCTAssertNil(error)
        XCTAssertEqual(service.scheduled, [ReleaseSchedulePayload(
            changeRequestId: 12, description: "Request 12", plannedOn: ReleaseSchedulePayload.plannedOn(now),
            createdBy: "u-1", deploy: deploy)])
        let started = try XCTUnwrap(model.releases?.first { $0.changeRequestId == "12" }, "kept until the backend lists it")
        XCTAssertTrue(model.isStarting(started))
        XCTAssertTrue(model.isInProgress)
    }

    func testRescheduleUsesPut() async throws {
        let service = MockReleaseService(result: .success([makeRelease("7", plannedOn: Date().addingTimeInterval(7200))]))
        let model = ReleasesListViewModel(service: service, currentUserId: "u-1")
        await model.load()
        let later = Date().addingTimeInterval(86400)

        let planned = try XCTUnwrap(model.releases?.first)
        let error = await model.schedule(.release(planned), at: later)

        XCTAssertNil(error)
        XCTAssertEqual(service.rescheduled.first?.updatedBy, "u-1")
        XCTAssertEqual(service.rescheduled.first?.plannedOn, ReleaseSchedulePayload.plannedOn(later))
        XCTAssertNil(service.rescheduled.first?.deploy)
    }

    func testBulkCallsGoInChunksOf200() async {
        let service = MockReleaseService()
        let model = ReleasesListViewModel(service: service)

        await model.markReleased(Array(1...450))

        XCTAssertEqual(service.marked.map(\.count), [200, 200, 50])
        XCTAssertEqual(model.toast?.message, "Marked 450 as released")
    }

    func testHideOffersUndoAndCountsSkipped() async {
        let service = MockReleaseService()
        let model = ReleasesListViewModel(service: service)

        await model.hide([3, 4])
        XCTAssertEqual(model.toast?.message, "Hid 2 from Releases (1 skipped)")
        XCTAssertEqual(model.toast?.undoIds, [3, 4])

        await model.undoHide([3, 4])
        XCTAssertEqual(service.unhidden, [[3, 4]])
        XCTAssertEqual(model.toast?.message, "Back in Ready")
    }

    func testFinishedDeployShowsAToast() async {
        let service = MockReleaseService(result: .success([
            makeRelease("8", plannedOn: Date(), deployment: RQDeployment(state: .releasing))
        ]))
        let model = ReleasesListViewModel(service: service)
        await model.load()
        XCTAssertTrue(model.isInProgress)

        service.result = .success([makeRelease("8", plannedOn: Date(),
                                           deployment: RQDeployment(state: .failed, reason: "build failed"))])
        await model.refreshReleases()

        XCTAssertEqual(model.toast?.message, "CR 8 failed: build failed")
        XCTAssertFalse(model.isInProgress)
    }

    func testLoadSurfacesError() async {
        let model = ReleasesListViewModel(
            service: MockReleaseService(result: .failure(RequestsAPIError.requestsUnavailable(statusCode: 401)))
        )

        await model.load()

        XCTAssertNil(model.releases)
        XCTAssertNotNil(model.error)
    }

    func testReadyKeepsOnlyMergedAndGroupsByProject() async {
        let old = Date().addingTimeInterval(-86400)
        var changeRequests = MockChangeRequestService()
        changeRequests.listResult = .success([
            makeRequest("1", project: "a", createdAt: old), makeRequest("2", project: "b", createdAt: Date()),
            makeRequest("3", project: "a", createdAt: Date()), makeRequest("4", merged: false)
        ])
        let model = ReleasesListViewModel(service: MockReleaseService(), changeRequestService: changeRequests)

        await model.load()

        XCTAssertEqual(model.ready.map(\.id), ["1", "2", "3"])
        let groups = model.readyGroups
        XCTAssertEqual(groups.map(\.key), ["a", "b"], "groups by their newest request")
        XCTAssertEqual(groups.first { $0.key == "a" }?.requests.map(\.id), ["3", "1"], "newest first")
        model.project = "a"
        XCTAssertEqual(model.openProject?.requests.map(\.id), ["3", "1"])
        model.view = .scheduled
        XCTAssertEqual(model.project, ReleasesListViewModel.allProjects, "a new tab starts on all projects")
    }
}

final class ReleaseModelsTests: XCTestCase {
    func testDecodesDeploymentAndPlannedOnMoment() throws {
        let json = """
        {"releases": [{"releases": [{"changeRequestId": 5, "requestId": "CR-1030", "status": "planned",
          "plannedOn": "2026-12-31T03:30:00Z", "merged": true, "projectId": 3, "projectName": "Finance",
          "deployment": {"state": "failed", "attempt": 2, "reason": "build failed",
            "scheduledFor": "2026-12-31T03:30:00Z",
            "items": [{"repoFullName": "bluefunda/cai-bff", "tag": "v0.4.0",
                       "error": "v0.4.0 is older than running (v0.5.0)"},
                      {"repoFullName": "bluefunda/cai", "tag": "v1.0.0", "error": "already at v1.0.0."}]}}]},
          {"plannedCount": 1}]}
        """
        let response = try RequestsAPIClient.makeDecoder().decode(ReleaseListResponse.self, from: Data(json.utf8))
        let release = try XCTUnwrap(response.releases.first)
        XCTAssertTrue(release.merged)
        XCTAssertTrue(release.hasTime)
        XCTAssertEqual(release.projectId, "3")
        XCTAssertEqual(release.projectName, "Finance")
        XCTAssertEqual(release.deployment?.state, .failed)
        XCTAssertEqual(release.deployment?.attempt, 2)
        XCTAssertEqual(release.deployment?.items.map(\.repo), ["cai-bff", "cai"])
        XCTAssertEqual(release.deployment?.items.first?.error, "Skipped: v0.4.0 is older than live (v0.5.0)")
        XCTAssertEqual(release.deployment?.items.last?.error, "Skipped: already live (v1.0.0)")
        XCTAssertEqual(ReleaseLists.finishedMessage(release), "CR 1030 failed: build failed")
    }

    func testDayOnlyPlannedOnHasNoTime() {
        let parsed = ReleaseDates.parsePlannedOn("2026-12-31T00:00:00Z")
        XCTAssertFalse(parsed.hasTime)
        XCTAssertEqual(Calendar.current.component(.day, from: parsed.date!), 31)
        XCTAssertFalse(ReleaseDates.parsePlannedOn("2026-12-31").hasTime)
        XCTAssertNil(ReleaseDates.parsePlannedOn("0001-01-01").date)
    }

    func testUnknownDeployStateReadsAsNoDeployment() throws {
        let json = #"{"changeRequestId": 1, "deployment": {"state": "weird"}}"#
        let release = try JSONDecoder().decode(RQRelease.self, from: Data(json.utf8))
        XCTAssertNil(release.deployment)
    }

    func testPlannedOnIsUTCWithoutFraction() {
        let date = Date(timeIntervalSince1970: 1_798_687_800) // 2026-12-31T03:30:00Z
        XCTAssertEqual(ReleaseSchedulePayload.plannedOn(date), "2026-12-31T03:30:00Z")
    }

    func testVersionPickingAndLabels() throws {
        let json = """
        {"releases": {"repos": [{"repoFullName": "bluefunda/cai-bff", "firstWithCR": "v0.53.0",
          "releases": [{"tag": "v0.54.0", "latest": true}, {"tag": "v0.53.0", "firstWithCR": true},
                       {"tag": "v0.52.0"}]},
          {"repoFullName": "bluefunda/cai", "error": "not installed"}]}}
        """
        let repos = try JSONDecoder().decode(ReleaseVersionsResponse.self, from: Data(json.utf8)).repos
        XCTAssertEqual(repos.count, 2)
        let bff = repos[0]
        XCTAssertEqual(bff.defaultTag, "v0.53.0")
        XCTAssertEqual(bff.label(for: bff.releases[0]), "v0.54.0 · Latest")
        XCTAssertEqual(bff.label(for: bff.releases[1]), "v0.53.0 · Includes this CR")
        XCTAssertTrue(bff.isOlderThanFirstWithCR("v0.52.0"))
        XCTAssertFalse(bff.isOlderThanFirstWithCR("v0.54.0"))
        XCTAssertEqual(repos[1].error, "not installed")
        XCTAssertEqual(RQVersionRepo(repoFullName: "x/y", releases: [RQRepoVersion(tag: "v2")]).defaultTag, "v2")
    }

    func testNextFullHourAndInitialStart() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 23, minute: 10))!
        let next = ReleaseDates.nextFullHour(after: now, calendar: calendar)
        XCTAssertEqual(calendar.dateComponents([.day, .hour, .minute], from: next), DateComponents(day: 1, hour: 0, minute: 0))
        XCTAssertEqual(ReleaseDates.formatWhen(now, hasTime: true, calendar: calendar, locale: Locale(identifier: "en_US")),
                       "Dec 31 · 23:10")
        XCTAssertEqual(ReleaseDates.formatWhen(now, hasTime: false, calendar: calendar, locale: Locale(identifier: "en_US")),
                       "Dec 31")
    }

    func testDeployInProgressWithinAMinuteOfStart() {
        let now = Date()
        let soon = makeRelease("1", plannedOn: now, deployment: RQDeployment(state: .scheduled, scheduledFor: now.addingTimeInterval(30)))
        let later = makeRelease("2", plannedOn: now, deployment: RQDeployment(state: .scheduled, scheduledFor: now.addingTimeInterval(600)))
        XCTAssertTrue(ReleaseLists.isDeployInProgress(soon, now: now))
        XCTAssertFalse(ReleaseLists.isDeployInProgress(later, now: now))
        XCTAssertEqual(ReleaseLists.nextDeployStart([soon, later], now: now), now.addingTimeInterval(540))
        XCTAssertEqual(ReleaseDates.timeAgo(now.addingTimeInterval(-125), now: now), "2 minutes")
    }

    func testBulkResponseDecodesEachKey() throws {
        let marked = try JSONDecoder().decode(ReleaseBulkResponse.self,
                                              from: Data(#"{"marked":[1,2],"skipped":[{"id":3,"reason":"released"}]}"#.utf8))
        XCTAssertEqual(marked.done, [1, 2])
        XCTAssertEqual(marked.skipped, [.init(id: 3, reason: "released")])
        let hidden = try JSONDecoder().decode(ReleaseBulkResponse.self, from: Data(#"{"hidden":[4]}"#.utf8))
        XCTAssertEqual(hidden.done, [4])
    }
}
