import Foundation

// MARK: - A4H Session View Model
// One per signed-in user, owned by RequestsState so the session survives switching
// destinations. Polling lives in `run()`, which the screen starts with `.task` and so
// stops when the screen goes away.

@MainActor
final class A4HSessionViewModel: ObservableObject {
    /// nil until the first reply, so the screen doesn't flash "No active session".
    @Published private(set) var session: A4HSession?
    @Published private(set) var error: String?
    @Published private(set) var isBusy = false
    /// What a tapped action is doing right now ("Starting your system…"), shown at once so
    /// the screen never looks idle while the request is in flight.
    @Published private(set) var busyLabel: String?
    /// When the last reply arrived, so the screen can show polling is alive.
    @Published private(set) var lastUpdated: Date?
    /// When the system began starting (when Start was tapped, or first seen starting), for
    /// the elapsed-time readout. nil when nothing is starting.
    @Published private(set) var startingSince: Date?
    /// The same for the SAP warm-up (about a minute).
    @Published private(set) var warmingSince: Date?

    static let connectionError = "Could not reach the service. Please check your connection and try again."

    private let service: A4HServicing
    private let sleep: (TimeInterval) async throws -> Void

    init(
        service: A4HServicing,
        sleep: @escaping (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    ) {
        self.service = service
        self.sleep = sleep
    }

    func refresh() async {
        await apply { try await service.session() }
    }

    func start() async {
        startingSince = Date()
        await act("Starting your system…") { try await service.start() }
        if session?.isStarting != true { startingSince = nil }
    }
    func extend() async { await act("Extending by one hour…") { try await service.extend() } }
    func warm() async {
        warmingSince = Date()
        await act("Warming up SAP…") { try await service.warm() }
        if session?.warmValue != .warming { warmingSince = nil }
    }
    func end() async { await act("Ending your session…") { try await service.terminate() } }

    /// Refreshes, then keeps asking at the session's own pace until cancelled or nothing
    /// is in flight. A failed refresh keeps the last session, so polling carries on.
    func run() async {
        while !Task.isCancelled {
            await refresh()
            guard let delay = session?.pollDelay else { return }
            do { try await sleep(delay) } catch { return }
        }
    }

    private func act(_ label: String, _ action: () async throws -> A4HSession) async {
        isBusy = true
        busyLabel = label
        await apply(action)
        isBusy = false
        busyLabel = nil
    }

    private func apply(_ call: () async throws -> A4HSession) async {
        do {
            let reply = try await call()
            session = reply
            error = nil
            lastUpdated = Date()
            if reply.isStarting {
                if startingSince == nil { startingSince = Date() }
            } else {
                startingSince = nil
            }
            if reply.isReady, reply.warmValue == .warming {
                if warmingSince == nil { warmingSince = Date() }
            } else {
                warmingSince = nil
            }
        } catch let failure as A4HServiceError {
            error = failure.errorDescription
        } catch let failure as RequestsAPIError {
            if case .networkError = failure {
                error = Self.connectionError
            } else {
                error = failure.errorDescription
            }
        } catch is CancellationError {
            // The screen went away mid-request; nothing to show.
        } catch {
            self.error = Self.connectionError
        }
    }
}
