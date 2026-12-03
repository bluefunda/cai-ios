import Foundation

// MARK: - A4H (SAP ABAP Trial) Session
// trm web's "SAP ABAP Trial" page (a4hSession.js / a4hApis.js). The backend creates a
// temporary SAP trial system (A4H) on demand and deletes it when the session ends:
// after three hours (extendable an hour at a time) or an hour of inactivity.
// Every reply is HTTP 200 with `{ "session": {...} }` or `{ "error": { code, message } }`.

/// `session.state` as the API reports it. Unknown values read as nil, never a failure.
enum A4HState: String {
    case noSession = "none"
    case provisioningVM = "provisioning_vm"
    case vmRunning = "vm_running"
    case waitingForSAP = "waiting_for_sap"
    case sapRunning = "sap_running"
    case terminating
    case terminated
}

/// `session.warm`: progress of the optional SAP warm-up.
enum A4HWarm: String {
    case warming, warm, failed
    /// The backend has no SAP logon to warm with; the action isn't offered.
    case unavailable
}

struct A4HSession: Decodable, Equatable {
    let state: String
    let publicIp: String?
    /// ISO 8601; kept as text so an unexpected format can't fail the whole reply.
    let deadline: String?
    let warm: String?

    init(state: String, publicIp: String? = nil, deadline: String? = nil, warm: String? = nil) {
        self.state = state
        self.publicIp = publicIp
        self.deadline = deadline
        self.warm = warm
    }

    var stateValue: A4HState? { A4HState(rawValue: state) }
    var warmValue: A4HWarm? { warm.flatMap(A4HWarm.init(rawValue:)) }
    var deadlineDate: Date? { deadline.flatMap(Date.fromISO8601) }
}

// MARK: - Presentation rules (same as web utilities/a4hSession.js)

extension A4HSession {
    static let steps = ["Create system", "System running", "Start SAP", "Ready"]

    private static let starting: [A4HState] = [.provisioningVM, .vmRunning, .waitingForSAP]

    var stateLabel: String {
        switch stateValue {
        case .noSession: return "No active session"
        case .provisioningVM: return "Creating your system…"
        case .vmRunning: return "System created, waiting for it to boot…"
        case .waitingForSAP: return "Starting SAP…"
        case .sapRunning: return "Ready"
        case .terminating: return "Shutting down…"
        case .terminated: return "Session ended"
        case nil: return "Unknown"
        }
    }

    var isStarting: Bool { stateValue.map(Self.starting.contains) ?? false }
    var isReady: Bool { stateValue == .sapRunning }
    /// A session with a system behind it, which can therefore be ended.
    var isActive: Bool { isStarting || isReady }
    /// Nothing running: a session can be started.
    var canStart: Bool { stateValue == .noSession || stateValue == .terminated }

    /// Index of the step in progress (`steps.count` once everything is done), or nil.
    var activeStep: Int? {
        if let state = stateValue, let index = Self.starting.firstIndex(of: state) { return index }
        return isReady ? Self.steps.count : nil
    }

    /// The warm-up can be requested (again) once SAP is up and a logon is configured,
    /// unless one is already running or done.
    var canWarm: Bool {
        isReady && warmValue != .unavailable && warmValue != .warming && warmValue != .warm
    }

    /// Seconds before asking again, or nil when nothing is in flight.
    var pollDelay: TimeInterval? {
        if isStarting || stateValue == .terminating { return 5 }
        if isReady { return warmValue == .warming ? 5 : 30 }
        return nil
    }

    /// What the screen says about the step in progress, so a wait never looks idle.
    var stepDetail: String? {
        switch stateValue {
        case .provisioningVM: return "Creating the virtual machine."
        case .vmRunning: return "The machine is up and booting."
        case .waitingForSAP: return "SAP is starting. This is the slowest step."
        default: return nil
        }
    }

    /// "2h 41m", "12m", or "ending soon" once the deadline has passed.
    func remainingText(now: Date = Date()) -> String? {
        guard let deadline = deadlineDate else { return nil }
        let seconds = deadline.timeIntervalSince(now)
        guard seconds > 0 else { return "ending soon" }
        let totalMinutes = Int((seconds / 60).rounded(.up))
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        return hours > 0 ? "\(hours)h \(minutes)m" : "\(minutes)m"
    }
}

// MARK: - Progress estimates
// The API reports steps, not percentages. Bars fill against the usual duration and stop
// short of full, so a slow run reads as "taking longer than usual", never as finished.

enum A4HProgress {
    /// The usual time for a system to come up, and for the SAP warm-up.
    static let startingSeconds: TimeInterval = 240
    static let warmingSeconds: TimeInterval = 60

    /// 0...0.95 of `expected`; nil once `elapsed` passes it (show an indeterminate bar).
    static func fraction(elapsed: TimeInterval, expected: TimeInterval) -> Double? {
        guard elapsed < expected else { return nil }
        return min(0.95, max(0, elapsed / expected))
    }

    /// "1:05".
    static func clock(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        return "\(total / 60):" + (total % 60 < 10 ? "0" : "") + "\(total % 60)"
    }
}

// MARK: - Errors

/// The `{ "error": { code, message } }` reply, worded like web.
struct A4HServiceError: LocalizedError, Equatable {
    let code: String?
    let message: String?

    var errorDescription: String? {
        switch code {
        case "bad_request": return "The request was not understood. Please reload the page."
        case "no_session": return "There is no running session."
        case "not_ready": return "SAP is not up yet. Try again once the status shows Ready."
        case "internal": return "The service hit an error. Please try again in a moment."
        default:
            if let message, !message.isEmpty { return message }
            return "The service hit an error. Please try again in a moment."
        }
    }
}

// MARK: - Service

protocol A4HServicing {
    func session() async throws -> A4HSession
    func start() async throws -> A4HSession
    func extend() async throws -> A4HSession
    /// Nudges SAP so the first real logon is fast; `session.warm` then goes warming → warm.
    func warm() async throws -> A4HSession
    /// Ends the session and deletes its system.
    func terminate() async throws -> A4HSession
}

struct A4HService: A4HServicing {
    let client: RequestsAPIClient

    private struct Reply: Decodable {
        struct Failure: Decodable { let code: String?; let message: String? }
        let session: A4HSession?
        let error: Failure?
    }

    func session() async throws -> A4HSession { try Self.unwrap(await client.get("/a4h/session")) }
    func start() async throws -> A4HSession { try Self.unwrap(await client.postEmpty("/a4h/session")) }
    func extend() async throws -> A4HSession { try Self.unwrap(await client.postEmpty("/a4h/session/extend")) }
    func warm() async throws -> A4HSession { try Self.unwrap(await client.postEmpty("/a4h/session/warm")) }
    func terminate() async throws -> A4HSession { try Self.unwrap(await client.delete("/a4h/session")) }

    private static func unwrap(_ reply: Reply) throws -> A4HSession {
        if let error = reply.error { throw A4HServiceError(code: error.code, message: error.message) }
        guard let session = reply.session else { throw A4HServiceError(code: "internal", message: nil) }
        return session
    }
}

// MARK: - Simulated service (UI-only testing)
// Walks a session through the real states on a short clock (about 25 s to ready, a 10 s
// warm-up), so the whole screen can be exercised, with no backend, under
// `-bf_requests_fixtures YES` or from the Xcode preview.

actor FixtureA4HService: A4HServicing {
    private let now: () -> Date
    private var startedAt: Date?
    private var warmedAt: Date?
    private var deadline: Date?
    private var ended = false

    /// Seconds after Start at which each state begins.
    static let vmRunningAt: TimeInterval = 6
    static let waitingForSAPAt: TimeInterval = 12
    static let readyAt: TimeInterval = 24
    static let warmUpTakes: TimeInterval = 10

    init(now: @escaping () -> Date = Date.init) {
        self.now = now
    }

    func session() async throws -> A4HSession { snapshot() }

    func start() async throws -> A4HSession {
        startedAt = now()
        warmedAt = nil
        deadline = nil
        ended = false
        return snapshot()
    }

    func extend() async throws -> A4HSession {
        guard let current = deadline else { throw A4HServiceError(code: "not_ready", message: nil) }
        deadline = current.addingTimeInterval(3600)
        return snapshot()
    }

    func warm() async throws -> A4HSession {
        guard snapshot().isReady else { throw A4HServiceError(code: "not_ready", message: nil) }
        warmedAt = now()
        return snapshot()
    }

    func terminate() async throws -> A4HSession {
        startedAt = nil
        warmedAt = nil
        deadline = nil
        ended = true
        return snapshot()
    }

    private func snapshot() -> A4HSession {
        guard let startedAt else { return A4HSession(state: ended ? "terminated" : "none") }
        let elapsed = now().timeIntervalSince(startedAt)
        let state: String
        switch elapsed {
        case ..<Self.vmRunningAt: state = "provisioning_vm"
        case ..<Self.waitingForSAPAt: state = "vm_running"
        case ..<Self.readyAt: state = "waiting_for_sap"
        default: state = "sap_running"
        }
        guard state == "sap_running" else { return A4HSession(state: state, publicIp: elapsed >= 3 ? "203.0.113.10" : nil) }
        if deadline == nil { deadline = startedAt.addingTimeInterval(3 * 3600) }
        var warm: String?
        if let warmedAt {
            warm = now().timeIntervalSince(warmedAt) < Self.warmUpTakes ? "warming" : "warm"
        }
        return A4HSession(
            state: state, publicIp: "203.0.113.10",
            deadline: deadline.map { ISO8601DateFormatter().string(from: $0) }, warm: warm)
    }
}
