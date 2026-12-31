import XCTest
@testable import CAI

final class OverviewMetricsTests: XCTestCase {
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()
    private lazy var now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 12))!

    private func day(_ offset: Int) -> Date { calendar.date(byAdding: .day, value: offset, to: now)! }

    private func request(_ id: String, status: ChangeRequestStatus, created: Date? = nil, completed: Date? = nil,
                         updated: Date? = nil, project: String? = nil, severity: String? = nil,
                         assignee: String? = nil, archived: Bool = false) -> ChangeRequest {
        let timeline = completed.map {
            [ChangeRequestTimelineEntry(userName: nil, fieldName: "status", fromStatus: "inprogress",
                                        toStatus: "completed", createdAt: $0)]
        } ?? []
        var request = ChangeRequest(
            id: id, requestNumber: "CR-\(id)", title: "R\(id)", description: nil, status: status, severity: severity,
            requestTypeLabel: nil, requestedByUserId: nil, createdByName: nil, projectId: project,
            projectName: project.map { "P\($0)" }, platforms: [], timeline: timeline, createdAt: created,
            stage: nil, totalStages: nil, stageStatus: nil)
        request.updatedAt = updated
        request.assignedToUserId = assignee
        request.isArchived = archived
        return request
    }

    func testRangeSummaryComparesWithThePreviousRange() {
        let rows = [
            request("1", status: .completed, created: day(-4), completed: day(-2)),
            request("2", status: .completed, created: day(-6), completed: day(-1)),
            request("3", status: .completed, created: day(-12), completed: day(-10)),
            request("4", status: .inProgress)
        ]
        let summary = OverviewMetrics.rangeSummary(rows, days: 7, now: now, calendar: calendar)
        XCTAssertEqual(summary.completed, 2)
        XCTAssertEqual(summary.previousCompleted, 1)
        XCTAssertEqual(summary.change, 100)
        XCTAssertEqual(summary.cycle, 3.5)
        XCTAssertEqual(summary.cycleDelta, 1.5)
        XCTAssertNil(OverviewMetrics.percentChange(3, 0))
    }

    func testWorkStatesAndProjects() {
        let rows = [
            request("1", status: .completed, completed: day(-1), project: "a"),
            request("2", status: .inProgress, project: "a"),
            request("3", status: .other("approved"), project: "b"),
            request("4", status: .planned, project: "a"),
            request("5", status: .planned)
        ]
        XCTAssertEqual(OverviewMetrics.workState(rows[2]), .active)
        XCTAssertEqual(OverviewMetrics.inProgress(rows).map(\.id), ["2", "3"])
        let loads = OverviewMetrics.projectBreakdown(rows)
        XCTAssertEqual(loads.map(\.id), ["a", "b"])
        XCTAssertEqual(loads[0].done, 1)
        XCTAssertEqual(loads[0].active, 1)
        XCTAssertEqual(loads[0].open, 1)
    }

    func testBucketsAreWeeksCountedBackFromToday() {
        let rows = [request("1", status: .completed, completed: day(0)), request("2", status: .completed, completed: day(-8))]
        let buckets = OverviewMetrics.completedPerBucket(rows, days: 30, now: now, calendar: calendar)
        XCTAssertEqual(buckets.count, 5)
        XCTAssertEqual(buckets.first?.days, 2, "30 days: four weeks and a 2-day first bucket")
        XCTAssertEqual(buckets.last?.count, 1)
        XCTAssertEqual(buckets[3].count, 1)
        XCTAssertEqual(OverviewMetrics.completedPerBucket(rows, days: 7, now: now, calendar: calendar).count, 7)
    }

    func testAttentionStaleAndLabels() {
        let rows = [
            request("1", status: .planned, updated: day(-1), severity: "Low", assignee: "me"),
            request("2", status: .planned, updated: day(-2), severity: "High", assignee: "me"),
            request("3", status: .completed, completed: day(-1), assignee: "me"),
            request("4", status: .planned, updated: day(-10), severity: "Low"),
            request("5", status: .planned, updated: day(-20), severity: "Low")
        ]
        XCTAssertEqual(OverviewMetrics.assignedToUser(rows, userId: "me").map(\.id), ["2", "1"])
        let stale = OverviewMetrics.staleRequests(rows, now: now, calendar: calendar)
        XCTAssertEqual(stale.map(\.id), ["5", "4"])
        XCTAssertEqual(stale.first?.idleDays, 20)
        XCTAssertEqual(OverviewMetrics.dayLabel(day(0), now: now, calendar: calendar), "Today")
        XCTAssertEqual(OverviewMetrics.dayLabel(day(-1), now: now, calendar: calendar), "Yesterday")
        XCTAssertEqual(OverviewMetrics.dayLabel(day(-11), now: now, calendar: calendar), "Dec 20")
        XCTAssertEqual(OverviewMetrics.updatedLabel(now.addingTimeInterval(-300), now: now), "5 min ago")
        XCTAssertEqual(OverviewMetrics.updatedLabel(now.addingTimeInterval(-20), now: now), "just now")
    }

    func testUpcomingReleasesFlagOverdue() {
        let rows = [request("7", status: .completed, project: "a")]
        let releases = [
            RQRelease(changeRequestId: "7", requestId: nil, name: "Late", description: nil, status: .planned, plannedOn: day(-2)),
            RQRelease(changeRequestId: "8", requestId: nil, name: "Soon", description: nil, status: .planned, plannedOn: day(3)),
            RQRelease(changeRequestId: "9", requestId: nil, name: "Done", description: nil, status: .released, plannedOn: day(1))
        ]
        let upcoming = OverviewMetrics.upcomingReleases(releases, rows: rows, now: now, calendar: calendar)
        XCTAssertEqual(upcoming.map(\.id), ["7", "8"])
        XCTAssertTrue(upcoming[0].overdue)
        XCTAssertEqual(upcoming[0].projectName, "Pa")
        XCTAssertEqual(OverviewMetrics.projectsWithReleasesDue(releases, rows: rows, now: now, calendar: calendar), ["a"])
    }

    func testProjectKpisAndCounts() {
        let rows = [
            request("1", status: .completed, created: day(-5), completed: day(-1), severity: "High"),
            request("2", status: .inProgress, created: day(-40), severity: "High"),
            request("3", status: .planned, created: day(-2), severity: "Critical"),
            request("4", status: .blocked, created: day(-3))
        ]
        let kpis = OverviewMetrics.projectKpis(rows, days: 30, now: now, calendar: calendar)
        XCTAssertEqual(kpis.total, 4)
        XCTAssertEqual(kpis.createdThisMonth, 3)
        XCTAssertEqual(kpis.open, 3)
        XCTAssertEqual(kpis.active, 1)
        XCTAssertEqual(kpis.backlog, 2)
        XCTAssertEqual(kpis.completedPercent, 25)
        XCTAssertEqual(OverviewMetrics.statusCounts(rows).map(\.count), [1, 1, 1, 1])
        XCTAssertEqual(OverviewMetrics.priorityCounts(rows).map(\.label), ["Critical", "High", "None"])
    }
}
