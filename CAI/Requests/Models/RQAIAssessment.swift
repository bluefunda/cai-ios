import Foundation

// MARK: - AI risk assessment
// The AI risk agent's advisory assessments of a change request (trm-backend-go contract C-AI3,
// through trm-bff), as the web's AI risk panel shows them (detail/aiRiskModel.js).

enum AIRiskLevel: String, Equatable {
    case low = "LOW", medium = "MEDIUM", high = "HIGH", critical = "CRITICAL"

    var label: String {
        switch self {
        case .low: return "Low risk"
        case .medium: return "Medium risk"
        case .high: return "High risk"
        case .critical: return "Critical risk"
        }
    }

    var icon: String {
        switch self {
        case .low: return "checkmark.shield"
        case .medium: return "exclamationmark.shield"
        case .high: return "exclamationmark.triangle"
        case .critical: return "xmark.octagon"
        }
    }

    var family: RQStatusStyle.Family {
        switch self {
        case .low: return .green
        case .medium: return .orange
        case .high, .critical: return .red
        }
    }
}

struct RQAIFactor: Equatable, Identifiable {
    let id = UUID()
    let title: String
    let detail: String
    let evidence: [String]

    static func == (lhs: RQAIFactor, rhs: RQAIFactor) -> Bool {
        lhs.title == rhs.title && lhs.detail == rhs.detail && lhs.evidence == rhs.evidence
    }
}

struct RQAIAssessment: Decodable, Equatable, Identifiable {
    var turn: Int = 0
    var trigger: String = ""
    var question: String = ""
    var answer: String = ""
    var unavailable = false
    var reason: String = ""
    var riskLevel: AIRiskLevel?
    var score: Double?
    var summary: String = ""
    var factors: [RQAIFactor] = []
    var recommendations: [String] = []
    var confidence: String = ""
    var missingInformation: [String] = []
    var model: String = ""
    var createdAt: Date?

    var id: Int { turn }

    var triggerLabel: String {
        switch trigger {
        case "submitted": return "Submitted"
        case "updated": return "Request updated"
        case "question": return "Question"
        case "reanalyse": return "Reanalysed"
        default: return trigger.capitalized
        }
    }

    init(turn: Int, trigger: String = "", question: String = "", riskLevel: AIRiskLevel? = nil) {
        self.turn = turn
        self.trigger = trigger
        self.question = question
        self.riskLevel = riskLevel
    }

    private enum CodingKeys: String, CodingKey {
        case turn, trigger, question, answer, status, reason, riskLevel, score, summary, factors
        case recommendations, confidence, missingInformation, model, createdAt
    }

    private struct Factor: Decodable {
        let title: String?
        let detail: String?
        let evidence: [String]?
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func text(_ key: CodingKeys) -> String {
            ((try? c.decodeIfPresent(String.self, forKey: key)) ?? nil)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
        func list(_ key: CodingKeys) -> [String] {
            (((try? c.decodeIfPresent([String].self, forKey: key)) ?? nil) ?? [])
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }
        turn = ((try? c.decodeIfPresent(Int.self, forKey: .turn)) ?? nil) ?? Int(text(.turn)) ?? 0
        trigger = text(.trigger)
        question = text(.question)
        answer = text(.answer)
        unavailable = text(.status) == "unavailable"
        reason = text(.reason)
        riskLevel = AIRiskLevel(rawValue: text(.riskLevel).uppercased())
        score = ((try? c.decodeIfPresent(Double.self, forKey: .score)) ?? nil) ?? Double(text(.score))
        summary = text(.summary)
        factors = (((try? c.decodeIfPresent([Factor].self, forKey: .factors)) ?? nil) ?? []).compactMap { factor in
            let title = (factor.title ?? "").trimmingCharacters(in: .whitespaces)
            let detail = (factor.detail ?? "").trimmingCharacters(in: .whitespaces)
            guard !title.isEmpty || !detail.isEmpty else { return nil }
            return RQAIFactor(title: title, detail: detail,
                              evidence: (factor.evidence ?? []).map { $0.trimmingCharacters(in: .whitespaces) }
                                .filter { !$0.isEmpty })
        }
        recommendations = list(.recommendations)
        confidence = text(.confidence).lowercased()
        missingInformation = list(.missingInformation)
        model = text(.model)
        createdAt = Date.fromISO8601(text(.createdAt))
    }
}

/// GET …/ai-assessment -> {enabled, latest, history}; history newest first, without the latest.
struct RQAIAssessmentState: Decodable, Equatable {
    var enabled = false
    var latest: RQAIAssessment?
    var history: [RQAIAssessment] = []

    init(enabled: Bool, latest: RQAIAssessment?, history: [RQAIAssessment] = []) {
        self.enabled = enabled
        self.latest = latest
        self.history = history
    }

    private enum CodingKeys: String, CodingKey { case enabled, latest, history }

    private struct Lossy: Decodable {
        let value: RQAIAssessment?
        init(from decoder: Decoder) throws { value = try? RQAIAssessment(from: decoder) }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? nil ?? false
        latest = (try? c.decodeIfPresent(RQAIAssessment.self, forKey: .latest)) ?? nil
        let latestTurn = latest?.turn
        history = (((try? c.decodeIfPresent([Lossy].self, forKey: .history)) ?? nil) ?? []).compactMap(\.value)
            .filter { $0.turn != latestTurn }
            .sorted { $0.turn > $1.turn }
    }

    /// The newest turn known, to tell when a reanalysis or an answer lands.
    var latestTurn: Int { max(0, latest?.turn ?? 0, history.map(\.turn).max() ?? 0) }

    private var all: [RQAIAssessment] { [latest].compactMap { $0 } + history }

    func hasNewTurn(after baseline: Int) -> Bool { all.contains { $0.turn > baseline } }

    /// A question is answered with 202 only: its answer is the newer question turn with the same text.
    func answer(after baseline: Int, to question: String) -> RQAIAssessment? {
        let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
        return all.first { $0.turn > baseline && $0.trigger == "question" && $0.question == text }
    }

    /// An evidence reference ("pr:org/repo#12", "issue:org/repo#3", "cr:1187") as a label and a
    /// GitHub link; a change request number for its page here; anything else as text.
    static func evidence(_ ref: String) -> (label: String, url: URL?, changeRequestId: String?) {
        let text = ref.trimmingCharacters(in: .whitespaces)
        guard let colon = text.firstIndex(of: ":") else { return (text, nil, nil) }
        let kind = text[..<colon].lowercased()
        let value = text[text.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        if kind == "pr" || kind == "issue",
           let match = value.wholeMatch(of: /([\w.-]+)\/([\w.-]+)#(\d+)/) {
            let path = kind == "pr" ? "pull" : "issues"
            return ("\(kind == "pr" ? "PR" : "Issue") \(match.1)/\(match.2)#\(match.3)",
                    URL(string: "https://github.com/\(match.1)/\(match.2)/\(path)/\(match.3)"), nil)
        }
        if kind == "cr", Int(value) != nil { return ("CR \(value)", nil, value) }
        return (text, nil, nil)
    }
}
