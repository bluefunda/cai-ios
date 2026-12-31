import Foundation

// MARK: - Destinations
// The second level of the Space → Destination model (docs/BLUEREQUESTS_INTEGRATION.md
// P2). Replaces the old two-value `AppMode` (chat/code), which hid Code behind a lone
// sidebar row. Raw values are what WorkspaceStore persists per space.

enum AssistantDestination: String, CaseIterable, Identifiable {
    case chats, code, files, agents

    var id: String { rawValue }

    var title: String {
        switch self {
        case .chats: return "Chats"
        case .code: return "Code"
        case .files: return "Files"
        case .agents: return "Agents"
        }
    }

    var icon: String {
        switch self {
        case .chats: return "bubble.left.and.bubble.right"
        case .code: return "chevron.left.forwardslash.chevron.right"
        case .files: return "folder"
        case .agents: return "brain.head.profile"
        }
    }

    /// Reads the pre-spaces `app_mode` value ("chat" / "code") once, so a user who
    /// left the app in Code comes back to Code. Removes the old key afterwards.
    static func migratingLegacyAppMode(defaults: UserDefaults) -> AssistantDestination? {
        guard let legacy = defaults.string(forKey: legacyAppModeKey) else { return nil }
        defaults.removeObject(forKey: legacyAppModeKey)
        return legacy == "code" ? .code : .chats
    }

    static let legacyAppModeKey = "app_mode"

    /// Code is hidden for now (as the web dropped its ABAPer link); its screen stays so it
    /// can come back by removing it from here.
    static let hidden: Set<AssistantDestination> = [.code]

    /// What the sidebar and its shortcuts offer.
    static var visible: [AssistantDestination] { allCases.filter { !hidden.contains($0) } }
}

/// Only reachable for organization members with the feature flag on — see
/// WorkspaceStore.availableSpaces. The screens behind these land with the Requests
/// port; until then each shows a placeholder.
enum RequestsDestination: String, CaseIterable, Identifiable {
    /// The dashboard: KPIs, attention, projects, releases (web requests/overview).
    case overview
    case messages, requests, projects, releases, teams, git
    // SAP ABAP Trial (A4H): open to every Requests member, i.e. any organization.
    case a4h
    // Every Requests user can create and edit templates (the backend checks sign-in only).
    case requestTemplates
    // Admin only (trm's web nav shows these under its admin section).
    case userManagement, manageTeams, configurations

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: return "Overview"
        case .messages: return "Messages"
        case .requests: return "Requests"
        case .projects: return "Projects"
        case .releases: return "Releases"
        case .teams: return "Teams"
        case .git: return "Git"
        case .a4h: return "SAP Trial"
        case .userManagement: return "User Management"
        case .requestTemplates: return "Request Templates"
        case .manageTeams: return "Manage Teams"
        case .configurations: return "Configurations"
        }
    }

    var icon: String {
        switch self {
        case .overview: return "square.grid.2x2"
        case .messages: return "bubble.left.and.bubble.right"
        case .requests: return "doc.text"
        case .projects: return "folder.badge.gearshape"
        case .releases: return "shippingbox"
        case .teams: return "person.2"
        case .git: return "arrow.triangle.branch"
        case .a4h: return "server.rack"
        case .userManagement: return "person.badge.key"
        case .requestTemplates: return "doc.on.doc"
        case .manageTeams: return "person.3"
        case .configurations: return "gearshape.2"
        }
    }

    /// The `admin-trm` role trm's web nav requires to show this destination
    /// (leftNavbar/index.js); nil means every Requests user sees it.
    var requiredRole: String? {
        switch self {
        case .releases: return "release-manager"
        case .userManagement, .manageTeams, .configurations: return "admin"
        case .overview, .messages, .requests, .projects, .teams, .git, .a4h, .requestTemplates: return nil
        }
    }

    /// Destinations kept off every list for now. Everything that opens a destination
    /// (sidebar, rail, the Mac Go menu, `navigate(to:)`, the restored last destination)
    /// goes through `available(roles:)`, so one listed here is unreachable. Request
    /// Templates is back (as the web's Templates rail item, cai#404): templates set a
    /// project's default steps and its GitHub merge step.
    static let hidden: Set<RequestsDestination> = []

    static func available(roles: [String]) -> [RequestsDestination] {
        allCases.filter { !hidden.contains($0) && ($0.requiredRole.map(roles.contains) ?? true) }
    }
}

/// One fixed row in the sidebar's destination list, from either space.
enum SidebarDestination: Hashable, Identifiable {
    case assistant(AssistantDestination)
    case requests(RequestsDestination)

    var id: String {
        switch self {
        case .assistant(let destination): return "assistant.\(destination.rawValue)"
        case .requests(let destination): return "requests.\(destination.rawValue)"
        }
    }

    var title: String {
        switch self {
        case .assistant(let destination): return destination.title
        case .requests(let destination): return destination.title
        }
    }

    var icon: String {
        switch self {
        case .assistant(let destination): return destination.icon
        case .requests(let destination): return destination.icon
        }
    }

    /// The short label under its icon in the iPad / Mac feature rail.
    var railTitle: String {
        switch self {
        case .assistant(.chats): return "Assistant"
        case .assistant(let destination): return destination.title
        case .requests(.requestTemplates): return "Templates"
        case .requests(.userManagement): return "Users"
        case .requests(.manageTeams): return "Team Admin"
        case .requests(.configurations): return "Config"
        case .requests(let destination): return destination.title
        }
    }

    /// `sidebar.destination.chats`, `sidebar.destination.requests`, …
    var accessibilityIdentifier: String {
        switch self {
        case .assistant(let destination): return "sidebar.destination.\(destination.rawValue)"
        case .requests(let destination): return "sidebar.destination.\(destination.rawValue)"
        }
    }
}

// MARK: - Bottom Bar Tabs

/// One item of the iPhone bottom bar. Spaces switch what the app shows; Notifications is the
/// Requests inbox, shown full screen (cai-ios#508).
enum BottomTab: Hashable, Identifiable {
    case space(AppSpace)
    case notifications

    var id: String {
        switch self {
        case .space(let space): return "space.\(space.rawValue)"
        case .notifications: return "notifications"
        }
    }

    var title: String {
        switch self {
        case .space(let space): return space.title
        case .notifications: return "Notifications"
        }
    }

    var icon: String {
        switch self {
        case .space(let space): return space.icon
        case .notifications: return "bell"
        }
    }

    /// `bottombar.space.requests`, `bottombar.notifications`.
    var accessibilityIdentifier: String { "bottombar.\(id)" }
}

// MARK: - Feature Rail Items

/// One item of the iPad / Mac feature rail (cai-ios#510): a destination, or the Notifications
/// inbox, which is not a destination of its own.
enum RailItem: Hashable, Identifiable {
    case destination(SidebarDestination)
    case notifications
    /// Everything not on the rail itself (Files, Agents, Teams, Git, SAP Trial) and the admin
    /// pages, as one menu (as the web's More).
    case more

    var id: String {
        switch self {
        case .destination(let destination): return destination.id
        case .notifications: return "notifications"
        case .more: return "more"
        }
    }

    var title: String {
        switch self {
        case .destination(let destination): return destination.railTitle
        case .notifications: return "Notifications"
        case .more: return "More"
        }
    }

    var icon: String {
        switch self {
        case .destination(let destination): return destination.icon
        case .notifications: return "bell"
        case .more: return "ellipsis.circle"
        }
    }

    /// `rail.assistant.chats`, `rail.requests.requests`, `rail.notifications`.
    var accessibilityIdentifier: String { "rail.\(id)" }
}

// MARK: - Sidebar Layout
// What the sidebar shows, worked out from the workspace alone so it can be unit
// tested: a personal-only user must get no space switcher and no Requests rows.

struct SidebarLayout: Equatable {
    let showsSpaceSwitcher: Bool
    let spaces: [AppSpace]
    let activeSpace: AppSpace
    let destinations: [SidebarDestination]
    let requestsRoles: [String]

    init(availableSpaces: [AppSpace], activeSpace: AppSpace, requestsRoles: [String] = []) {
        spaces = availableSpaces
        self.requestsRoles = requestsRoles
        showsSpaceSwitcher = availableSpaces.count > 1
        // Never render a space the user can't use, whatever was persisted.
        self.activeSpace = availableSpaces.contains(activeSpace) ? activeSpace : .assistant
        switch self.activeSpace {
        case .assistant: destinations = AssistantDestination.visible.map { .assistant($0) }
        case .requests: destinations = RequestsDestination.available(roles: requestsRoles).map { .requests($0) }
        }
    }

    @MainActor
    init(workspace: WorkspaceStore) {
        self.init(availableSpaces: workspace.availableSpaces, activeSpace: workspace.activeSpace,
                  requestsRoles: workspace.requestsRoles)
    }

    /// The Assistant / Requests bar below the content on iPhone (compact width), like the
    /// ChatGPT and Claude apps. Hidden while the keyboard is up so the chat input keeps its
    /// place above it, and for personal-only users, who have one space (cai-ios#508).
    func showsBottomSpaceBar(isCompactWidth: Bool, keyboardVisible: Bool) -> Bool {
        showsSpaceSwitcher && isCompactWidth && !keyboardVisible
    }

    /// The tabs of the iPhone bottom bar: each space, then Notifications when Requests is
    /// available (its inbox is Requests activity).
    var bottomTabs: [BottomTab] {
        spaces.map { .space($0) } + (spaces.contains(.requests) ? [.notifications] : [])
    }

    /// Whether the iPad / Mac context column has anything to list for `destination`: chat
    /// history for Chats, systems for Code, filters and recents for Requests. Every other
    /// feature (Files, Agents, Messages, Projects, Releases, Teams, Git, Templates, Users,
    /// Team admin, Config) is a full page of its own, so the column is hidden for it.
    static func hasContextList(for destination: SidebarDestination) -> Bool {
        switch destination {
        case .assistant(.chats), .assistant(.code), .requests(.requests): return true
        case .assistant, .requests: return false
        }
    }

    /// Everything the iPad / Mac feature rail lists, in order: the two spaces first —
    /// The rail's own order, as the web's: Assistant, Overview, Requests, Projects, Releases,
    /// Templates, Messages (those this user's roles allow), then Notifications.
    static let railRequests: [RequestsDestination] = [.overview, .requests, .projects, .releases,
                                                      .requestTemplates, .messages]
    /// Under More: the rest, then the admin group.
    static let moreRequests: [RequestsDestination] = [.teams, .git, .a4h]
    static let adminRequests: [RequestsDestination] = [.userManagement, .manageTeams, .configurations]

    /// Not tied to the active space: the rail shows every feature at once.
    var railItems: [RailItem] {
        let assistant = AssistantDestination.visible.map { RailItem.destination(.assistant($0)) }
        guard spaces.contains(.requests) else { return assistant }
        let allowed = RequestsDestination.available(roles: requestsRoles)
        var items: [RailItem] = [.destination(.assistant(.chats))]
        items += Self.railRequests.filter(allowed.contains).map { .destination(.requests($0)) }
        items.append(.notifications)
        items.append(.more)
        return items
    }

    /// What More lists: Files and Agents, then Teams, Git, SAP Trial.
    var moreDestinations: [SidebarDestination] {
        let assistant = AssistantDestination.visible.filter { $0 != .chats }.map { SidebarDestination.assistant($0) }
        guard spaces.contains(.requests) else { return assistant }
        let allowed = RequestsDestination.available(roles: requestsRoles)
        return assistant + Self.moreRequests.filter(allowed.contains).map { .requests($0) }
    }

    /// More's Admin group, for the roles that allow it.
    var adminDestinations: [SidebarDestination] {
        guard spaces.contains(.requests) else { return [] }
        let allowed = RequestsDestination.available(roles: requestsRoles)
        return Self.adminRequests.filter(allowed.contains).map { .requests($0) }
    }
}

// MARK: - Typed Destination State

extension WorkspaceStore {
    /// A hidden destination (Code) that was last open falls back to Chats.
    var assistantDestination: AssistantDestination {
        get {
            let stored = lastDestination(for: .assistant).flatMap(AssistantDestination.init(rawValue:))
            return stored.flatMap { AssistantDestination.hidden.contains($0) ? nil : $0 } ?? .chats
        }
        set { setLastDestination(newValue.rawValue, for: .assistant) }
    }

    /// Falls back to Requests when the stored destination needs a role the user
    /// doesn't have (or no longer has).
    var requestsDestination: RequestsDestination {
        get {
            let stored = lastDestination(for: .requests).flatMap(RequestsDestination.init(rawValue:))
            return stored.flatMap { availableRequestsDestinations.contains($0) ? $0 : nil } ?? .requests
        }
        set { setLastDestination(newValue.rawValue, for: .requests) }
    }

    /// The destination currently on screen, across both spaces.
    var currentDestination: SidebarDestination {
        switch activeSpace {
        case .assistant: return .assistant(assistantDestination)
        case .requests: return .requests(requestsDestination)
        }
    }

    /// Switches to `destination`'s space (if available) and to the destination itself.
    func navigate(to destination: SidebarDestination) {
        switch destination {
        case .assistant(let assistant):
            activeSpace = .assistant
            assistantDestination = assistant
        case .requests(let requests):
            guard isRequestsAvailable, availableRequestsDestinations.contains(requests) else { return }
            activeSpace = .requests
            requestsDestination = requests
        }
    }

    /// One-time move of the pre-spaces `app_mode` setting into the Assistant space's
    /// last destination. A destination already stored wins over the legacy value.
    func migrateLegacyAppMode() {
        guard let legacy = AssistantDestination.migratingLegacyAppMode(defaults: defaults) else { return }
        guard lastDestination(for: .assistant) == nil else { return }
        assistantDestination = legacy
    }
}
