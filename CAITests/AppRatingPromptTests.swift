import XCTest
@testable import CAI

@MainActor
final class AppRatingPromptTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "AppRatingPromptTests"
    private var clock = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    private func prompt(version: String = "2.40.0") -> AppRatingPrompt {
        AppRatingPrompt(defaults: defaults, appVersion: version, now: { [unowned self] in clock })
    }

    private func days(_ count: Int) { clock += TimeInterval(count * 86_400) }

    /// Finishes `count` answers; true if any of them asked.
    private func finish(_ count: Int, on prompt: AppRatingPrompt) -> Bool {
        (0..<count).map { _ in prompt.answerFinished() }.contains(true)
    }

    func testNotBeforeEnoughAnswers() {
        let prompt = prompt()
        days(10)
        XCTAssertFalse(finish(AppRatingPrompt.answersBeforeAsking - 1, on: prompt))
        XCTAssertTrue(prompt.answerFinished())
    }

    func testNotInTheFirstDays() {
        let prompt = prompt()
        XCTAssertFalse(finish(10, on: prompt), "a new user isn't asked on day one")
        days(AppRatingPrompt.daysBeforeAsking)
        XCTAssertTrue(prompt.answerFinished())
    }

    func testOncePerVersion() {
        let prompt = prompt()
        days(10)
        XCTAssertTrue(finish(5, on: prompt))
        days(AppRatingPrompt.daysBetweenAsks + 1)
        XCTAssertFalse(finish(20, on: prompt), "same version: not again")
    }

    func testNewVersionWaitsForTheGap() {
        let first = prompt(version: "2.40.0")
        days(10)
        XCTAssertTrue(finish(5, on: first))
        let next = prompt(version: "2.41.0")
        days(30)
        XCTAssertFalse(next.answerFinished(), "too soon after the last ask")
        days(AppRatingPrompt.daysBetweenAsks)
        XCTAssertTrue(next.answerFinished())
    }

    func testReviewLinkPointsAtTheAppStoreReviewPage() {
        XCTAssertEqual(AppRatingPrompt.writeReviewURL.absoluteString,
                       "https://apps.apple.com/app/id6772776579?action=write-review")
    }
}
