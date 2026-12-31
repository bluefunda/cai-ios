import Foundation

// MARK: - Usage limits
// Usage-limit notices for the chat, as on the web (utilities/usageLimits.js): a warning above
// the composer once the session (5-hour) or weekly usage passes 75%, and again at 90%; and a
// notice at the limit that says when it resets, with Upgrade (Free plans only), Switch to
// Quick and View usage.

enum UsageWindowKind: String, Codable {
    case session, weekly

    var scope: String { self == .weekly ? "this week" : "this session" }
    var name: String { self == .weekly ? "weekly" : "session" }
}

struct UsageWindow: Equatable {
    let kind: UsageWindowKind
    /// 0…100+.
    let percent: Double
    let resetAt: Date?
}

struct UsageWarning: Equatable {
    let kind: UsageWindowKind
    let percent: Double
    let resetAt: Date?
    /// 75 or 90.
    let level: Int
}

/// The notice shown when a send is refused: a usage limit (`limit`), or a short pause
/// (`throttle`, per-minute limits) shown with the server's own text.
struct UsageLimitNotice: Equatable {
    enum Kind: Equatable { case limit, throttle }

    let kind: Kind
    let window: UsageWindowKind?
    /// The organization's limit, not the user's: no Upgrade.
    let isOrg: Bool
    let resetAt: Date?
    var message: String = ""
}

enum UsageLimits {
    static let warningLevels = [90, 75]

    /// Session and weekly usage with their reset times; a window without a limit is nil.
    static func windows(_ info: RateLimitInfo) -> (session: UsageWindow?, weekly: UsageWindow?) {
        let session = info.hourlyLimit > 0
            ? UsageWindow(kind: .session, percent: Double(info.hourlyUsed) / Double(info.hourlyLimit) * 100,
                          resetAt: info.hourlyResetsAt)
            : nil
        let weekly = info.weeklyLimit > 0
            ? UsageWindow(kind: .weekly, percent: Double(info.weeklyUsed) / Double(info.weeklyLimit) * 100,
                          resetAt: info.weeklyResetsAt)
            : nil
        return (session, weekly)
    }

    /// The window past 75% or 90% (but under 100%) with the highest level; on a tie, the fuller
    /// one, then weekly (the longer wait). Nil when none.
    static func warning(_ info: RateLimitInfo) -> UsageWarning? {
        let (session, weekly) = windows(info)
        var best: UsageWarning?
        for window in [weekly, session].compactMap({ $0 }) where window.percent < 100 {
            guard let level = warningLevels.first(where: { window.percent >= Double($0) }) else { continue }
            let candidate = UsageWarning(kind: window.kind, percent: window.percent, resetAt: window.resetAt, level: level)
            guard let current = best else {
                best = candidate
                continue
            }
            if level > current.level || (level == current.level && window.percent > current.percent) { best = candidate }
        }
        return best
    }

    /// "resets at 6:40 PM" for the session (with the weekday when it isn't today), "resets Mon
    /// 9:00 AM" for the week, "resets soon" when the time isn't known. Local time.
    static func resetPhrase(_ resetAt: Date?, window: UsageWindowKind?, now: Date = Date(),
                            calendar: Calendar = .current, locale: Locale = .current) -> String {
        guard let resetAt else { return "resets soon" }
        let clock = formatter("jmm", calendar: calendar, locale: locale).string(from: resetAt)
        if window == .session, calendar.isDate(resetAt, inSameDayAs: now) { return "resets at \(clock)" }
        let day = formatter("EEE", calendar: calendar, locale: locale).string(from: resetAt)
        return "resets \(day) \(clock)"
    }

    private static func formatter(_ template: String, calendar: Calendar, locale: Locale) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter
    }

    /// "You've used 90% of this session · resets at 6:40 PM".
    static func warningText(_ warning: UsageWarning, now: Date = Date(), calendar: Calendar = .current,
                            locale: Locale = .current) -> String {
        let percent = min(Int(warning.percent.rounded(.down)), 99)
        let reset = resetPhrase(warning.resetAt, window: warning.kind, now: now, calendar: calendar, locale: locale)
        return "You've used \(percent)% of \(warning.kind.scope) · \(reset)"
    }

    private static func window(fromPeriod period: String) -> UsageWindowKind? {
        switch period {
        case "hourly", "org_hourly": return .session
        case "weekly", "org_weekly": return .weekly
        default: return nil
        }
    }

    /// The at-limit notice from a stream rejection (`rate_limited`, or an `error` carrying
    /// `period` / `upgrade_required`).
    static func notice(period: String, resetInSeconds: Int, message: String = "", now: Date = Date()) -> UsageLimitNotice {
        let window = window(fromPeriod: period)
        return UsageLimitNotice(kind: window == nil ? .throttle : .limit, window: window,
                                isOrg: period.hasPrefix("org_"),
                                resetAt: resetInSeconds > 0 ? now.addingTimeInterval(TimeInterval(resetInSeconds)) : nil,
                                message: message)
    }

    /// The at-limit notice from the usage when a limit is used up, else nil.
    static func notice(from info: RateLimitInfo) -> UsageLimitNotice? {
        let (session, weekly) = windows(info)
        if let weekly, weekly.percent >= 100 {
            return UsageLimitNotice(kind: .limit, window: .weekly, isOrg: false, resetAt: weekly.resetAt)
        }
        if let session, session.percent >= 100 {
            return UsageLimitNotice(kind: .limit, window: .session, isOrg: false, resetAt: session.resetAt)
        }
        return nil
    }

    /// "You've reached your session limit — resets at 6:40 PM."
    static func limitText(_ notice: UsageLimitNotice, now: Date = Date(), calendar: Calendar = .current,
                          locale: Locale = .current) -> String {
        guard notice.kind == .limit else {
            if !notice.message.isEmpty { return notice.message }
            guard let resetAt = notice.resetAt else { return "Sending is paused for a moment — try again soon." }
            let clock = formatter("jmm", calendar: calendar, locale: locale).string(from: resetAt)
            return "Sending is paused for a moment — try again at \(clock)."
        }
        let name = notice.window?.name ?? "session"
        let lead = notice.isOrg ? "Your organization has reached its \(name) limit" : "You've reached your \(name) limit"
        return "\(lead) — \(resetPhrase(notice.resetAt, window: notice.window, now: now, calendar: calendar, locale: locale))."
    }

    /// Upgrade only for Free (or not yet known) plans, never on an organization's limit or an
    /// organization-provided plan.
    static func canUpgrade(_ notice: UsageLimitNotice?, planName: String?) -> Bool {
        guard let notice, notice.kind == .limit, !notice.isOrg else { return false }
        if let planName, PlanDisplay.isOrgProvided(plan: planName) { return false }
        return PlanDisplay.isFreePlan(planName)
    }

    // MARK: Dismissal (per device)

    /// Reset times come from "fetched at + seconds", so one window's reset can differ by a few
    /// seconds between fetches.
    static let sameReset: TimeInterval = 10 * 60
    private static let dismissKey = "cai_usage_warning_dismissed"

    private struct Dismissed: Codable {
        let level: Int
        let resetAt: Date?
    }

    private static func key(_ userId: String?) -> String { userId.map { "\(dismissKey):\($0)" } ?? dismissKey }

    private static func readDismissed(_ userId: String?, defaults: UserDefaults) -> [String: Dismissed] {
        guard let data = defaults.data(forKey: key(userId)) else { return [:] }
        return (try? JSONDecoder().decode([String: Dismissed].self, from: data)) ?? [:]
    }

    /// True when this window's warning was closed at this level (or higher) for this reset.
    static func isDismissed(_ warning: UsageWarning, userId: String?, defaults: UserDefaults = .standard) -> Bool {
        guard let entry = readDismissed(userId, defaults: defaults)[warning.kind.rawValue],
              entry.level >= warning.level else { return false }
        guard let closed = entry.resetAt, let reset = warning.resetAt else { return entry.resetAt == warning.resetAt }
        return abs(closed.timeIntervalSince(reset)) < sameReset
    }

    static func dismiss(_ warning: UsageWarning, userId: String?, defaults: UserDefaults = .standard) {
        var all = readDismissed(userId, defaults: defaults)
        all[warning.kind.rawValue] = Dismissed(level: warning.level, resetAt: warning.resetAt)
        if let data = try? JSONEncoder().encode(all) { defaults.set(data, forKey: key(userId)) }
    }
}

/// Where a usage notice's button goes: the app's own Pro purchase, or Settings → Usage.
enum UsageNavigation: String, Identifiable {
    case upgrade, viewUsage
    var id: String { rawValue }
}
