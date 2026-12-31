import XCTest
@testable import CAI

final class RequestTimelineTests: XCTestCase {
    private func entry(_ field: String, from: String? = nil, to: String? = nil, at: TimeInterval) -> ChangeRequestTimelineEntry {
        ChangeRequestTimelineEntry(userName: "Ada", fieldName: field, fromStatus: from, toStatus: to,
                                   createdAt: Date(timeIntervalSince1970: at))
    }

    private func request(status: ChangeRequestStatus, timeline: [ChangeRequestTimelineEntry],
                         updatedAt: Date? = nil) -> ChangeRequest {
        var request = ChangeRequest(
            id: "1", requestNumber: "CR-1", title: "T", description: nil, status: status, severity: nil,
            requestTypeLabel: nil, requestedByUserId: nil, createdByName: nil, projectId: nil, projectName: nil,
            platforms: [], timeline: timeline, createdAt: nil, stage: nil, totalStages: nil, stageStatus: nil)
        request.updatedAt = updatedAt
        request.stages = [RQStage(order: 2, description: "Production", statusCode: "PRD")]
        return request
    }

    func testMergesCommentsHidesSystemFieldsAndReadsFieldNames() {
        let cr = request(status: .inProgress, timeline: [
            entry("status", from: "created", to: "planned", at: 100),
            entry("updatedBy", at: 200),
            entry("shortDescription", at: 300),
            entry("pullRequest", at: 310),
            entry("order", to: "stage-PRD", at: 400)
        ])
        let comment = RQComment(bodyHTML: "hi", authorName: "Bob", createdAt: Date(timeIntervalSince1970: 350),
                                attachments: [])
        let items = RequestTimeline.items(for: cr, comments: [comment])
        XCTAssertEqual(items.map { "\($0.userName) \($0.verb) \($0.detail ?? "")" }, [
            "Ada moved the request to Production",
            "Bob added a comment ",
            "Ada edited pull request",
            "Ada edited title",
            "Ada created "
        ])
    }

    func testCompletionByTheSystemIsShownWhenNotLogged() {
        let cr = request(status: .completed, timeline: [entry("status", from: "created", to: "planned", at: 100)],
                         updatedAt: Date(timeIntervalSince1970: 500))
        let first = RequestTimeline.items(for: cr, comments: []).first
        XCTAssertEqual(first?.userName, "System")
        XCTAssertEqual(first?.detail, "status to completed")
        XCTAssertEqual(RequestTimeline.fieldLabel("createdBy"), "requester")
        XCTAssertEqual(RequestTimeline.fieldLabel("ticket_url_x"), "ticket url x")
    }
}
