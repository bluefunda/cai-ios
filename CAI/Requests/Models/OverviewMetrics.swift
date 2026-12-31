import Foundation

// MARK: - Overview metrics
// The Overview dashboard's and a project Overview's numbers, computed on the device from the
// change requests, projects and releases the other Requests screens load — as the web does
// (requests/overview/overviewMetrics.js, projects/overview/projectOverviewMetrics.js). Every
// date is a local date: a day runs from local midnight to the next local midnight.

enum WorkState: Equatable {
    /// Completed.
    case done
    /// Being worked on: in progress, or approved / failed while a merge runs.
    case active
    /// Everything else not done yet.
    case open
}

struct OverviewRangeSummary: Equatable {
    let completed: Int
    let previousCompleted: Int
    /// Percent change, nil when there is no baseline (previous is 0).
    let change: Int?
    let cycle: Double?
    let previousCycle: Double?
    /// Negative: faster than before. Nil unless both ranges have completions.
    let cycleDelta: Double?
}

struct OverviewBucket: Equatable {
    let start: Date
    let days: Int
    var count: Int
}

struct OverviewProjectLoad: Identifiable, Equatable {
    let id: String
    let name: String
    var done = 0
    var active = 0
    var open = 0
    var total: Int { done + active + open }
}

struct OverviewStaleRequest: Identifiable {
    let request: ChangeRequest
    let idleDays: Int
    var id: String { request.id }
}

struct OverviewUpcomingRelease: Identifiable {
    let release: RQRelease
    let projectName: String?
    let overdue: Bool
    var id: String { release.id }
}

struct ProjectOverviewKpis: Equatable {
    let total: Int
    let createdThisMonth: Int
    let backlog: Int
    let active: Int
    let open: Int
    let completed: Int
    let completedPercent: Int
    let cycle: Double?
    let cycleDelta: Double?
}

struct OverviewCount: Identifiable, Equatable {
    let label: String
    let count: Int
    var id: String { label }
}

struct OverviewTeamMember: Identifiable {
    let member: ProjectTeamMember
    let isOwner: Bool
    let open: Int
    let total: Int
    var id: String { member.id }
}

enum OverviewMetrics {
    static let ranges = [7, 30, 90]
    static let defaultRange = 30
    /// A project Overview's ranges; 0 is all time.
    static let projectRanges = [7, 30, 0]
    static let recentLimit = 6
    static let projectLimit = 5
    static let attentionLimit = 5
    static let stuckDays = 7
    static let releaseLimit = 5

    // MARK: Dates

    static func startOfDay(_ date: Date, _ calendar: Calendar = .current) -> Date { calendar.startOfDay(for: date) }

    /// Calendar arithmetic (not +24h) so a daylight-saving change never shifts a day boundary.
    static func addDays(_ date: Date, _ days: Int, _ calendar: Calendar = .current) -> Date {
        calendar.date(byAdding: .day, value: days, to: date) ?? date
    }

    /// The last `days` days including today, and the `days` days right before, as [start, end).
    struct RangeBounds: Equatable {
        let start: Date
        let end: Date
        let prevStart: Date
        let prevEnd: Date
    }

    static func rangeBounds(_ days: Int, now: Date = Date(), calendar: Calendar = .current) -> RangeBounds {
        let end = addDays(startOfDay(now, calendar), 1, calendar)
        let start = addDays(end, -days, calendar)
        return RangeBounds(start: start, end: end, prevStart: addDays(start, -days, calendar), prevEnd: start)
    }

    private static func within(_ date: Date?, _ start: Date, _ end: Date) -> Bool {
        guard let date else { return false }
        return date >= start && date < end
    }

    // MARK: Requests

    static func isCompleted(_ request: ChangeRequest) -> Bool { request.status == .completed }

    static func workState(_ request: ChangeRequest) -> WorkState {
        switch request.status {
        case .completed: return .done
        case .inProgress: return .active
        case .other(let raw) where ["approved", "failed"].contains(raw.lowercased()): return .active
        default: return .open
        }
    }

    /// When a completed request finished: the timeline entry that moved it to completed, else
    /// its last update.
    static func completionDate(_ request: ChangeRequest) -> Date? {
        isCompleted(request) ? (request.completedAt ?? request.updatedAt) : nil
    }

    static func completedBetween(_ rows: [ChangeRequest], _ start: Date, _ end: Date) -> [ChangeRequest] {
        rows.filter { within(completionDate($0), start, end) }
    }

    static func percentChange(_ current: Int, _ previous: Int) -> Int? {
        guard previous != 0 else { return nil }
        return Int((Double(current - previous) / Double(previous) * 100).rounded())
    }

    private static func oneDecimal(_ value: Double) -> Double { (value * 10).rounded() / 10 }

    /// Mean days from creation to completion, one decimal; nil when nothing has both dates.
    static func cycleTimeDays(_ completed: [ChangeRequest]) -> Double? {
        let spans = completed.compactMap { request -> Double? in
            guard let created = request.createdAt, let done = completionDate(request) else { return nil }
            return max(0, done.timeIntervalSince(created) / 86_400)
        }
        guard !spans.isEmpty else { return nil }
        return oneDecimal(spans.reduce(0, +) / Double(spans.count))
    }

    static func rangeSummary(_ rows: [ChangeRequest], days: Int, now: Date = Date(),
                             calendar: Calendar = .current) -> OverviewRangeSummary {
        let bounds = rangeBounds(days, now: now, calendar: calendar)
        let current = completedBetween(rows, bounds.start, bounds.end)
        let previous = completedBetween(rows, bounds.prevStart, bounds.prevEnd)
        let cycle = cycleTimeDays(current)
        let previousCycle = cycleTimeDays(previous)
        return OverviewRangeSummary(
            completed: current.count, previousCompleted: previous.count,
            change: percentChange(current.count, previous.count), cycle: cycle, previousCycle: previousCycle,
            cycleDelta: cycle.flatMap { current in previousCycle.map { oneDecimal(current - $0) } })
    }

    /// The newest completions in the range, newest first.
    static func recentCompleted(_ rows: [ChangeRequest], days: Int, now: Date = Date(), limit: Int = recentLimit,
                                calendar: Calendar = .current) -> [ChangeRequest] {
        let bounds = rangeBounds(days, now: now, calendar: calendar)
        return completedBetween(rows, bounds.start, bounds.end)
            .sorted { (completionDate($0) ?? .distantPast) > (completionDate($1) ?? .distantPast) }
            .prefix(limit).map { $0 }
    }

    /// "Today", "Yesterday", "Dec 20" (with the year when it isn't this one); "" for no date.
    static func dayLabel(_ date: Date?, now: Date = Date(), calendar: Calendar = .current,
                         locale: Locale = Locale(identifier: "en_US")) -> String {
        guard let date = ReleaseDates.valid(date) else { return "" }
        let today = startOfDay(now, calendar)
        let day = startOfDay(date, calendar)
        let diff = calendar.dateComponents([.day], from: day, to: today).day ?? 0
        if diff == 0 { return "Today" }
        if diff == 1 { return "Yesterday" }
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        let sameYear = calendar.component(.year, from: day) == calendar.component(.year, from: today)
        formatter.setLocalizedDateFormatFromTemplate(sameYear ? "MMMd" : "MMMdyyyy")
        return formatter.string(from: day)
    }

    /// Completed requests per bucket: a day each for 7 days, else 7 days each counted back from
    /// today (the oldest is shorter when the range isn't a multiple of 7).
    static func completedPerBucket(_ rows: [ChangeRequest], days: Int, now: Date = Date(),
                                   calendar: Calendar = .current) -> [OverviewBucket] {
        let bounds = rangeBounds(days, now: now, calendar: calendar)
        let step = days <= 7 ? 1 : 7
        var buckets: [(start: Date, end: Date, count: Int)] = []
        var bucketEnd = bounds.end
        while bucketEnd > bounds.start {
            let bucketStart = max(addDays(bucketEnd, -step, calendar), bounds.start)
            buckets.insert((bucketStart, bucketEnd, 0), at: 0)
            bucketEnd = addDays(bucketEnd, -step, calendar)
        }
        for request in completedBetween(rows, bounds.start, bounds.end) {
            guard let date = completionDate(request),
                  let index = buckets.firstIndex(where: { date >= $0.start && date < $0.end }) else { continue }
            buckets[index].count += 1
        }
        return buckets.map {
            OverviewBucket(start: $0.start, days: calendar.dateComponents([.day], from: $0.start, to: $0.end).day ?? step,
                           count: $0.count)
        }
    }

    /// Active work, not archived.
    static func inProgress(_ rows: [ChangeRequest]) -> [ChangeRequest] {
        rows.filter { !$0.isArchived && workState($0) == .active }
    }

    /// Per project: done / active / open, biggest first. Requests with no project are left out.
    static func projectBreakdown(_ rows: [ChangeRequest], projectNames: [String: String] = [:],
                                 limit: Int = projectLimit) -> [OverviewProjectLoad] {
        var byProject: [String: OverviewProjectLoad] = [:]
        for request in rows {
            guard let projectId = request.projectId else { continue }
            var entry = byProject[projectId] ?? OverviewProjectLoad(
                id: projectId, name: projectNames[projectId] ?? request.projectName ?? "Project \(projectId)")
            switch workState(request) {
            case .done: entry.done += 1
            case .active: entry.active += 1
            case .open: entry.open += 1
            }
            byProject[projectId] = entry
        }
        return byProject.values.sorted {
            $0.total != $1.total ? $0.total > $1.total : $0.name.localizedCompare($1.name) == .orderedAscending
        }.prefix(limit).map { $0 }
    }

    /// Projects with open work among the non-archived projects.
    static func activeProjectIds(_ rows: [ChangeRequest], projects: [RQProject]) -> Set<String> {
        let live = Set(projects.filter { !$0.isArchived }.map(\.id))
        return Set(rows.compactMap { request -> String? in
            guard let projectId = request.projectId, !request.isArchived, workState(request) != .done,
                  live.isEmpty || live.contains(projectId) else { return nil }
            return projectId
        })
    }

    /// Projects with a release planned this month that hasn't shipped; nil when no release has a date.
    static func projectsWithReleasesDue(_ releases: [RQRelease], rows: [ChangeRequest], now: Date = Date(),
                                        calendar: Calendar = .current) -> Set<String>? {
        let dated = releases.filter { $0.plannedOn != nil }
        guard !dated.isEmpty, let month = calendar.dateInterval(of: .month, for: now) else { return nil }
        let projectOf = Dictionary(rows.map { ($0.id, $0.projectId) }, uniquingKeysWith: { first, _ in first })
        return Set(dated.compactMap { release -> String? in
            guard release.status != .released, within(release.plannedOn, month.start, month.end) else { return nil }
            return projectOf[release.changeRequestId] ?? nil
        })
    }

    /// "just now", "5 min ago", "2 hr ago", "3 days ago".
    static func updatedLabel(_ at: Date?, now: Date = Date()) -> String {
        guard let at else { return "" }
        let minutes = Int(now.timeIntervalSince(at) / 60)
        if minutes < 1 { return "just now" }
        if minutes < 60 { return "\(minutes) min ago" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours) hr ago" }
        let days = hours / 24
        return "\(days) day\(days == 1 ? "" : "s") ago"
    }

    /// critical, high, medium, low, then everything else.
    static func severityRank(_ severity: String?) -> Int {
        let order = ["critical", "high", "medium", "low"]
        return order.firstIndex(of: (severity ?? "").trimmingCharacters(in: .whitespaces).lowercased()) ?? order.count
    }

    /// Open work assigned to the user, highest priority first, then most recently touched.
    static func assignedToUser(_ rows: [ChangeRequest], userId: String?, limit: Int = attentionLimit) -> [ChangeRequest] {
        guard let userId else { return [] }
        return rows.filter { !$0.isArchived && workState($0) != .done && $0.assignedToUserId == userId }
            .sorted {
                let left = severityRank($0.severity), right = severityRank($1.severity)
                if left != right { return left < right }
                return ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast)
            }
            .prefix(limit).map { $0 }
    }

    /// Open requests with no update for `staleDays` days or more, highest priority first,
    /// then the longest inactive.
    static func staleRequests(_ rows: [ChangeRequest], now: Date = Date(), staleDays: Int = stuckDays,
                              limit: Int = attentionLimit, calendar: Calendar = .current) -> [OverviewStaleRequest] {
        let today = startOfDay(now, calendar)
        let cutoff = addDays(today, -staleDays, calendar)
        return rows.filter { request in
            guard let updated = request.updatedAt else { return false }
            return !request.isArchived && workState(request) != .done && updated < cutoff
        }
        .sorted {
            let left = severityRank($0.severity), right = severityRank($1.severity)
            if left != right { return left < right }
            return ($0.updatedAt ?? .distantPast) < ($1.updatedAt ?? .distantPast)
        }
        .prefix(limit)
        .map { request in
            let idle = calendar.dateComponents([.day], from: startOfDay(request.updatedAt ?? now, calendar), to: today).day ?? 0
            return OverviewStaleRequest(request: request, idleDays: idle)
        }
    }

    /// Releases not shipped with a planned date, earliest first (overdue ones lead).
    static func upcomingReleases(_ releases: [RQRelease], rows: [ChangeRequest], now: Date = Date(),
                                 limit: Int = releaseLimit, calendar: Calendar = .current) -> [OverviewUpcomingRelease] {
        let today = startOfDay(now, calendar)
        let byId = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return releases.filter { $0.plannedOn != nil && $0.status != .released && !$0.isReleased }
            .sorted { ($0.plannedOn ?? .distantFuture) < ($1.plannedOn ?? .distantFuture) }
            .prefix(limit)
            .map { release in
                OverviewUpcomingRelease(
                    release: release,
                    projectName: byId[release.changeRequestId]?.projectName ?? release.projectName,
                    overdue: startOfDay(release.plannedOn ?? now, calendar) < today)
            }
    }

    // MARK: Project Overview

    static func projectKpis(_ rows: [ChangeRequest], days: Int, now: Date = Date(),
                            calendar: Calendar = .current) -> ProjectOverviewKpis {
        let open = rows.filter { !$0.isArchived && workState($0) != .done }
        let done = rows.filter(isCompleted)
        let end = addDays(startOfDay(now, calendar), 1, calendar)
        let inRange = days > 0 ? completedBetween(rows, addDays(end, -days, calendar), end) : done
        let previous = days > 0 ? completedBetween(rows, addDays(end, -2 * days, calendar), addDays(end, -days, calendar)) : []
        let cycle = cycleTimeDays(inRange)
        let previousCycle = days > 0 ? cycleTimeDays(previous) : nil
        let monthStart = calendar.dateInterval(of: .month, for: now)?.start ?? now
        return ProjectOverviewKpis(
            total: rows.count,
            createdThisMonth: rows.filter { ($0.createdAt ?? .distantPast) >= monthStart }.count,
            backlog: open.filter { workState($0) == .open }.count,
            active: open.filter { workState($0) == .active }.count,
            open: open.count,
            completed: inRange.count,
            completedPercent: rows.isEmpty ? 0 : Int((Double(done.count) / Double(rows.count) * 100).rounded()),
            cycle: cycle,
            cycleDelta: cycle.flatMap { current in previousCycle.map { oneDecimal(current - $0) } })
    }

    /// Blocked, Planned, In progress (with approved / failed), Completed, among live requests.
    static func statusCounts(_ rows: [ChangeRequest]) -> [OverviewCount] {
        let live = rows.filter { !$0.isArchived }
        return [
            OverviewCount(label: "Blocked", count: live.filter { $0.status == .blocked }.count),
            OverviewCount(label: "Planned", count: live.filter { $0.status == .planned }.count),
            OverviewCount(label: "In progress", count: live.filter { workState($0) == .active }.count),
            OverviewCount(label: "Completed", count: live.filter(isCompleted).count)
        ]
    }

    /// Open requests by priority, critical first; priorities with none are left out.
    static func priorityCounts(_ rows: [ChangeRequest]) -> [OverviewCount] {
        var counts: [String: Int] = [:]
        for request in rows where !request.isArchived && workState(request) != .done {
            let label = (request.severity?.isEmpty == false ? request.severity : nil) ?? "None"
            counts[label, default: 0] += 1
        }
        return counts.map { OverviewCount(label: $0.key, count: $0.value) }
            .sorted { severityRank($0.label) != severityRank($1.label)
                ? severityRank($0.label) < severityRank($1.label) : $0.label < $1.label }
    }

    /// Each member with the open requests assigned to them and all they requested or hold.
    static func teamLoad(_ team: [ProjectTeamMember], rows: [ChangeRequest], ownerId: String?) -> [OverviewTeamMember] {
        team.map { member in
            OverviewTeamMember(
                member: member, isOwner: ownerId != nil && member.id == ownerId,
                open: rows.filter { !$0.isArchived && workState($0) != .done && $0.assignedToUserId == member.id }.count,
                total: rows.filter { $0.assignedToUserId == member.id || $0.requestedByUserId == member.id }.count)
        }
        .sorted {
            if $0.isOwner != $1.isOwner { return $0.isOwner }
            if $0.open != $1.open { return $0.open > $1.open }
            return $0.member.name.localizedCompare($1.member.name) == .orderedAscending
        }
    }

    /// Completions in the range (all time for 0), newest first.
    static func recentCompletedRows(_ rows: [ChangeRequest], days: Int, now: Date = Date(), limit: Int = 5,
                                    calendar: Calendar = .current) -> [ChangeRequest] {
        let end = addDays(startOfDay(now, calendar), 1, calendar)
        let start = days > 0 ? addDays(end, -days, calendar) : nil
        return rows.filter { request in
            guard let date = completionDate(request) else { return false }
            return start.map { date >= $0 && date < end } ?? true
        }
        .sorted { (completionDate($0) ?? .distantPast) > (completionDate($1) ?? .distantPast) }
        .prefix(limit).map { $0 }
    }
}
