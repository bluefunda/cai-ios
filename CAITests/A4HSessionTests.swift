import XCTest
@testable import CAI

// MARK: - A4H (SAP ABAP Trial) Tests
// The state rules mirror trm web's utilities/a4hSession.js.

private final class StubA4HService: A4HServicing {
    var next: Result<A4HSession, Error> = .success(A4HSession(state: "none"))
    /// Replies handed out first, one per call; `next` answers once it's empty.
    var queue: [Result<A4HSession, Error>] = []
    private(set) var calls: [String] = []

    private func reply(_ name: String) throws -> A4HSession {
        calls.append(name)
        return try (queue.isEmpty ? next : queue.removeFirst()).get()
    }

    func session() async throws -> A4HSession { try reply("get") }
    func start() async throws -> A4HSession { try reply("start") }
    func extend() async throws -> A4HSession { try reply("extend") }
    func warm() async throws -> A4HSession { try reply("warm") }
    func terminate() async throws -> A4HSession { try reply("end") }
}

final class A4HSessionStateTests: XCTestCase {
    func test_decodesReplyWithUnknownFieldsAndStates() throws {
        let json = #"{"state":"sap_running","publicIp":"1.2.3.4","deadline":"2026-12-02T10:00:00Z","warm":"warm","x":1}"#
        let session = try JSONDecoder().decode(A4HSession.self, from: Data(json.utf8))
        XCTAssertEqual(session.stateValue, .sapRunning)
        XCTAssertEqual(session.warmValue, .warm)
        XCTAssertEqual(session.publicIp, "1.2.3.4")
        XCTAssertNotNil(session.deadlineDate)

        let odd = A4HSession(state: "something_new")
        XCTAssertNil(odd.stateValue)
        XCTAssertEqual(odd.stateLabel, "Unknown")
        XCTAssertFalse(odd.isActive)
    }

    func test_canStart_onlyWhenNothingIsRunning() {
        XCTAssertTrue(A4HSession(state: "none").canStart)
        XCTAssertTrue(A4HSession(state: "terminated").canStart)
        for state in ["provisioning_vm", "vm_running", "waiting_for_sap", "sap_running", "terminating"] {
            XCTAssertFalse(A4HSession(state: state).canStart, state)
        }
    }

    func test_activeAndStartingStates() {
        for state in ["provisioning_vm", "vm_running", "waiting_for_sap"] {
            XCTAssertTrue(A4HSession(state: state).isStarting, state)
            XCTAssertTrue(A4HSession(state: state).isActive, state)
        }
        XCTAssertTrue(A4HSession(state: "sap_running").isActive)
        XCTAssertFalse(A4HSession(state: "sap_running").isStarting)
        XCTAssertFalse(A4HSession(state: "terminating").isActive)
    }

    func test_activeStep_walksTheFourSteps() {
        XCTAssertEqual(A4HSession(state: "provisioning_vm").activeStep, 0)
        XCTAssertEqual(A4HSession(state: "vm_running").activeStep, 1)
        XCTAssertEqual(A4HSession(state: "waiting_for_sap").activeStep, 2)
        XCTAssertEqual(A4HSession(state: "sap_running").activeStep, A4HSession.steps.count)
        XCTAssertNil(A4HSession(state: "none").activeStep)
    }

    func test_canWarm_onlyWhenReadyAndNotAlreadyWarmingOrWarm() {
        XCTAssertTrue(A4HSession(state: "sap_running").canWarm)
        XCTAssertTrue(A4HSession(state: "sap_running", warm: "failed").canWarm)
        XCTAssertFalse(A4HSession(state: "sap_running", warm: "warming").canWarm)
        XCTAssertFalse(A4HSession(state: "sap_running", warm: "warm").canWarm)
        XCTAssertFalse(A4HSession(state: "sap_running", warm: "unavailable").canWarm)
        XCTAssertFalse(A4HSession(state: "waiting_for_sap").canWarm)
    }

    func test_pollDelay() {
        XCTAssertEqual(A4HSession(state: "provisioning_vm").pollDelay, 5)
        XCTAssertEqual(A4HSession(state: "terminating").pollDelay, 5)
        XCTAssertEqual(A4HSession(state: "sap_running", warm: "warming").pollDelay, 5)
        XCTAssertEqual(A4HSession(state: "sap_running").pollDelay, 30)
        XCTAssertNil(A4HSession(state: "none").pollDelay)
        XCTAssertNil(A4HSession(state: "terminated").pollDelay)
    }

    func test_remainingText() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        func text(after seconds: TimeInterval) -> String? {
            let deadline = ISO8601DateFormatter().string(from: now.addingTimeInterval(seconds))
            return A4HSession(state: "sap_running", deadline: deadline).remainingText(now: now)
        }
        XCTAssertEqual(text(after: 2 * 3600 + 40 * 60 + 30), "2h 41m")
        XCTAssertEqual(text(after: 12 * 60), "12m")
        XCTAssertEqual(text(after: 60 * 60), "1h 0m")
        XCTAssertEqual(text(after: -5), "ending soon")
        XCTAssertNil(A4HSession(state: "sap_running").remainingText(now: now))
    }

    func test_stepDetail_onlyWhileStarting() {
        XCTAssertNotNil(A4HSession(state: "provisioning_vm").stepDetail)
        XCTAssertNotNil(A4HSession(state: "vm_running").stepDetail)
        XCTAssertNotNil(A4HSession(state: "waiting_for_sap").stepDetail)
        XCTAssertNil(A4HSession(state: "sap_running").stepDetail)
        XCTAssertNil(A4HSession(state: "none").stepDetail)
    }

    func test_progressFraction_fillsThenGivesWayToIndeterminate() {
        XCTAssertEqual(A4HProgress.fraction(elapsed: 0, expected: 60), 0)
        XCTAssertEqual(A4HProgress.fraction(elapsed: 30, expected: 60) ?? -1, 0.5, accuracy: 0.001)
        XCTAssertEqual(A4HProgress.fraction(elapsed: 59.9, expected: 60) ?? -1, 0.95, accuracy: 0.001, "never reads as full")
        XCTAssertNil(A4HProgress.fraction(elapsed: 60, expected: 60), "over the usual time: indeterminate")
        XCTAssertEqual(A4HProgress.fraction(elapsed: -3, expected: 60), 0)
        XCTAssertEqual(A4HProgress.clock(65), "1:05")
        XCTAssertEqual(A4HProgress.clock(5), "0:05")
        XCTAssertEqual(A4HProgress.clock(-1), "0:00")
    }

    func test_errorWording() {
        XCTAssertEqual(A4HServiceError(code: "no_session", message: "x").errorDescription,
                       "There is no running session.")
        XCTAssertEqual(A4HServiceError(code: "not_ready", message: nil).errorDescription,
                       "SAP is not up yet. Try again once the status shows Ready.")
        XCTAssertEqual(A4HServiceError(code: "other", message: "Quota reached").errorDescription, "Quota reached")
        XCTAssertEqual(A4HServiceError(code: nil, message: nil).errorDescription,
                       "The service hit an error. Please try again in a moment.")
    }
}

@MainActor
final class A4HSessionViewModelTests: XCTestCase {
    func test_noSessionUntilFirstReply() async {
        let service = StubA4HService()
        let model = A4HSessionViewModel(service: service)
        XCTAssertNil(model.session)
        await model.refresh()
        XCTAssertEqual(model.session?.stateValue, .noSession)
        XCTAssertNil(model.error)
    }

    func test_actionsCallTheMatchingEndpointAndApplyTheReply() async {
        let service = StubA4HService()
        let model = A4HSessionViewModel(service: service)

        service.next = .success(A4HSession(state: "provisioning_vm"))
        await model.start()
        XCTAssertEqual(model.session?.stateValue, .provisioningVM)

        service.next = .success(A4HSession(state: "sap_running", warm: "warming"))
        await model.warm()
        await model.extend()
        XCTAssertEqual(model.session?.warmValue, .warming)

        service.next = .success(A4HSession(state: "terminating"))
        await model.end()
        XCTAssertEqual(model.session?.stateValue, .terminating)
        XCTAssertEqual(service.calls, ["start", "warm", "extend", "end"])
        XCTAssertFalse(model.isBusy)
    }

    func test_reportedError_isShownAndKeepsTheSession() async {
        let service = StubA4HService()
        let model = A4HSessionViewModel(service: service)
        service.next = .success(A4HSession(state: "waiting_for_sap"))
        await model.refresh()

        service.next = .failure(A4HServiceError(code: "not_ready", message: nil))
        await model.warm()
        XCTAssertEqual(model.error, "SAP is not up yet. Try again once the status shows Ready.")
        XCTAssertEqual(model.session?.stateValue, .waitingForSAP, "a refusal leaves the last session on screen")

        service.next = .success(A4HSession(state: "sap_running"))
        await model.refresh()
        XCTAssertNil(model.error, "the next good reply clears it")
    }

    func test_networkFailure_readsAsConnectionError() async {
        let service = StubA4HService()
        let model = A4HSessionViewModel(service: service)
        service.next = .failure(RequestsAPIError.networkError(URLError(.notConnectedToInternet)))
        await model.refresh()
        XCTAssertEqual(model.error, A4HSessionViewModel.connectionError)
        XCTAssertNil(model.session)
    }

    func test_start_beginsTheElapsedClockAtOnce_andClearsItWhenNotStarting() async {
        let service = StubA4HService()
        let model = A4HSessionViewModel(service: service)
        XCTAssertNil(model.startingSince)
        XCTAssertNil(model.lastUpdated)

        service.next = .success(A4HSession(state: "provisioning_vm"))
        await model.start()
        XCTAssertNotNil(model.startingSince, "clock runs while the system is starting")
        XCTAssertNotNil(model.lastUpdated)
        XCTAssertNil(model.busyLabel, "the in-flight label clears with the reply")

        let first = model.startingSince
        service.next = .success(A4HSession(state: "waiting_for_sap"))
        await model.refresh()
        XCTAssertEqual(model.startingSince, first, "the clock isn't restarted by later polls")

        service.next = .success(A4HSession(state: "sap_running"))
        await model.refresh()
        XCTAssertNil(model.startingSince, "ready: no more elapsed readout")
    }

    func test_warm_runsAClockWhileWarming_andClearsItWhenDone() async {
        let service = StubA4HService()
        let model = A4HSessionViewModel(service: service)
        XCTAssertNil(model.warmingSince)

        service.next = .success(A4HSession(state: "sap_running", warm: "warming"))
        await model.warm()
        XCTAssertNotNil(model.warmingSince)
        let first = model.warmingSince

        await model.refresh()
        XCTAssertEqual(model.warmingSince, first, "polling doesn't restart it")

        service.next = .success(A4HSession(state: "sap_running", warm: "warm"))
        await model.refresh()
        XCTAssertNil(model.warmingSince)
    }

    func test_warm_thatIsRefused_leavesNoClock() async {
        let service = StubA4HService()
        let model = A4HSessionViewModel(service: service)
        service.next = .failure(A4HServiceError(code: "not_ready", message: nil))
        await model.warm()
        XCTAssertNil(model.warmingSince)
    }

    func test_start_thatIsRefused_doesNotLeaveAClockRunning() async {
        let service = StubA4HService()
        let model = A4HSessionViewModel(service: service)
        service.next = .failure(A4HServiceError(code: "internal", message: nil))
        await model.start()
        XCTAssertNil(model.startingSince)
        XCTAssertNotNil(model.error)
    }

    func test_run_pollsAtTheSessionsPaceAndStopsWhenNothingIsInFlight() async {
        let service = StubA4HService()
        var sleeps: [TimeInterval] = []
        let model = A4HSessionViewModel(service: service) { sleeps.append($0) }

        // Starting → ready → ended: 5 s, 30 s, then nothing is in flight and it stops.
        service.queue = [.success(A4HSession(state: "provisioning_vm")),
                         .success(A4HSession(state: "sap_running")),
                         .success(A4HSession(state: "terminated"))]
        await model.run()
        XCTAssertEqual(sleeps, [5, 30])
        XCTAssertEqual(service.calls.count, 3)
        XCTAssertEqual(model.session?.stateValue, .terminated)
    }

    func test_run_failedRefreshKeepsPolling() async {
        let service = StubA4HService()
        var sleeps = 0
        // Ends the loop on the third sleep, as cancelling the screen's task would.
        let model = A4HSessionViewModel(service: service) { _ in
            sleeps += 1
            if sleeps >= 3 { throw CancellationError() }
        }
        service.queue = [.success(A4HSession(state: "sap_running")),
                         .failure(RequestsAPIError.networkError(URLError(.timedOut))),
                         .failure(RequestsAPIError.networkError(URLError(.timedOut)))]
        await model.run()
        XCTAssertEqual(service.calls.count, 3, "it kept asking after a failed refresh")
        XCTAssertEqual(model.session?.stateValue, .sapRunning, "the last good session stays")
        XCTAssertEqual(model.error, A4HSessionViewModel.connectionError)
    }
}

// MARK: - Simulated service

private final class FakeClock: @unchecked Sendable {
    var date = Date(timeIntervalSince1970: 1_000_000)
    func advance(_ seconds: TimeInterval) { date = date.addingTimeInterval(seconds) }
}

final class FixtureA4HServiceTests: XCTestCase {
    func test_walksThroughEveryStateToReady_thenWarmsAndExtendsAndEnds() async throws {
        let clock = FakeClock()
        let service = FixtureA4HService(now: { clock.date })

        let none = try await service.session()
        XCTAssertEqual(none.stateValue, .noSession)

        let started = try await service.start()
        XCTAssertEqual(started.stateValue, .provisioningVM)

        clock.advance(FixtureA4HService.vmRunningAt + 1)
        let vm = try await service.session()
        XCTAssertEqual(vm.stateValue, .vmRunning)

        clock.advance(FixtureA4HService.waitingForSAPAt - FixtureA4HService.vmRunningAt)
        let sap = try await service.session()
        XCTAssertEqual(sap.stateValue, .waitingForSAP)

        clock.advance(FixtureA4HService.readyAt)
        let ready = try await service.session()
        XCTAssertTrue(ready.isReady)
        XCTAssertNotNil(ready.publicIp)
        XCTAssertNotNil(ready.deadlineDate)

        let warming = try await service.warm()
        XCTAssertEqual(warming.warmValue, .warming)
        clock.advance(FixtureA4HService.warmUpTakes + 1)
        let warm = try await service.session()
        XCTAssertEqual(warm.warmValue, .warm)

        let before = try XCTUnwrap(warm.deadlineDate)
        let extended = try await service.extend()
        XCTAssertEqual(try XCTUnwrap(extended.deadlineDate).timeIntervalSince(before), 3600, accuracy: 1)

        let ended = try await service.terminate()
        XCTAssertEqual(ended.stateValue, .terminated)
        XCTAssertTrue(ended.canStart)
    }

    func test_warmAndExtendBeforeReady_areRefusedLikeTheRealBackend() async throws {
        let clock = FakeClock()
        let service = FixtureA4HService(now: { clock.date })
        _ = try await service.start()
        do {
            _ = try await service.warm()
            XCTFail("warm before ready should be refused")
        } catch let error as A4HServiceError {
            XCTAssertEqual(error.code, "not_ready")
        }
        do {
            _ = try await service.extend()
            XCTFail("extend before ready should be refused")
        } catch let error as A4HServiceError {
            XCTAssertEqual(error.code, "not_ready")
        }
    }
}
