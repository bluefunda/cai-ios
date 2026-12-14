import SwiftUI
import XCTest
@testable import CAI

// MARK: - Requests Drawer Intro Tests
// The iPhone drawer opens by itself on the first switch to Requests: once per signed-in user,
// counted as shown the moment it opens, and a quick close leaves a dot on ☰ until the user
// opens the drawer themselves.

@MainActor
final class RequestsDrawerIntroTests: XCTestCase {
    private nonisolated static let suiteName = "RequestsDrawerIntroTests"
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: Self.suiteName)
        defaults.removePersistentDomain(forName: Self.suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: Self.suiteName)
        defaults = nil
        super.tearDown()
    }

    private func makeIntro(user: String? = "u-1") -> RequestsDrawerIntro {
        let intro = RequestsDrawerIntro(defaults: defaults)
        intro.setUser(user)
        return intro
    }

    // MARK: Auto-open

    func testAutoOpensOnceForNewUser() {
        let intro = makeIntro()
        XCTAssertTrue(intro.shouldAutoOpen)
        intro.recordAutoOpened()
        XCTAssertTrue(intro.isAutoOpened)
        XCTAssertFalse(intro.shouldAutoOpen)
        // Survives a relaunch.
        XCTAssertFalse(makeIntro().shouldAutoOpen)
    }

    func testNeverAutoOpensWithoutUser() {
        let intro = makeIntro(user: nil)
        XCTAssertFalse(intro.shouldAutoOpen)
        intro.recordAutoOpened()
        XCTAssertFalse(intro.isAutoOpened)
    }

    func testShownIsPerUser() {
        makeIntro(user: "u-1").recordAutoOpened()
        XCTAssertTrue(makeIntro(user: "u-2").shouldAutoOpen)
        let intro = makeIntro(user: "u-1")
        intro.setUser("u-2")
        XCTAssertTrue(intro.shouldAutoOpen)
    }

    func testAutoOpenIfNeededOpensDrawerAndMarksShown() {
        let intro = makeIntro()
        var isOpen = false
        let binding = Binding(get: { isOpen }, set: { isOpen = $0 })
        intro.autoOpenIfNeeded(binding)
        XCTAssertTrue(isOpen)
        XCTAssertTrue(intro.isAutoOpened)

        // The next switch to Requests leaves the drawer closed.
        isOpen = false
        intro.drawerChanged(isOpen: false, inRequests: true)
        intro.autoOpenIfNeeded(binding)
        XCTAssertFalse(isOpen)
    }

    // MARK: Closing and the dot

    func testImmediateCloseStillCountsAsShown() {
        let intro = makeIntro()
        let opened = Date()
        intro.recordAutoOpened(at: opened)
        intro.recordDrawerClosed(at: opened)
        XCTAssertFalse(intro.shouldAutoOpen)
        XCTAssertFalse(intro.isAutoOpened)
    }

    func testQuickCloseShowsDot() {
        let intro = makeIntro()
        let opened = Date()
        intro.recordAutoOpened(at: opened)
        intro.recordDrawerClosed(at: opened.addingTimeInterval(1.5))
        XCTAssertTrue(intro.showsDot)
        // Persisted for this user only.
        XCTAssertTrue(makeIntro(user: "u-1").showsDot)
        XCTAssertFalse(makeIntro(user: "u-2").showsDot)
    }

    func testSlowCloseShowsNoDot() {
        let intro = makeIntro()
        let opened = Date()
        intro.recordAutoOpened(at: opened)
        intro.recordDrawerClosed(at: opened.addingTimeInterval(RequestsDrawerIntro.quickCloseInterval + 1))
        XCTAssertFalse(intro.showsDot)
    }

    func testUserOpenInRequestsClearsDotForGood() {
        let intro = makeIntro()
        let opened = Date()
        intro.recordAutoOpened(at: opened)
        intro.recordDrawerClosed(at: opened.addingTimeInterval(0.5))

        // Opening it from the Assistant space doesn't count.
        intro.drawerChanged(isOpen: true, inRequests: false)
        XCTAssertTrue(intro.showsDot)

        intro.drawerChanged(isOpen: true, inRequests: true)
        XCTAssertFalse(intro.showsDot)
        // A later quick close of a drawer the user opened brings nothing back.
        intro.drawerChanged(isOpen: false, inRequests: true)
        XCTAssertFalse(intro.showsDot)
        XCTAssertFalse(makeIntro().showsDot)
        XCTAssertFalse(makeIntro().shouldAutoOpen)
    }

    func testAutoOpenItselfDoesNotClearDot() {
        defaults.set(true, forKey: RequestsDrawerIntro.dotPrefix + "u-1")
        let intro = makeIntro()
        intro.recordAutoOpened()
        intro.drawerChanged(isOpen: true, inRequests: true)
        XCTAssertTrue(intro.showsDot)
    }

    // MARK: Hint

    func testHintNamesOnlyAvailableFeatures() {
        let member = RequestsDestination.available(roles: [])
        XCTAssertEqual(RequestsDrawerIntro.hint(for: member),
                       "Everything in Requests is here: projects, templates, teams and more. Tap ☰ anytime.")
        let manager = RequestsDestination.available(roles: ["release-manager"])
        XCTAssertEqual(RequestsDrawerIntro.hint(for: manager),
                       "Everything in Requests is here: projects, templates, releases and more. Tap ☰ anytime.")
        XCTAssertEqual(RequestsDrawerIntro.hint(for: []), "Everything in Requests is here. Tap ☰ anytime.")
    }
}
