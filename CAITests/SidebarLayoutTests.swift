import XCTest
@testable import CAI

// MARK: - Sidebar Layout Tests
// Snapshot-style checks of what the sidebar renders (SidebarView draws straight from
// SidebarLayout). The key promise: a personal-only user — no `trm` org, or the
// feature flag off — sees no space switcher and no Requests UI at all
// (docs/BLUEREQUESTS_INTEGRATION.md P2, P11).

@MainActor
final class SidebarLayoutTests: XCTestCase {
    private nonisolated static let suiteName = "SidebarLayoutTests"
    private var defaults: UserDefaults { UserDefaults(suiteName: Self.suiteName)! }

    override func setUp() {
        super.setUp()
        UserDefaults(suiteName: Self.suiteName)?.removePersistentDomain(forName: Self.suiteName)
    }

    override func tearDown() {
        UserDefaults(suiteName: Self.suiteName)?.removePersistentDomain(forName: Self.suiteName)
        super.tearDown()
    }

    private func makeStore(flag: Bool, organizations: [String],
                           requestsRoles: [String] = []) -> WorkspaceStore {
        let store = WorkspaceStore(defaults: defaults, isRequestsFeatureEnabled: { flag }, isRequestsFixturesEnabled: { false })
        store.update(organizations: organizations)
        store.update(requestsRoles: requestsRoles)
        return store
    }

    // Code is hidden for now.
    private let assistantRows: [SidebarDestination] = [
        .assistant(.chats), .assistant(.files), .assistant(.agents)
    ]

    func test_personalOnlyUser_noSwitcherNoRequests() {
        for (flag, orgs) in [(false, [String]()), (true, []), (false, ["acme"]), (false, ["trm"])] {
            let store = makeStore(flag: flag, organizations: orgs)
            // Even a persisted Requests choice must not leak through.
            store.activeSpace = .requests
            let layout = SidebarLayout(workspace: store)

            XCTAssertFalse(layout.showsSpaceSwitcher, "flag=\(flag) orgs=\(orgs)")
            XCTAssertEqual(layout.spaces, [.assistant])
            XCTAssertEqual(layout.activeSpace, .assistant)
            XCTAssertEqual(layout.destinations, assistantRows)
            XCTAssertFalse(layout.destinations.contains { if case .requests = $0 { return true }; return false })
        }
    }

    func test_personalOnlyUser_cannotNavigateIntoRequests() {
        let store = makeStore(flag: false, organizations: ["trm"])
        store.navigate(to: .requests(.releases))
        XCTAssertEqual(store.currentDestination, .assistant(.chats))
    }

    func test_entitledUser_seesSwitcherAndRequestsDestinations() {
        let store = makeStore(flag: true, organizations: ["trm"])
        XCTAssertTrue(SidebarLayout(workspace: store).showsSpaceSwitcher)
        XCTAssertEqual(SidebarLayout(workspace: store).destinations, assistantRows)

        store.navigate(to: .requests(.projects))
        let layout = SidebarLayout(workspace: store)
        XCTAssertEqual(layout.activeSpace, .requests)
        // No `release-manager` or `admin` role: everything but Releases and the admin pages;
        // SAP Trial and Request Templates are for everyone.
        XCTAssertEqual(layout.destinations, [.requests(.overview), .requests(.messages), .requests(.requests),
                                             .requests(.projects),
                                             .requests(.teams), .requests(.git), .requests(.a4h),
                                             .requests(.requestTemplates)])
        XCTAssertEqual(store.currentDestination, .requests(.projects))
    }

    func test_bottomSpaceBar_iPhoneOnly_notWithKeyboard_notForPersonalOnly() {
        let member = SidebarLayout(workspace: makeStore(flag: true, organizations: ["acme"]))
        XCTAssertTrue(member.showsBottomSpaceBar(isCompactWidth: true, keyboardVisible: false))
        XCTAssertFalse(member.showsBottomSpaceBar(isCompactWidth: true, keyboardVisible: true),
                       "the chat input sits directly above the keyboard")
        XCTAssertFalse(member.showsBottomSpaceBar(isCompactWidth: false, keyboardVisible: false),
                       "iPad and Mac keep the sidebar switcher")

        let personal = SidebarLayout(workspace: makeStore(flag: true, organizations: []))
        XCTAssertFalse(personal.showsBottomSpaceBar(isCompactWidth: true, keyboardVisible: false),
                       "one space: nothing to switch")
    }

    func test_contextList_onlyForChatsCodeAndRequests() {
        XCTAssertTrue(SidebarLayout.hasContextList(for: .assistant(.chats)))
        XCTAssertTrue(SidebarLayout.hasContextList(for: .assistant(.code)))
        XCTAssertTrue(SidebarLayout.hasContextList(for: .requests(.requests)))
        XCTAssertFalse(SidebarLayout.hasContextList(for: .assistant(.files)))
        XCTAssertFalse(SidebarLayout.hasContextList(for: .assistant(.agents)))
        for destination in RequestsDestination.allCases where destination != .requests {
            XCTAssertFalse(SidebarLayout.hasContextList(for: .requests(destination)), "\(destination)")
        }
    }

    func test_rail_listsEveryFeature_forAnOrganizationMember() {
        let member = SidebarLayout(workspace: makeStore(flag: true, organizations: ["acme"]))
        // No release-manager or admin role: Releases and the admin pages are left out.
        // Requests comes second, right after Assistant, as on the web.
        // As the web's rail: Assistant, Overview, Requests, Projects, (Releases,) Templates,
        // Messages; the rest under More.
        XCTAssertEqual(member.railItems, [
            .destination(.assistant(.chats)), .destination(.requests(.overview)),
            .destination(.requests(.requests)), .destination(.requests(.projects)),
            .destination(.requests(.requestTemplates)), .destination(.requests(.messages)),
            .notifications, .more
        ])
        XCTAssertEqual(member.moreDestinations, [
            .assistant(.files), .assistant(.agents), .requests(.teams), .requests(.git), .requests(.a4h)
        ])
        XCTAssertTrue(member.adminDestinations.isEmpty)
        let admin = SidebarLayout(workspace: makeStore(flag: true, organizations: ["acme"],
                                                       requestsRoles: ["admin", "release-manager"]))
        XCTAssertTrue(admin.railItems.contains(.destination(.requests(.releases))))
        XCTAssertEqual(admin.adminDestinations, [.requests(.userManagement), .requests(.manageTeams),
                                                 .requests(.configurations)])
    }

    /// Request Templates is back for every Requests member (the web's Templates rail item):
    /// listed, reachable by navigation, and restored as the last destination.
    func test_requestTemplates_isOpenToEveryMember() {
        XCTAssertTrue(RequestsDestination.available(roles: []).contains(.requestTemplates))
        let store = makeStore(flag: true, organizations: ["trm"], requestsRoles: [])
        let layout = SidebarLayout(workspace: store)
        XCTAssertTrue(layout.railItems.contains(.destination(.requests(.requestTemplates))))

        store.navigate(to: .requests(.requestTemplates))
        XCTAssertEqual(store.currentDestination, .requests(.requestTemplates))

        store.setLastDestination(RequestsDestination.requestTemplates.rawValue, for: .requests)
        XCTAssertEqual(store.requestsDestination, .requestTemplates)
    }

    func test_rail_followsRoles_andIsAssistantOnlyForPersonalAccounts() {
        let admin = SidebarLayout(workspace: makeStore(flag: true, organizations: ["trm"],
                                                       requestsRoles: ["admin", "release-manager"]))
        XCTAssertTrue(admin.railItems.contains(.destination(.requests(.releases))))
        XCTAssertTrue(admin.adminDestinations.contains(.requests(.configurations)), "admin pages are under More")

        let personal = SidebarLayout(workspace: makeStore(flag: true, organizations: []))
        XCTAssertEqual(personal.railItems, [.destination(.assistant(.chats)), .destination(.assistant(.files)),
                                            .destination(.assistant(.agents))],
                       "no Requests: no Notifications and no Requests features")
        XCTAssertFalse(personal.railItems.contains(.notifications))

        let flagOff = SidebarLayout(workspace: makeStore(flag: false, organizations: ["trm"]))
        XCTAssertFalse(flagOff.railItems.contains(.notifications))
    }

    func test_railItems_haveShortTitlesIconsAndStableIdentifiers() {
        XCTAssertEqual(RailItem.destination(.assistant(.chats)).title, "Assistant")
        XCTAssertEqual(RailItem.destination(.requests(.requestTemplates)).title, "Templates")
        XCTAssertEqual(RailItem.notifications.icon, "bell")
        XCTAssertEqual(RailItem.destination(.requests(.requests)).accessibilityIdentifier,
                       "rail.requests.requests", "the screenshot UI test taps this on iPad")
        XCTAssertEqual(RailItem.notifications.accessibilityIdentifier, "rail.notifications")
        let all = SidebarLayout(workspace: makeStore(flag: true, organizations: ["trm"],
                                                     requestsRoles: ["admin", "release-manager"])).railItems
        XCTAssertEqual(Set(all.map(\.id)).count, all.count, "ids are unique")
    }

    func test_spacesHaveBottomBarIcons() {
        XCTAssertEqual(AppSpace.allCases.map(\.icon), ["sparkles", "doc.text"])
    }

    func test_sapTrial_forAnyOrganizationMember_neverForPersonalOnly() {
        // Same entitlement as the Requests space: any organization, not just `trm`.
        for orgs in [["trm"], ["acme"]] {
            let store = makeStore(flag: true, organizations: orgs)
            store.navigate(to: .requests(.a4h))
            XCTAssertEqual(store.currentDestination, .requests(.a4h), "\(orgs) member")
        }
        for (flag, orgs) in [(false, ["trm"]), (true, [String]())] {
            let store = makeStore(flag: flag, organizations: orgs)
            store.navigate(to: .requests(.a4h))
            XCTAssertEqual(store.currentDestination, .assistant(.chats), "flag \(flag), orgs \(orgs)")
            XCTAssertFalse(SidebarLayout(workspace: store).destinations.contains(.requests(.a4h)))
        }
    }

    func test_releases_onlyForReleaseManagers() {
        let member = makeStore(flag: true, organizations: ["trm"])
        member.navigate(to: .requests(.releases))
        XCTAssertNotEqual(member.currentDestination, .requests(.releases))

        let manager = makeStore(flag: true, organizations: ["trm"], requestsRoles: ["release-manager"])
        manager.navigate(to: .requests(.releases))
        XCTAssertEqual(manager.currentDestination, .requests(.releases))
        XCTAssertFalse(SidebarLayout(workspace: manager).destinations.contains(.requests(.configurations)))

        // Admins get the admin destinations; both roles get everything that isn't hidden.
        let admin = makeStore(flag: true, organizations: ["trm"], requestsRoles: ["admin", "release-manager"])
        admin.navigate(to: .requests(.configurations))
        XCTAssertEqual(admin.currentDestination, .requests(.configurations))
        XCTAssertEqual(SidebarLayout(workspace: admin).destinations,
                       RequestsDestination.allCases.filter { !RequestsDestination.hidden.contains($0) }.map { .requests($0) })

        // Losing the role drops the remembered destination back to Requests.
        manager.update(requestsRoles: [])
        XCTAssertEqual(manager.currentDestination, .requests(.requests))
    }

    func test_eachSpaceRemembersItsLastDestination() {
        let store = makeStore(flag: true, organizations: ["trm"])
        store.navigate(to: .assistant(.files))
        store.navigate(to: .requests(.teams))

        store.activeSpace = .assistant
        XCTAssertEqual(store.currentDestination, .assistant(.files))
        store.activeSpace = .requests
        XCTAssertEqual(store.currentDestination, .requests(.teams))
    }

    func test_defaultDestinations() {
        let store = makeStore(flag: true, organizations: ["trm"])
        XCTAssertEqual(store.assistantDestination, .chats)
        XCTAssertEqual(store.requestsDestination, .requests)
    }

    // MARK: - app_mode migration

    // Code is hidden for now, so a user who left the app in Code comes back to Chats.
    func test_legacyCodeMode_landsOnChatsWhileCodeIsHidden() {
        defaults.set("code", forKey: AssistantDestination.legacyAppModeKey)
        let store = WorkspaceStore(defaults: defaults, isRequestsFeatureEnabled: { false }, isRequestsFixturesEnabled: { false })
        XCTAssertEqual(store.assistantDestination, .chats)
        XCTAssertNil(defaults.string(forKey: AssistantDestination.legacyAppModeKey))
    }

    func test_storedCodeDestination_fallsBackToChats() {
        defaults.set("code", forKey: WorkspaceStore.lastDestinationKey(for: .assistant))
        let store = WorkspaceStore(defaults: defaults, isRequestsFeatureEnabled: { false }, isRequestsFixturesEnabled: { false })
        XCTAssertEqual(store.currentDestination, .assistant(.chats))
    }

    func test_legacyChatMode_migratesToChats() {
        defaults.set("chat", forKey: AssistantDestination.legacyAppModeKey)
        let store = WorkspaceStore(defaults: defaults, isRequestsFeatureEnabled: { false }, isRequestsFixturesEnabled: { false })
        XCTAssertEqual(store.assistantDestination, .chats)
        XCTAssertNil(defaults.string(forKey: AssistantDestination.legacyAppModeKey))
    }

    func test_storedDestination_winsOverLegacyMode() {
        defaults.set("agents", forKey: WorkspaceStore.lastDestinationKey(for: .assistant))
        defaults.set("code", forKey: AssistantDestination.legacyAppModeKey)
        let store = WorkspaceStore(defaults: defaults, isRequestsFeatureEnabled: { false }, isRequestsFixturesEnabled: { false })
        XCTAssertEqual(store.assistantDestination, .agents)
    }

    // MARK: - Shortcuts

    func test_commandDigitShortcuts_followDestinationOrder() {
        XCTAssertEqual(AssistantDestination.visible, [.chats, .files, .agents])
        XCTAssertEqual(ShellKeyboardShortcuts.key(forIndex: 0), "1")
        XCTAssertEqual(ShellKeyboardShortcuts.key(forIndex: 3), "4")
        XCTAssertEqual(ShellKeyboardShortcuts.key(forIndex: 8), "9")
    }
}

#if !targetEnvironment(macCatalyst)
// MARK: - Tap Outside Hides the Keyboard

@MainActor
final class KeyboardDismissTapTests: XCTestCase {
    func testTapOnATextInputKeepsTheKeyboard() {
        XCTAssertFalse(KeyboardDismissTap.shouldDismiss(forTapOn: UITextField(), at: .zero))
        let editable = UITextView()
        XCTAssertFalse(KeyboardDismissTap.shouldDismiss(forTapOn: editable, at: .zero))
        let inside = UIView()
        editable.addSubview(inside)
        XCTAssertFalse(KeyboardDismissTap.shouldDismiss(forTapOn: inside, at: .zero), "something inside the input")
    }

    func testTapElsewhereHidesTheKeyboard() {
        XCTAssertTrue(KeyboardDismissTap.shouldDismiss(forTapOn: UIView(), at: .zero))
        XCTAssertTrue(KeyboardDismissTap.shouldDismiss(forTapOn: nil, at: .zero))
        XCTAssertTrue(KeyboardDismissTap.shouldDismiss(forTapOn: UIButton(), at: .zero), "the button still gets the tap too")
        let messageText = UITextView()
        messageText.isEditable = false
        XCTAssertTrue(KeyboardDismissTap.shouldDismiss(forTapOn: messageText, at: .zero),
                      "selectable message text isn't an input")
    }

    func testTapInAMarkedInputFrameKeepsTheKeyboard() {
        let composer = CGRect(x: 0, y: 500, width: 300, height: 44)
        XCTAssertFalse(KeyboardDismissTap.shouldDismiss(forTapOn: UIView(), at: CGPoint(x: 280, y: 520),
                                                        excluding: [composer]), "the field's padding")
        XCTAssertTrue(KeyboardDismissTap.shouldDismiss(forTapOn: UIView(), at: CGPoint(x: 280, y: 300),
                                                       excluding: [composer]))
    }
}
#endif
