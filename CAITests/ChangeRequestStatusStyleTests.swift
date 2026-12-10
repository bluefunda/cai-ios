import XCTest
@testable import CAI

// MARK: - Status Pill Style Tests
// P13: every status gets a colour family AND a sentence-case label (never colour
// alone), including the wider vocabulary the backend may send via `.other`.

final class ChangeRequestStatusStyleTests: XCTestCase {
    func test_wireStatuses() {
        XCTAssertEqual(ChangeRequestStatus.blocked.style, RQStatusStyle(family: .red, label: "Blocked"))
        XCTAssertEqual(ChangeRequestStatus.planned.style, RQStatusStyle(family: .blue, label: "Planned"))
        XCTAssertEqual(ChangeRequestStatus.inProgress.style, RQStatusStyle(family: .orange, label: "In progress"))
        XCTAssertEqual(ChangeRequestStatus.completed.style, RQStatusStyle(family: .green, label: "Completed"))
    }

    func test_designVocabularyViaOther() {
        XCTAssertEqual(ChangeRequestStatus(raw: "draft").style.family, .neutral)
        XCTAssertEqual(ChangeRequestStatus(raw: "submitted").style.family, .blue)
        XCTAssertEqual(ChangeRequestStatus(raw: "in_review").style, RQStatusStyle(family: .orange, label: "In review"))
        XCTAssertEqual(ChangeRequestStatus(raw: "inreview").style.label, "In review")
        XCTAssertEqual(ChangeRequestStatus(raw: "approved").style.family, .green)
        XCTAssertEqual(ChangeRequestStatus(raw: "rejected").style.family, .red)
        XCTAssertEqual(ChangeRequestStatus(raw: "Transported").style.family, .purple)
        XCTAssertEqual(ChangeRequestStatus(raw: "closed").style.family, .muted)
    }

    /// A GitHub merge's outcomes: approved (merging) and failed (the merge failed).
    func test_mergeStatuses_pillsAndBoardColumn() {
        XCTAssertEqual(ChangeRequestStatus(raw: "Approved"), .approved, "one spelling, so a filter matches")
        XCTAssertEqual(ChangeRequestStatus(raw: "FAILED"), .failed)
        XCTAssertEqual(ChangeRequestStatus.approved.style, RQStatusStyle(family: .green, label: "Approved"))
        XCTAssertEqual(ChangeRequestStatus.failed.style, RQStatusStyle(family: .red, label: "Failed"))
        XCTAssertEqual(ChangeRequestStatus.approved.rawValue, "approved")

        // The web's BOARD_COLUMN_OF: both show under In progress, with their own pill.
        XCTAssertEqual(ChangeRequestStatus.approved.boardColumn, .inProgress)
        XCTAssertEqual(ChangeRequestStatus.failed.boardColumn, .inProgress)
        XCTAssertTrue(ChangeRequestStatus.failed.hasBorrowedBoardColumn)
        for status in ChangeRequestStatus.allCases {
            XCTAssertEqual(status.boardColumn, status, "\(status) keeps its own column")
            XCTAssertFalse(status.hasBorrowedBoardColumn)
        }
        XCTAssertEqual(ChangeRequestStatus(raw: "draft").boardColumn, ChangeRequestStatus(raw: "draft"), "Other stays Other")

        // The web's FILTER_STATUSES: the board's columns, then approved and failed.
        XCTAssertEqual(ChangeRequestStatus.filterCases,
                       [.blocked, .planned, .inProgress, .completed, .approved, .failed])
    }

    func test_unknownStatus_isNeutralWithReadableLabel() {
        XCTAssertEqual(
            ChangeRequestStatus(raw: "PENDING_QA").style,
            RQStatusStyle(family: .neutral, label: "Pending qa")
        )
        XCTAssertEqual(ChangeRequestStatus(raw: "").style.label, "Unknown")
    }
}
