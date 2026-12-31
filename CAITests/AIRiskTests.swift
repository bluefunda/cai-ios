import XCTest
@testable import CAI

final class AIRiskModelTests: XCTestCase {
    func testDecodesLatestAndHistoryNewestFirst() throws {
        let json = """
        {"enabled": true,
         "latest": {"turn": 3, "trigger": "question", "question": "Friday?", "answer": "Risky.",
                    "riskLevel": "high", "score": 72, "summary": "Touches billing.",
                    "factors": [{"title": "Billing", "detail": "Changes invoices", "evidence": ["pr:org/repo#12", "cr:1187"]},
                                {"title": "", "detail": ""}],
                    "recommendations": ["Deploy Monday"], "confidence": "Medium", "model": "m1",
                    "createdAt": "2026-12-31T10:00:00Z"},
         "history": [{"turn": 1, "trigger": "submitted", "riskLevel": "LOW"},
                     {"turn": 3, "trigger": "question"},
                     {"turn": 2, "trigger": "reanalyse", "status": "unavailable", "reason": "agent busy"}]}
        """
        let state = try JSONDecoder().decode(RQAIAssessmentState.self, from: Data(json.utf8))
        XCTAssertTrue(state.enabled)
        XCTAssertEqual(state.latest?.riskLevel, .high)
        XCTAssertEqual(state.latest?.factors.count, 1, "an empty factor is dropped")
        XCTAssertEqual(state.latest?.confidence, "medium")
        XCTAssertEqual(state.history.map(\.turn), [2, 1], "without the latest, newest first")
        XCTAssertTrue(state.history[0].unavailable)
        XCTAssertEqual(state.latestTurn, 3)
        XCTAssertTrue(state.hasNewTurn(after: 2))
        XCTAssertNotNil(state.answer(after: 2, to: " Friday? "))
        XCTAssertNil(state.answer(after: 3, to: "Friday?"))
    }

    func testEvidenceLinks() {
        let pr = RQAIAssessmentState.evidence("pr:org/repo#12")
        XCTAssertEqual(pr.label, "PR org/repo#12")
        XCTAssertEqual(pr.url?.absoluteString, "https://github.com/org/repo/pull/12")
        XCTAssertEqual(RQAIAssessmentState.evidence("issue:org/repo#3").url?.absoluteString,
                       "https://github.com/org/repo/issues/3")
        XCTAssertEqual(RQAIAssessmentState.evidence("cr:1187").changeRequestId, "1187")
        XCTAssertEqual(RQAIAssessmentState.evidence("transport K900001").label, "transport K900001")
    }

    func testDisabledHidesThePanel() throws {
        let state = try JSONDecoder().decode(RQAIAssessmentState.self, from: Data(#"{"enabled": false}"#.utf8))
        XCTAssertFalse(state.enabled)
    }

    @MainActor
    func testAgentNotRunningMessage() {
        let error = RequestsAPIError.rejected(status: 409, code: "agent_not_running", message: "")
        XCTAssertTrue(AIRiskViewModel.message(for: error, fallback: "x").hasPrefix("The AI risk agent isn't running"))
        XCTAssertEqual(AIRiskViewModel.message(for: RequestsAPIError.serverError(422, ""), fallback: "x"),
                       "Questions can be at most 2000 characters.")
    }
}
