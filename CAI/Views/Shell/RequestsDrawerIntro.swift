import SwiftUI

// MARK: - Requests Drawer Intro
// iPhone only: the first time a user switches to Requests from the bottom bar (cai-ios#508),
// the drawer opens by itself, once, so the features behind ☰ (Projects, Templates, Releases,
// …) aren't missed. Remembered per signed-in user, so another account on the same device sees
// it once too. Closed again within `quickCloseInterval`, a dot stays on ☰ until the user opens
// the drawer themselves. iPad and Mac list every feature on the rail and never use this.

@MainActor
@Observable
final class RequestsDrawerIntro {
    /// The intro opened the drawer and it hasn't closed since: the drawer shows the hint.
    private(set) var isAutoOpened = false
    /// The dot on ☰ after a quick close of the auto-opened drawer.
    private(set) var showsDot = false

    static let shownPrefix = "requests_drawer_intro_shown_"
    static let dotPrefix = "requests_drawer_intro_dot_"
    /// A close sooner than this after the auto-open reads as "dismissed unseen".
    static let quickCloseInterval: TimeInterval = 2

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var userId: String?
    @ObservationIgnored private var autoOpenedAt: Date?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Loads the signed-in user's state; nil (signed out) never auto-opens.
    func setUser(_ id: String?) {
        guard id != userId else { return }
        userId = id
        isAutoOpened = false
        autoOpenedAt = nil
        showsDot = id.map { defaults.bool(forKey: Self.dotPrefix + $0) } ?? false
    }

    /// Whether switching to Requests should open the drawer: once per user.
    var shouldAutoOpen: Bool {
        guard let userId else { return false }
        return !defaults.bool(forKey: Self.shownPrefix + userId)
    }

    /// Marks the intro shown as the drawer auto-opens, so closing it at once still counts.
    func recordAutoOpened(at date: Date = Date()) {
        guard let userId else { return }
        defaults.set(true, forKey: Self.shownPrefix + userId)
        isAutoOpened = true
        autoOpenedAt = date
    }

    /// The drawer opened. Only an open by the user (not the auto-open) in the Requests space
    /// clears the dot, for good.
    func recordDrawerOpened(inRequests: Bool) {
        guard inRequests, !isAutoOpened, showsDot, let userId else { return }
        showsDot = false
        defaults.removeObject(forKey: Self.dotPrefix + userId)
    }

    /// The drawer closed. Ends the auto-open, leaving the dot after a quick close.
    func recordDrawerClosed(at date: Date = Date()) {
        guard isAutoOpened else { return }
        isAutoOpened = false
        defer { autoOpenedAt = nil }
        guard let userId, let autoOpenedAt,
              date.timeIntervalSince(autoOpenedAt) < Self.quickCloseInterval else { return }
        showsDot = true
        defaults.set(true, forKey: Self.dotPrefix + userId)
    }

    /// The iPhone drawer's open state changed (AppShell's `sidebarOpen`).
    func drawerChanged(isOpen: Bool, inRequests: Bool) {
        if isOpen {
            recordDrawerOpened(inRequests: inRequests)
        } else {
            recordDrawerClosed()
        }
    }

    /// Opens the drawer if this user hasn't had the intro yet. Call after switching to Requests.
    func autoOpenIfNeeded(_ isOpen: Binding<Bool>) {
        guard shouldAutoOpen, !isOpen.wrappedValue else { return }
        recordAutoOpened()
        withAnimation(.spring(duration: 0.25)) { isOpen.wrappedValue = true }
    }

    /// The hint at the top of the auto-opened drawer. Names only features this user has
    /// (Releases needs a role), so it never promises a row that isn't there.
    static func hint(for destinations: [RequestsDestination]) -> String {
        let named: [(RequestsDestination, String)] = [
            (.projects, "projects"), (.requestTemplates, "templates"), (.releases, "releases"),
            (.teams, "teams"), (.messages, "messages"),
        ]
        let items = named.filter { destinations.contains($0.0) }.prefix(3).map(\.1)
        guard !items.isEmpty else { return "Everything in Requests is here. Tap ☰ anytime." }
        return "Everything in Requests is here: \(items.joined(separator: ", ")) and more. Tap ☰ anytime."
    }
}
