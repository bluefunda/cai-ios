import Foundation

// MARK: - AI risk panel
// Loads the request's AI risk assessment once when shown; hidden unless the tenant has the
// agent enabled. Polls only while a reanalysis or a question it started is pending.

protocol AIAssessmentServicing {
    /// GET /change-requests/{id}/ai-assessment
    func aiAssessment(changeRequestId: String) async throws -> RQAIAssessmentState
    /// POST …/ai-assessment/reanalyse -> 202 (409 agent_not_running).
    func reanalyse(changeRequestId: String) async throws
    /// POST …/ai-assessment/questions {question} -> 202 (422 over 2000 characters).
    func ask(changeRequestId: String, question: String) async throws
}

extension ChangeRequestWorkflowService: AIAssessmentServicing {
    private static func assessmentPath(_ id: String) -> String {
        "/change-requests/\(id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id)/ai-assessment"
    }

    func aiAssessment(changeRequestId: String) async throws -> RQAIAssessmentState {
        try await client.get(Self.assessmentPath(changeRequestId))
    }

    func reanalyse(changeRequestId: String) async throws {
        try await client.postDiscardingResponse(Self.assessmentPath(changeRequestId) + "/reanalyse", body: [String: String]())
    }

    func ask(changeRequestId: String, question: String) async throws {
        try await client.postDiscardingResponse(Self.assessmentPath(changeRequestId) + "/questions",
                                                body: ["question": question])
    }
}

@MainActor
final class AIRiskViewModel: ObservableObject {
    enum Pending: Equatable {
        case reanalyse, question

        var text: String {
            switch self {
            case .reanalyse: return "Reanalysing… this usually takes a minute or two."
            case .question: return "Waiting for the answer…"
            }
        }
    }

    @Published private(set) var state: RQAIAssessmentState?
    @Published private(set) var pending: Pending?
    @Published var question = ""
    @Published var error: String?
    /// Polling stopped before the result arrived.
    @Published private(set) var notice: String?

    static let questionMaxLength = 2000
    static let pollInterval: TimeInterval = 5
    static let pollTimeout: TimeInterval = 180

    let changeRequestId: String
    private let service: AIAssessmentServicing
    private var pollTask: Task<Void, Never>?

    init(changeRequestId: String, service: AIAssessmentServicing) {
        self.changeRequestId = changeRequestId
        self.service = service
    }

    var isVisible: Bool { state?.enabled == true }
    var isQuestionTooLong: Bool { question.count > Self.questionMaxLength }

    func load() async {
        state = try? await service.aiAssessment(changeRequestId: changeRequestId)
    }

    func reanalyse() async {
        guard pending == nil else { return }
        let baseline = state?.latestTurn ?? 0
        do {
            try await service.reanalyse(changeRequestId: changeRequestId)
        } catch {
            self.error = Self.message(for: error, fallback: "Could not start a reanalysis.")
            return
        }
        poll(.reanalyse) { $0.hasNewTurn(after: baseline) }
    }

    func ask() async {
        let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isQuestionTooLong, pending == nil else { return }
        let baseline = state?.latestTurn ?? 0
        do {
            try await service.ask(changeRequestId: changeRequestId, question: text)
        } catch {
            self.error = Self.message(for: error, fallback: "Could not send the question.")
            return
        }
        question = ""
        poll(.question) { $0.answer(after: baseline, to: text) != nil }
    }

    func checkNow() async {
        notice = nil
        await load()
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
    }

    private func poll(_ kind: Pending, until done: @escaping (RQAIAssessmentState) -> Bool) {
        pending = kind
        notice = nil
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            let deadline = Date().addingTimeInterval(Self.pollTimeout)
            while !Task.isCancelled, Date() < deadline {
                try? await Task.sleep(nanoseconds: UInt64(Self.pollInterval * 1_000_000_000))
                guard let self, !Task.isCancelled else { return }
                if let next = try? await self.service.aiAssessment(changeRequestId: self.changeRequestId) {
                    self.state = next
                    if done(next) {
                        self.pending = nil
                        return
                    }
                }
            }
            guard let self, !Task.isCancelled else { return }
            self.pending = nil
            self.notice = "This is taking longer than usual."
        }
    }

    /// 409 agent_not_running, 422 too long, or what the backend says.
    static func message(for error: Error, fallback: String) -> String {
        let notRunning = "The AI risk agent isn't running for this request (it stops when the request is closed)."
        switch error as? RequestsAPIError {
        case .rejected(let status, let code, let message)?:
            if status == 409 || code == "agent_not_running" { return notRunning }
            if status == 422 { return "Questions can be at most \(questionMaxLength) characters." }
            return message.isEmpty ? fallback : message
        case .serverError(let code, let message)?:
            if code == 409 { return notRunning }
            if code == 422 { return "Questions can be at most \(questionMaxLength) characters." }
            return message.isEmpty ? fallback : message
        case .networkError?:
            return "Could not reach BlueRequests. Check your connection."
        default:
            return fallback
        }
    }
}
