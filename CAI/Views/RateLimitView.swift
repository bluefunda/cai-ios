import SwiftUI

struct RateLimitView: View {
    @EnvironmentObject var chatManager: ChatManager
    @EnvironmentObject var iapManager: IAPManager
    @EnvironmentObject var authManager: AuthManager
    @State private var isRefreshing = false
    @State private var lastFetchedAt = Date()

    // Driven only by the resolved plan's actual weekly limit — not by realm. A TRM-realm
    // account with a real pro/free plan should see its real usage like anyone else;
    // "Unlimited" is reserved for a plan actually configured with no weekly cap.
    private var isUnlimited: Bool {
        chatManager.rateLimit?.weeklyLimit == 0
    }

    // No own NavigationStack — this is embedded directly as SettingsView's Usage detail
    // pane (which already provides one), matching cai-android's flat Settings -> Usage
    // navigation instead of pushing through an extra intermediate summary screen.
    var body: some View {
        Group {
            if let info = chatManager.rateLimit {
                if isUnlimited {
                    unlimitedContent
                } else {
                    rateContent(info: info)
                }
            } else if let rateLimitError = chatManager.rateLimitError {
                ErrorRateLimitView(message: rateLimitError)
            } else {
                LoadingRateLimitView()
            }
        }
        .navigationTitle("Usage & Limits")
        #if targetEnvironment(macCatalyst)
        .navigationBarTitleDisplayMode(.inline)
        #else
        .navigationBarTitleDisplayMode(.large)
        #endif
        .task {
            isRefreshing = true
            await chatManager.loadRateLimit()
            lastFetchedAt = Date()
            isRefreshing = false
        }
    }

    private var unlimitedContent: some View {
        List {
            Section {
                HStack(spacing: 12) {
                    Image(systemName: "checkmark.seal.fill")
                        .foregroundColor(.green)
                        #if targetEnvironment(macCatalyst)
                        .font(.system(size: 20))
                        #else
                        .font(.title2)
                        #endif
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Unlimited Access")
                            #if targetEnvironment(macCatalyst)
                            .font(MacSettingsFont.rowSemibold)
                            #else
                            .font(.headline)
                            #endif
                        Text("No token limits apply to your account.")
                            #if targetEnvironment(macCatalyst)
                            .font(MacSettingsFont.secondary)
                            #else
                            .font(.subheadline)
                            #endif
                            .foregroundColor(.secondary)
                    }
                }
                .padding(.vertical, 4)
            } header: {
                Text("Status")
                    #if targetEnvironment(macCatalyst)
                    .font(MacSettingsFont.sectionHeader)
                    #endif
            }

            Section {
                LastUpdatedRow(
                    lastFetchedAt: lastFetchedAt,
                    isRefreshing: isRefreshing,
                    onRefresh: refresh
                )
            }
        }
    }

    @ViewBuilder
    private func rateContent(info: RateLimitInfo) -> some View {
        List {
            // Plan Badge
            Section {
                HStack {
                    Label("Account", systemImage: "person.circle")
                        #if targetEnvironment(macCatalyst)
                        .font(MacSettingsFont.row)
                        #endif
                    Spacer()
                    Text(Self.planText(info.planName,
                                       organization: iapManager.orgName ?? authManager.currentUser?.organization))
                        #if targetEnvironment(macCatalyst)
                        .font(MacSettingsFont.caption)
                        #else
                        .font(.caption)
                        #endif
                        .foregroundColor(.secondary)
                }

                if PlanDisplay.isOrgProvided(plan: info.planName) {
                    Label("Provided by your organization", systemImage: "building.2")
                        #if targetEnvironment(macCatalyst)
                        .font(MacSettingsFont.row)
                        #endif
                        .accessibilityIdentifier("usage.orgProvided")
                }

                if info.isBlocked {
                    HStack {
                        Image(systemName: "exclamationmark.octagon.fill")
                            .foregroundColor(.red)
                        Text(info.blockReason ?? "Account is blocked")
                            .foregroundColor(.red)
                            #if targetEnvironment(macCatalyst)
                            .font(MacSettingsFont.secondary)
                            #else
                            .font(.subheadline)
                            #endif
                    }
                }
            } header: {
                Text("Plan")
                    #if targetEnvironment(macCatalyst)
                    .font(MacSettingsFont.sectionHeader)
                    #endif
            }

            // Hourly Usage (5-hour rolling session window)
            if info.hourlyLimit > 0 {
                Section {
                    UsageRow(resetLabel: Self.resetPhrase(info.hourlyResetLabel), percent: info.hourlyPercent)
                } header: {
                    Text("Current Session")
                        #if targetEnvironment(macCatalyst)
                        .font(MacSettingsFont.sectionHeader)
                        #endif
                }
            }

            // Weekly Usage
            if info.weeklyLimit > 0 {
                Section {
                    UsageRow(resetLabel: Self.resetPhrase(info.resetLabel), percent: info.weeklyPercent)
                } header: {
                    Text("Weekly Limits")
                        #if targetEnvironment(macCatalyst)
                        .font(MacSettingsFont.sectionHeader)
                        #endif
                }
            }

            Section {
                LastUpdatedRow(
                    lastFetchedAt: lastFetchedAt,
                    isRefreshing: isRefreshing,
                    onRefresh: refresh
                )
            }
        }
    }

    private func refresh() {
        isRefreshing = true
        Task {
            await chatManager.loadRateLimit()
            lastFetchedAt = Date()
            isRefreshing = false
        }
    }

    private func planColor(_ plan: String) -> Color {
        switch plan.lowercased() {
        case "enterprise": return .purple
        case "premium": return .blue
        case "trial": return .orange
        default: return .gray
        }
    }

    // "shortly" is an adverb, not a duration — "Resets in shortly" reads as broken
    // grammar. It shows up whenever the window's own reset timestamp has already
    // elapsed but no new request has come in yet to roll it forward, so the honest
    // phrasing is that the window resets immediately on next use, not "in" some
    // duration.
    /// "Org · TRM" for the org plan, else the plan's capitalized name.
    static func planText(_ plan: String, organization: String?) -> String {
        plan.lowercased() == "org" ? PlanDisplay.label(plan, organization: organization, withPlan: true) : plan.capitalized
    }

    static func resetPhrase(_ label: String) -> String {
        label == "shortly" ? "Resets shortly" : "Resets in \(label)"
    }
}

// MARK: - Usage Row

// No raw token counts or "remaining" figures — just the reset countdown, the bar
// itself, and a percentage, matching how Claude's own usage-limits UI presents this:
// the exact numbers aren't meaningful to end users, only how close they are to the
// limit and when it clears.
struct UsageRow: View {
    let resetLabel: String
    let percent: Double

    private var progressColor: Color {
        if percent > 0.9 { return .red }
        if percent > 0.7 { return .orange }
        return .blue
    }

    var body: some View {
        HStack(spacing: 12) {
            // layoutPriority + lineLimit keep two-part durations ("4h 45m", "6d 23h")
            // on one line instead of wrapping and desyncing this row's height against
            // its sibling row.
            Text(resetLabel)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .lineLimit(1)
                .layoutPriority(1)

            ProgressView(value: percent)
                .tint(progressColor)
                .animation(.easeInOut, value: percent)

            Text("\(Int(percent * 100))%")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Last Updated Row

struct LastUpdatedRow: View {
    let lastFetchedAt: Date
    let isRefreshing: Bool
    let onRefresh: () -> Void

    // Ticks every 30s so this stays honest while the user sits on the screen,
    // instead of freezing at "just now" forever once the fetch completes.
    var body: some View {
        HStack(spacing: 8) {
            Button {
                onRefresh()
            } label: {
                if isRefreshing {
                    ProgressView()
                        .frame(width: 18, height: 18)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption.weight(.medium))
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
            }
            .buttonStyle(.plain)
            .disabled(isRefreshing)
            .foregroundColor(.secondary)
            .bfPointerHover()

            TimelineView(.periodic(from: lastFetchedAt, by: 30)) { context in
                Text("Last updated: \(label(now: context.date))")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Spacer()
        }
    }

    private func label(now: Date) -> String {
        let elapsedMinutes = Int(now.timeIntervalSince(lastFetchedAt) / 60)
        switch elapsedMinutes {
        case ..<1: return "just now"
        case ..<60: return "\(elapsedMinutes)m ago"
        default: return "\(elapsedMinutes / 60)h ago"
        }
    }
}

// MARK: - Loading State

struct LoadingRateLimitView: View {
    var body: some View {
        VStack(spacing: 20) {
            ProgressView()
            Text("Loading usage data…")
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Error State

struct ErrorRateLimitView: View {
    let message: String

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.title)
                .foregroundStyle(BFColor.error)
            Text("Couldn't load usage data")
                .font(.headline)
            Text(message)
                .font(.caption)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

#Preview {
    NavigationStack { RateLimitView() }
        .environmentObject({
            let m = ChatManager(service: BFFChatService())
            m.rateLimit = RateLimitInfo(
                planName: "pro",
                hourlyUsed: 7_500,
                hourlyLimit: 10_000,
                weeklyUsed: 45_000,
                weeklyLimit: 100_000,
                isBlocked: false,
                blockReason: nil,
                resetLabel: "1h",
                hourlyResetLabel: "3h 20m"
            )
            return m
        }())
}

// The composer's inline usage banner and its blocking modal — moved here
// from ChatView.swift (SwiftLint file_length), next to the rest of the
// rate-limit UI they belong with. Previews live in
// RateLimitBannerPreviews.swift.

// MARK: - Model
// Moved here from ChatManager.swift, which is at SwiftLint's file_length limit.

enum RateLimitStatus {
    case normal
    case warning   // hourly or weekly >= 80%
    case exceeded  // hourly or weekly >= 100%
    case blocked
}

struct RateLimitInfo {
    let planName: String
    let hourlyUsed: Int
    let hourlyLimit: Int
    let weeklyUsed: Int
    let weeklyLimit: Int
    let isBlocked: Bool
    let blockReason: String?
    /// Reset countdown for whichever period is primary/exceeded — currently always weekly.
    let resetLabel: String
    /// The 5-hour session window's own reset countdown, independent of `resetLabel` above.
    let hourlyResetLabel: String
    /// When each window resets, from the same response — so the app can reload the usage the
    /// moment a reached limit renews instead of staying restricted until relaunch.
    var hourlyResetsAt: Date?
    var weeklyResetsAt: Date?

    var hourlyPercent: Double {
        guard hourlyLimit > 0 else { return 0 }
        return min(Double(hourlyUsed) / Double(hourlyLimit), 1.0)
    }

    var weeklyPercent: Double {
        guard weeklyLimit > 0 else { return 0 }
        return min(Double(weeklyUsed) / Double(weeklyLimit), 1.0)
    }

    var status: RateLimitStatus {
        if isBlocked { return .blocked }
        if hourlyPercent >= 1.0 || weeklyPercent >= 1.0 { return .exceeded }
        if hourlyPercent >= 0.8 || weeklyPercent >= 0.8 { return .warning }
        return .normal
    }

    /// Converts a reset countdown in seconds to a human-readable string (e.g.
    /// "3h 20m", "2d 5h", "45s") — mirrors cai-mcp-go's FormatResetLabel.
    /// Used whenever a server response doesn't carry a pre-formatted label of
    /// its own (e.g. the SSE `rate_limited` stream event only sends seconds,
    /// never a label), so the UI always shows an exact countdown instead of a
    /// vague fallback like "soon".
    static func formatResetLabel(seconds: Int) -> String {
        guard seconds > 0 else { return "shortly" }
        let days = seconds / 86400
        let hours = (seconds % 86400) / 3600
        let mins = (seconds % 3600) / 60
        switch (days, hours, mins) {
        case let (d, h, _) where d > 0 && h > 0: return "\(d)d \(h)h"
        case let (d, _, _) where d > 0: return "\(d)d"
        case let (_, h, m) where h > 0 && m > 0: return "\(h)h \(m)m"
        case let (_, h, _) where h > 0: return "\(h)h"
        case let (_, _, m) where m > 0: return "\(m)m"
        default: return "\(seconds)s"
        }
    }
}

// MARK: - Which limit's reset to show

extension RateLimitInfo {
    /// The reset time of the limit that's actually binding: the session (hourly) one when it is
    /// used up or the fuller of the two, otherwise the weekly one. `resetLabel` alone is the
    /// weekly reset, so a used-up session limit read "renews in 5d 15h" instead of "3h 53m".
    var bindingResetLabel: String {
        if hourlyPercent >= 1.0 { return hourlyResetLabel }
        if weeklyPercent >= 1.0 { return resetLabel }
        return hourlyPercent >= weeklyPercent ? hourlyResetLabel : resetLabel
    }
    /// When to reload the usage: the reset of the limit that's reached (nil while nothing is),
    /// a couple of seconds late so the server has rolled the window over.
    var refreshAt: Date? {
        guard status == .exceeded else { return nil }
        let reset = hourlyPercent >= 1.0 ? hourlyResetsAt : weeklyResetsAt
        return reset?.addingTimeInterval(2)
    }
}

// MARK: - Rate Limit Banner

struct RateLimitBanner: View {
    let status: RateLimitStatus
    let percent: Double
    let resetLabel: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: status == .warning ? "exclamationmark.triangle.fill" : "xmark.octagon.fill")
                .foregroundColor(bannerColor)
            Text(message)
                .font(.caption)
                .foregroundColor(bannerColor)
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(bannerColor.opacity(0.1))
    }

    private var bannerColor: Color {
        status == .warning ? BFColor.warning : BFColor.error
    }

    private var message: String {
        switch status {
        case .warning:
            return "You've used \(Int(percent * 100))% of your usage limit"
        case .exceeded:
            return "Usage limit reached — renews in \(resetLabel)"
        case .blocked:
            return "Your account has been temporarily blocked."
        case .normal:
            return ""
        }
    }
}

// MARK: - Rate Limit Modal

struct RateLimitModal: View {
    let info: RateLimitInfo?
    let period: String
    let resetLabel: String
    let onClose: () -> Void
    let onUpgrade: () -> Void

    private var planName: String { info?.planName ?? "current" }

    private var isWeekly: Bool {
        if let info, info.weeklyPercent >= 1.0 && info.hourlyPercent < 1.0 { return true }
        return period == "weekly"
    }

    var body: some View {
        VStack(spacing: 0) {
            // Badge-icon header — mirrors the "You're on Pro" treatment in
            // SubscriptionView (tinted circle + SF Symbol) instead of a solid
            // color banner, so this reads as an in-brand alert rather than a
            // raw system-red warning.
            VStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(BFColor.error.opacity(0.12))
                        .frame(width: 64, height: 64)
                    Image(systemName: "xmark.octagon.fill")
                        .font(.system(size: 26))
                        .foregroundStyle(BFColor.error)
                }
                Text("Usage Limit Reached")
                    .font(.headline)
                    .fontWeight(.semibold)
                    .foregroundStyle(BFColor.textHeading)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, BFSpacing._6)
            .padding(.bottom, BFSpacing._3)

            VStack(alignment: .leading, spacing: 8) {
                Text("You've reached your **\(planName)** plan's usage limit for now.")
                    .font(.body)
                    .foregroundStyle(BFColor.textBody)
                Text("Your \(isWeekly ? "weekly" : "session") limit renews in **\(resetLabel)** — you can continue chatting once it resets.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.bottom, 16)

            BFHairline()

            HStack(spacing: 12) {
                Spacer()
                Button("Close", action: onClose)
                    .buttonStyle(.bordered)
                    .bfPointerHover()
                Button("Upgrade to Premium", action: onUpgrade)
                    .buttonStyle(.borderedProminent)
                    .tint(BFColor.primary)
                    .bfPointerHover()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .background(BFColor.surfaceRaised)
        .clipShape(RoundedRectangle(cornerRadius: BFRadius.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: BFRadius.card, style: .continuous)
                .strokeBorder(BFColor.hairline, lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.22), radius: 30, x: 0, y: 12)
        .padding(.horizontal, 24)
    }
}
