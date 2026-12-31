import XCTest
@testable import CAI

final class TeamsChannelsTests: XCTestCase {
    func testDecodesWrappedAndBareLists() throws {
        let wrapped = #"{"channels": [{"id": 4, "name": "Approvals", "events": ["cr.approved"], "enabled": false, "webhookUrlHint": "prod.logic.azure.com"}]}"#
        let channels = try JSONDecoder().decode(RQLooseList<RQTeamsChannel>.self, from: Data(wrapped.utf8)).items
        XCTAssertEqual(channels, [RQTeamsChannel(id: "4", name: "Approvals", events: ["cr.approved"], enabled: false,
                                                 webhookUrlHint: "prod.logic.azure.com")])
        let bare = #"[{"type": "cr.completed", "description": "Done", "available": false}]"#
        let types = try JSONDecoder().decode(RQLooseList<RQTeamsEventType>.self, from: Data(bare.utf8)).items
        XCTAssertEqual(types.first?.available, false)
        XCTAssertEqual(RQTeamsEventType.label("cr.approval_requested"), "Approval needed")
        XCTAssertEqual(RQTeamsEventType.label("x.y"), "x.y")
        XCTAssertEqual(RQTeamsEventType.fallback.count, 6)
    }

    func testPayloadSendsOnlyWhatChanged() throws {
        let body = try JSONSerialization.jsonObject(with: JSONEncoder().encode(TeamsChannelPayload(enabled: false)))
            as? [String: Any]
        XCTAssertEqual(body?.keys.sorted(), ["enabled"], "the webhook URL is write-only and never re-sent")
    }
}
