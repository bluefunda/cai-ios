import Foundation

// MARK: - Release deploys, versions and tabs
//
// The web's Releases v2 (requests/releases/releaseModels.js): a release can deploy a
// version per repo, picked from GET /release/versions, and GET /release reports how far the
// deploy got. The Releases screen shows three tabs: Ready (completed, merged requests, one
// card per project), Scheduled and Released.

// MARK: Dates

enum ReleaseDates {
    /// The backend sends placeholder dates (0001-01-01, 1901-01-01) for "never set".
    static func valid(_ date: Date?) -> Date? {
        guard let date, Calendar.current.component(.year, from: date) >= 2000 else { return nil }
        return date
    }

    /// plannedOn: an RFC3339 moment the release starts at, or (older releases) a day only:
    /// "YYYY-MM-DD", that day at 00:00 UTC, or the day's local midnight as the web used to
    /// send it. A day only is read as that local day, with no time.
    static func parsePlannedOn(_ raw: String?, calendar: Calendar = .current) -> (date: Date?, hasTime: Bool) {
        let text = (raw ?? "").trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return (nil, false) }
        let pattern = #"^(\d{4})-(\d{2})-(\d{2})(T00:00:00(\.0+)?(Z|[+-]00:?00)?)?$"#
        if let match = text.range(of: pattern, options: .regularExpression), match == text.startIndex..<text.endIndex {
            let parts = text.prefix(10).split(separator: "-").compactMap { Int($0) }
            guard parts.count == 3 else { return (nil, false) }
            let day = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
            return (valid(day), false)
        }
        guard let date = valid(Date.fromISO8601(text)) else { return (nil, false) }
        let parts = calendar.dateComponents([.hour, .minute, .second], from: date)
        let localMidnight = parts.hour == 0 && parts.minute == 0 && parts.second == 0
        return (date, !localMidnight)
    }

    /// The next full hour from `now`: 14:20 -> 15:00, 23:10 -> 00:00 tomorrow.
    static func nextFullHour(after now: Date = Date(), calendar: Calendar = .current) -> Date {
        let hour = calendar.dateInterval(of: .hour, for: now)?.start ?? now
        return calendar.date(byAdding: .hour, value: 1, to: hour) ?? now
    }

    /// "Dec 31 · 09:00" (local), or "Dec 31" for a day only.
    static func formatWhen(_ date: Date, hasTime: Bool = true, calendar: Calendar = .current,
                           locale: Locale = .current) -> String {
        let day = DateFormatter()
        day.locale = locale
        day.calendar = calendar
        day.timeZone = calendar.timeZone
        day.setLocalizedDateFormatFromTemplate("MMMd")
        let text = day.string(from: date)
        guard hasTime else { return text }
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return "\(text) · " + String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    /// "30 seconds", "1 minute", "3 hours", "2 days": how long ago `date` was.
    static func timeAgo(_ date: Date, now: Date = Date()) -> String {
        func unit(_ value: Int, _ word: String) -> String { "\(value) \(word)\(value == 1 ? "" : "s")" }
        let seconds = max(1, Int(now.timeIntervalSince(date)))
        if seconds < 60 { return unit(seconds, "second") }
        let minutes = seconds / 60
        if minutes < 60 { return unit(minutes, "minute") }
        let hours = minutes / 60
        if hours < 24 { return unit(hours, "hour") }
        return unit(hours / 24, "day")
    }
}

// MARK: Deploys

/// Deploy states, in order: scheduled -> waiting_for_build -> releasing -> released | failed.
/// `starting` is shown only right after Release now, until the deploy leaves scheduled.
enum DeployState: String, Equatable {
    case scheduled
    case waitingForBuild = "waiting_for_build"
    case releasing
    case released
    case failed
    case starting

    init?(raw: String?) {
        guard let value = DeployState(rawValue: (raw ?? "").lowercased()), value != .starting else { return nil }
        self = value
    }

    var label: String {
        switch self {
        case .scheduled: return "Scheduled"
        case .waitingForBuild: return "Waiting for build"
        case .releasing: return "Releasing"
        case .released: return "Released"
        case .failed: return "Failed"
        case .starting: return "Starting…"
        }
    }

    var family: RQStatusStyle.Family {
        switch self {
        case .scheduled: return .blue
        case .waitingForBuild, .releasing, .starting: return .orange
        case .released: return .green
        case .failed: return .red
        }
    }

    var icon: String {
        switch self {
        case .scheduled: return "calendar"
        case .waitingForBuild, .releasing, .starting: return "arrow.triangle.2.circlepath"
        case .released: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        }
    }
}

/// One repo's version in a deploy, and why release-api skipped it.
struct RQDeployItem: Decodable, Equatable, Identifiable {
    let repoFullName: String
    let tag: String
    var state: String = ""
    var error: String = ""

    var id: String { repoFullName }
    var repo: String { ReleaseVersions.repoName(repoFullName) }

    private enum CodingKeys: String, CodingKey { case repoFullName, tag, state, error }

    init(repoFullName: String, tag: String, state: String = "", error: String = "") {
        self.repoFullName = repoFullName
        self.tag = tag
        self.state = state
        self.error = RQDeployment.itemError(error, tag: tag)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        repoFullName = try c.decode(String.self, forKey: .repoFullName)
        tag = try c.decode(String.self, forKey: .tag)
        state = (try? c.decodeIfPresent(String.self, forKey: .state)) ?? nil ?? ""
        error = RQDeployment.itemError((try? c.decodeIfPresent(String.self, forKey: .error)) ?? nil ?? "", tag: tag)
    }
}

/// GET /release's `deployment`: {state, attempt, reason, scheduledFor, items, updatedAt}.
/// An unknown state fails to decode, so the release reads as one that deploys nothing.
struct RQDeployment: Decodable, Equatable {
    var state: DeployState
    var attempt: Int = 1
    var reason: String = ""
    var scheduledFor: Date?
    var updatedAt: Date?
    var items: [RQDeployItem] = []

    private enum CodingKeys: String, CodingKey { case state, attempt, reason, scheduledFor, updatedAt, items }

    init(state: DeployState, attempt: Int = 1, reason: String = "", scheduledFor: Date? = nil,
         updatedAt: Date? = nil, items: [RQDeployItem] = []) {
        self.state = state
        self.attempt = attempt
        self.reason = reason
        self.scheduledFor = scheduledFor
        self.updatedAt = updatedAt
        self.items = items
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let state = DeployState(raw: (try? c.decodeIfPresent(String.self, forKey: .state)) ?? nil) else {
            throw DecodingError.dataCorruptedError(forKey: .state, in: c, debugDescription: "unknown deploy state")
        }
        self.state = state
        attempt = (try? c.decodeIfPresent(Int.self, forKey: .attempt)) ?? nil ?? 1
        reason = (try? c.decodeIfPresent(String.self, forKey: .reason)) ?? nil ?? ""
        func date(_ key: CodingKeys) -> Date? {
            ReleaseDates.valid(((try? c.decodeIfPresent(String.self, forKey: key)) ?? nil).flatMap(Date.fromISO8601))
        }
        scheduledFor = date(.scheduledFor)
        updatedAt = date(.updatedAt)
        items = ((try? c.decodeIfPresent([Lossy].self, forKey: .items)) ?? nil)?.compactMap(\.item)
            .filter { !$0.repoFullName.isEmpty && !$0.tag.isEmpty } ?? []
    }

    private struct Lossy: Decodable {
        let item: RQDeployItem?
        init(from decoder: Decoder) throws { item = try? RQDeployItem(from: decoder) }
    }

    /// A repo's deploy error from release-api in plain words: a version older than the one
    /// running, or one already running, is skipped. Other errors are shown as sent.
    static func itemError(_ error: String, tag: String) -> String {
        if let live = firstCapture(#"older than running \(([^)]+)\)"#, in: error) {
            return "Skipped: \(tag) is older than live (\(live))"
        }
        if let live = firstCapture(#"already at ([^\s,;)]+)"#, in: error) {
            let trimmed = live.replacingOccurrences(of: #"[.:]+$"#, with: "", options: .regularExpression)
            return "Skipped: already live (\(trimmed))"
        }
        return error
    }

    private static func firstCapture(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges > 1, let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }

    /// The chip's hint: "Updated 2 minutes ago", or nil without a time.
    func updatedTitle(now: Date = Date()) -> String? {
        updatedAt.map { "Updated \(ReleaseDates.timeAgo($0, now: now)) ago" }
    }
}

// MARK: Versions

/// One version of a repo (GET /release/versions), newest first.
struct RQRepoVersion: Decodable, Equatable, Identifiable {
    let tag: String
    var name: String?
    var latest: Bool = false
    var includesCR: Bool = false
    var firstWithCR: Bool = false

    var id: String { tag }

    private enum CodingKeys: String, CodingKey { case tag, name, latest, includesCR, firstWithCR }

    init(tag: String, name: String? = nil, latest: Bool = false, includesCR: Bool = false, firstWithCR: Bool = false) {
        self.tag = tag
        self.name = name
        self.latest = latest
        self.includesCR = includesCR
        self.firstWithCR = firstWithCR
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tag = try c.decode(String.self, forKey: .tag)
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? nil
        latest = (try? c.decodeIfPresent(Bool.self, forKey: .latest)) ?? nil ?? false
        includesCR = (try? c.decodeIfPresent(Bool.self, forKey: .includesCR)) ?? nil ?? false
        firstWithCR = (try? c.decodeIfPresent(Bool.self, forKey: .firstWithCR)) ?? nil ?? false
    }
}

/// One repo of a change request and the versions it can be released at; a repo whose
/// lookup failed carries `error` and no versions.
struct RQVersionRepo: Decodable, Equatable, Identifiable {
    let repoFullName: String
    var releases: [RQRepoVersion] = []
    var firstWithCR: String = ""
    var error: String = ""

    var id: String { repoFullName }
    var repo: String { ReleaseVersions.repoName(repoFullName) }

    private enum CodingKeys: String, CodingKey { case repoFullName, releases, firstWithCR, error }

    init(repoFullName: String, releases: [RQRepoVersion] = [], firstWithCR: String = "", error: String = "") {
        self.repoFullName = repoFullName
        self.releases = releases
        self.firstWithCR = firstWithCR
        self.error = error
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        repoFullName = try c.decode(String.self, forKey: .repoFullName)
        releases = ((try? c.decodeIfPresent([RQRepoVersion].self, forKey: .releases)) ?? nil) ?? []
        firstWithCR = (try? c.decodeIfPresent(String.self, forKey: .firstWithCR)) ?? nil ?? ""
        error = (try? c.decodeIfPresent(String.self, forKey: .error)) ?? nil ?? ""
    }

    /// The version picked at first: the first that contains the change request, else the newest.
    var defaultTag: String {
        if !firstWithCR.isEmpty, releases.contains(where: { $0.tag == firstWithCR }) { return firstWithCR }
        return releases.first?.tag ?? ""
    }

    /// Versions are newest first, so one after firstWithCR is older and lacks the change.
    func isOlderThanFirstWithCR(_ tag: String) -> Bool {
        guard !firstWithCR.isEmpty, !tag.isEmpty,
              let first = releases.firstIndex(where: { $0.tag == firstWithCR }),
              let picked = releases.firstIndex(where: { $0.tag == tag }) else { return false }
        return picked > first
    }

    /// "v0.54.0 · Latest · Includes this CR".
    func label(for version: RQRepoVersion) -> String {
        var parts = [version.tag]
        if version.latest { parts.append("Latest") }
        if version.firstWithCR || (!firstWithCR.isEmpty && version.tag == firstWithCR) { parts.append("Includes this CR") }
        return parts.joined(separator: " · ")
    }
}

/// GET /release/versions: `{repos: [...]}`, or wrapped by the gateway as `{releases: {repos}}`.
struct ReleaseVersionsResponse: Decodable {
    let repos: [RQVersionRepo]

    private enum CodingKeys: String, CodingKey { case repos, releases }
    private struct Inner: Decodable { let repos: [RQVersionRepo]? }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let direct = (try? c.decodeIfPresent([Lossy].self, forKey: .repos)) ?? nil
        let wrapped = ((try? c.decodeIfPresent(InnerLossy.self, forKey: .releases)) ?? nil)?.repos
        repos = (direct ?? wrapped ?? []).compactMap(\.repo).filter { !$0.repoFullName.isEmpty }
    }

    private struct Lossy: Decodable {
        let repo: RQVersionRepo?
        init(from decoder: Decoder) throws { repo = try? RQVersionRepo(from: decoder) }
    }

    private struct InnerLossy: Decodable { let repos: [Lossy]? }
}

enum ReleaseVersions {
    /// "bluefunda/cai-bff" -> "cai-bff".
    static func repoName(_ full: String) -> String {
        full.split(separator: "/").last.map(String.init) ?? full
    }
}

/// `deploy` on POST/PUT /release: the version per repo, and whether an older one than the
/// running one may be installed.
struct ReleaseDeployPayload: Encodable, Equatable {
    struct Item: Encodable, Equatable {
        let repoFullName: String
        let tag: String
    }

    let items: [Item]
    let allowDowngrade: Bool
}

// MARK: Bulk actions

/// POST /release/mark-released, /hide and /unhide answer the ids done under `marked`,
/// `hidden` or `unhidden`, and `skipped: [{id, reason}]`.
struct ReleaseBulkResponse: Decodable, EmptyDecodableResponse {
    struct Skipped: Decodable, Equatable {
        let id: Int?
        let reason: String?
    }

    let done: [Int]?
    let skipped: [Skipped]

    static var empty: Self { Self(done: nil, skipped: []) }

    init(done: [Int]?, skipped: [Skipped]) {
        self.done = done
        self.skipped = skipped
    }

    private enum CodingKeys: String, CodingKey { case marked, hidden, unhidden, skipped }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        done = ((try? c.decodeIfPresent([Int].self, forKey: .marked)) ?? nil)
            ?? ((try? c.decodeIfPresent([Int].self, forKey: .hidden)) ?? nil)
            ?? ((try? c.decodeIfPresent([Int].self, forKey: .unhidden)) ?? nil)
        skipped = ((try? c.decodeIfPresent([Skipped].self, forKey: .skipped)) ?? nil) ?? []
    }
}

struct ReleaseMarkPayload: Encodable, Equatable {
    let changeRequestIds: [Int]
    var note: String = ""
}

struct ReleaseIdsPayload: Encodable, Equatable {
    let changeRequestIds: [Int]
}

// MARK: Tabs

enum ReleaseView: String, CaseIterable, Identifiable {
    case ready, scheduled, released
    var id: String { rawValue }
    var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }

    var emptyTitle: String {
        switch self {
        case .ready: return "Nothing ready to release"
        case .scheduled: return "Nothing scheduled"
        case .released: return "Nothing released yet"
        }
    }

    var emptyText: String {
        switch self {
        case .ready:
            return "Change requests appear here once they are completed and all their pull requests are merged."
        case .scheduled: return "Release a change request from Ready to schedule it."
        case .released: return "Released change requests are listed here, newest first."
        }
    }
}

/// The ready requests of one project, newest first.
struct ReadyProjectGroup: Identifiable, Equatable {
    let key: String
    let name: String
    var requests: [ChangeRequest]
    var id: String { key }
}

/// The releases starting on one day; `date` nil groups the undated ones.
struct ReleaseDayGroup: Identifiable {
    let date: Date?
    var releases: [RQRelease]
    var id: String { date.map { "\($0.timeIntervalSince1970)" } ?? "none" }
}

enum ReleaseLists {
    static let noProject = "none"
    /// A deploy within this long of its start counts as on its way.
    static let soon: TimeInterval = 60

    static func projectKey(_ projectId: String?) -> String { projectId ?? noProject }

    static func projectLabel(id: String?, name: String?) -> String {
        name ?? id.map { "Project \($0)" } ?? "No project"
    }

    /// Ready to release: every linked pull request merged and the request completed.
    static func isReadyToRelease(_ request: ChangeRequest) -> Bool {
        request.merged && request.status == .completed
    }

    /// Scheduled: every release not yet released (planned, deploying or failed). Hidden
    /// ones are in neither tab.
    static func scheduled(_ releases: [RQRelease]) -> [RQRelease] {
        releases.filter { $0.status != .skipped && !$0.isReleased }
    }

    /// Released: newest first.
    static func released(_ releases: [RQRelease]) -> [RQRelease] {
        releases.filter { $0.status != .skipped && $0.isReleased }.sorted { lhs, rhs in
            let left = lhs.plannedOn ?? .distantPast, right = rhs.plannedOn ?? .distantPast
            if left != right { return left > right }
            return (lhs.updatedAt ?? .distantPast) > (rhs.updatedAt ?? .distantPast)
        }
    }

    /// Ready requests in one group per project: newest first inside a group, groups ordered
    /// by their newest request.
    static func groupByProject(_ requests: [ChangeRequest]) -> [ReadyProjectGroup] {
        func readyTime(_ request: ChangeRequest) -> Date {
            request.completedAt ?? request.updatedAt ?? request.createdAt ?? .distantPast
        }
        let sorted = requests.sorted { lhs, rhs in
            let left = readyTime(lhs), right = readyTime(rhs)
            if left != right { return left > right }
            return (Int(lhs.id) ?? 0) > (Int(rhs.id) ?? 0)
        }
        var groups: [ReadyProjectGroup] = []
        for request in sorted {
            let key = projectKey(request.projectId)
            if let index = groups.firstIndex(where: { $0.key == key }) {
                groups[index].requests.append(request)
            } else {
                groups.append(ReadyProjectGroup(key: key, name: projectLabel(id: request.projectId, name: request.projectName),
                                                requests: [request]))
            }
        }
        return groups
    }

    /// The Project filter's choices, by name, "No project" last.
    static func projectOptions(_ pairs: [(id: String?, name: String?)]) -> [(key: String, name: String)] {
        var seen: [String: String] = [:]
        for pair in pairs where seen[projectKey(pair.id)] == nil {
            seen[projectKey(pair.id)] = projectLabel(id: pair.id, name: pair.name)
        }
        return seen.map { (key: $0.key, name: $0.value) }.sorted { lhs, rhs in
            if (lhs.key == noProject) != (rhs.key == noProject) { return rhs.key == noProject }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    /// One section per day a release starts, earliest first; undated releases last.
    static func groupByDay(_ releases: [RQRelease], calendar: Calendar = .current) -> [ReleaseDayGroup] {
        var groups: [ReleaseDayGroup] = []
        for release in releases {
            let day = (release.startsAt ?? release.plannedOn).map { calendar.startOfDay(for: $0) }
            if let index = groups.firstIndex(where: { $0.date == day }) {
                groups[index].releases.append(release)
            } else {
                groups.append(ReleaseDayGroup(date: day, releases: [release]))
            }
        }
        return groups.sorted { lhs, rhs in
            switch (lhs.date, rhs.date) {
            case (nil, _): return false
            case (_, nil): return true
            case let (left?, right?): return left < right
            }
        }
    }

    /// A deploy on its way: waiting for its build, releasing, or scheduled to start within a
    /// minute of `now`.
    static func isDeployInProgress(_ release: RQRelease, now: Date = Date()) -> Bool {
        guard let deployment = release.deployment else { return false }
        switch deployment.state {
        case .waitingForBuild, .releasing: return true
        case .scheduled: return deployment.scheduledFor.map { $0 <= now.addingTimeInterval(soon) } ?? false
        default: return false
        }
    }

    /// When the next scheduled deploy comes within a minute of starting, or nil.
    static func nextDeployStart(_ releases: [RQRelease], now: Date = Date()) -> Date? {
        releases.compactMap { release -> Date? in
            guard release.deployment?.state == .scheduled, let start = release.deployment?.scheduledFor else { return nil }
            let at = start.addingTimeInterval(-soon)
            return at > now ? at : nil
        }.min()
    }

    /// A deploy that ended: released or failed.
    static func isDeployFinished(_ release: RQRelease?) -> Bool {
        guard let state = release?.deployment?.state else { return false }
        return state == .released || state == .failed
    }

    /// "CR 1030": the request number's digits, else the change request id.
    static func crLabel(_ release: RQRelease) -> String {
        let number = (release.requestId ?? "")
            .replacingOccurrences(of: #"^CR[-\s]*"#, with: "", options: [.regularExpression, .caseInsensitive])
        return "CR \(number.isEmpty ? release.changeRequestId : number)"
    }

    /// "CR 1030 released" or "CR 1030 failed: build failed".
    static func finishedMessage(_ release: RQRelease) -> String {
        let label = crLabel(release)
        if release.deployment?.state == .released { return "\(label) released" }
        let reason = release.deployment?.reason ?? ""
        return reason.isEmpty ? "\(label) failed" : "\(label) failed: \(reason)"
    }
}
