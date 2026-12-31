import XCTest
@testable import CAI

final class PlanDisplayTests: XCTestCase {
    func testLabels() {
        XCTAssertEqual(PlanDisplay.label(nil), "Free")
        XCTAssertEqual(PlanDisplay.label("premium"), "Pro")
        XCTAssertEqual(PlanDisplay.label("org"), "Org")
        XCTAssertEqual(PlanDisplay.label("org", organization: "TRM"), "TRM")
        XCTAssertEqual(PlanDisplay.label("org", organization: "TRM", withPlan: true), "Org · TRM")
        XCTAssertEqual(PlanDisplay.label("enterprise"), "Enterprise")
        XCTAssertEqual(RateLimitView.planText("org", organization: "TRM"), "Org · TRM")
        XCTAssertEqual(RateLimitView.planText("free", organization: "TRM"), "Free")
    }

    func testOrgPlansNeverOfferUpgrade() {
        XCTAssertTrue(PlanDisplay.showsUpgrade(plan: "free"))
        XCTAssertTrue(PlanDisplay.showsUpgrade(plan: "pro"))
        XCTAssertFalse(PlanDisplay.showsUpgrade(plan: "org"))
        XCTAssertFalse(PlanDisplay.showsUpgrade(plan: "pro", source: "org"))
        XCTAssertFalse(PlanDisplay.showsUpgrade(plan: "brand-new-plan"))
        XCTAssertEqual(PlanDisplay.orgPlanTitle("TRM"), "You're on TRM's plan")
        XCTAssertEqual(PlanDisplay.orgPlanTitle(nil), "You're on your organization's plan")
    }

    func testSubscriptionDecodesOrgNameAndStoreOwnership() throws {
        let json = #"{"plan":"org","source":"org","is_pro":true,"org_name":"TRM","#
            + #""stripe":{"has_subscription":false,"plan":""},"apple":{"registered":true,"plan":"pro","status":"active"}}"#
        let dto = try JSONDecoder().decode(SubscriptionDTO.self, from: Data(json.utf8))
        XCTAssertEqual(dto.orgName, "TRM")
        XCTAssertTrue(PlanDisplay.hasStoreSubscription(dto), "they also pay for Pro in the App Store")
        let bare = try JSONDecoder().decode(SubscriptionDTO.self, from: Data(#"{"plan":"org","source":"org","is_pro":true}"#.utf8))
        XCTAssertNil(bare.stripe)
        XCTAssertFalse(PlanDisplay.hasStoreSubscription(bare))
        let freeRecord = SubscriptionDTO(plan: "free", source: "", isPro: false,
                                         stripe: SubscriptionStripeDTO(hasSubscription: true, plan: "free"))
        XCTAssertFalse(PlanDisplay.hasStoreSubscription(freeRecord), "a store record on Free is not a subscription")
    }

    @MainActor
    func testIAPManagerAppliesTheOrgPlan() {
        let manager = IAPManager()
        manager.apply(SubscriptionDTO(plan: "org", source: "org", isPro: true, orgName: "TRM"))
        XCTAssertTrue(manager.isOrgPlan)
        XCTAssertEqual(manager.orgName, "TRM")
        XCTAssertFalse(manager.ownsStoreSubscription)
    }
}

final class OrgPlanTests: XCTestCase {
    private func plan(_ json: String) throws -> OrgPlan {
        try JSONDecoder().decode(OrgPlan.self, from: Data(json.utf8))
    }

    func testAdminIsFirstAndCountsAsASeat() throws {
        let plan = try plan(#"{"seats":3,"admin_email":"Boss@Co.com","members":["a@co.com",{"email":"boss@co.com"}],"swaps_left":2}"#)
        XCTAssertEqual(plan.memberEmails, ["boss@co.com", "a@co.com"])
        XCTAssertTrue(plan.isAdmin("BOSS@co.com"))
        XCTAssertEqual(plan.seatsUsedText, "2 of 3 seats used")
        XCTAssertEqual(plan.seatsLabel, "3 (1 available)")
        XCTAssertFalse(plan.isFull)
        XCTAssertEqual(plan.swapsLeft, 2)
        let unlisted = try self.plan(#"{"seats":1,"admin_email":"boss@co.com","members":[]}"#)
        XCTAssertEqual(unlisted.memberEmails, ["boss@co.com"])
        XCTAssertTrue(unlisted.isFull)
        XCTAssertEqual(unlisted.seatsUsedText, "1 of 1 seat used")
    }

    func testEmailProblems() {
        XCTAssertEqual(OrgMemberEmail.problem("", existing: []), "Enter the email address, like name@company.com")
        XCTAssertEqual(OrgMemberEmail.problem("a@b.com, c@d.com", existing: []),
                       "Remove the comma or semicolon. Use one email like name@company.com.")
        XCTAssertEqual(OrgMemberEmail.problem("abc", existing: []), "Missing the @. Use one email like name@company.com.")
        XCTAssertEqual(OrgMemberEmail.problem("A@co.com", existing: ["a@co.com"]), "That person is already a member")
        XCTAssertNil(OrgMemberEmail.problem("new@co.com", existing: ["a@co.com"]))
    }

    func testFormatDate() {
        XCTAssertEqual(OrgPlan.formatDate("2026-12-31T00:00:00Z"), "Dec 31, 2026")
        XCTAssertEqual(OrgPlan.formatDate(nil), "-")
    }

    @MainActor
    func testRemovingTheAdminDoesNothingAndForbiddenIsShown() async {
        final class Service: OrgPlanServicing {
            var removed: [String] = []
            var failPlan = false
            func plan() async throws -> OrgPlan {
                if failPlan { throw APIError.serverError(403, "HTTP 403") }
                return OrgPlan(seats: 2, adminEmail: "boss@co.com", listedMembers: ["a@co.com"])
            }
            func addMember(_ email: String) async throws -> OrgPlan { throw APIError.serverError(409, "HTTP 409") }
            func removeMember(_ email: String) async throws -> OrgPlan {
                removed.append(email)
                return OrgPlan(seats: 2, adminEmail: "boss@co.com")
            }
        }
        let service = Service()
        let model = OrgPlanViewModel(service: service)
        await model.load()
        await model.remove("boss@co.com")
        XCTAssertTrue(service.removed.isEmpty)
        let addError = await model.add("new@co.com")
        XCTAssertEqual(addError, "All seats are used.")
        model.role = .admin
        XCTAssertEqual(model.shownMembers, ["boss@co.com"])
        service.failPlan = true
        await model.load()
        XCTAssertTrue(model.isForbidden)
    }
}

final class UsageLimitsTests: XCTestCase {
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()
    private let locale = Locale(identifier: "en_US")

    private func info(hourly: Int, weekly: Int, hourlyReset: Date? = nil, weeklyReset: Date? = nil) -> RateLimitInfo {
        RateLimitInfo(planName: "free", hourlyUsed: hourly, hourlyLimit: 100, weeklyUsed: weekly, weeklyLimit: 100,
                      isBlocked: false, blockReason: nil, resetLabel: "", hourlyResetLabel: "",
                      hourlyResetsAt: hourlyReset, weeklyResetsAt: weeklyReset)
    }

    func testWarningLevels() {
        XCTAssertNil(UsageLimits.warning(info(hourly: 70, weekly: 10)))
        XCTAssertEqual(UsageLimits.warning(info(hourly: 76, weekly: 10))?.level, 75)
        let both = UsageLimits.warning(info(hourly: 80, weekly: 91))
        XCTAssertEqual(both?.kind, .weekly)
        XCTAssertEqual(both?.level, 90)
        XCTAssertNil(UsageLimits.warning(info(hourly: 100, weekly: 10)), "at 100% the limit notice shows instead")
        XCTAssertEqual(UsageLimits.notice(from: info(hourly: 100, weekly: 10))?.window, .session)
    }

    func testTexts() {
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 12))!
        let reset = calendar.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 18, minute: 40))!
        let warning = UsageWarning(kind: .session, percent: 90.6, resetAt: reset, level: 90)
        XCTAssertEqual(UsageLimits.warningText(warning, now: now, calendar: calendar, locale: locale),
                       "You've used 90% of this session · resets at 6:40\u{202F}PM")
        let notice = UsageLimits.notice(period: "hourly", resetInSeconds: 24_000, now: now)
        XCTAssertEqual(UsageLimits.limitText(notice, now: now, calendar: calendar, locale: locale),
                       "You've reached your session limit — resets at 6:40\u{202F}PM.")
        let org = UsageLimits.notice(period: "org_weekly", resetInSeconds: 0, now: now)
        XCTAssertTrue(UsageLimits.limitText(org, now: now).hasPrefix("Your organization has reached its weekly limit"))
        XCTAssertEqual(UsageLimits.notice(period: "rpm", resetInSeconds: 0, message: "Slow down").kind, .throttle)
    }

    func testUpgradeOnlyForFreeAndNeverForOrg() {
        let limit = UsageLimits.notice(period: "weekly", resetInSeconds: 60)
        XCTAssertTrue(UsageLimits.canUpgrade(limit, planName: "free"))
        XCTAssertFalse(UsageLimits.canUpgrade(limit, planName: "pro"))
        XCTAssertFalse(UsageLimits.canUpgrade(limit, planName: "org"))
        XCTAssertFalse(UsageLimits.canUpgrade(UsageLimits.notice(period: "org_weekly", resetInSeconds: 60), planName: "free"))
    }

    func testDismissalHoldsUntilTheNextLevelOrReset() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "usage-tests-\(UUID().uuidString)"))
        let reset = Date().addingTimeInterval(3600)
        let at75 = UsageWarning(kind: .weekly, percent: 80, resetAt: reset, level: 75)
        UsageLimits.dismiss(at75, userId: "u", defaults: defaults)
        XCTAssertTrue(UsageLimits.isDismissed(at75, userId: "u", defaults: defaults))
        let shifted = UsageWarning(kind: .weekly, percent: 81, resetAt: reset.addingTimeInterval(30), level: 75)
        XCTAssertTrue(UsageLimits.isDismissed(shifted, userId: "u", defaults: defaults))
        XCTAssertFalse(UsageLimits.isDismissed(UsageWarning(kind: .weekly, percent: 91, resetAt: reset, level: 90),
                                               userId: "u", defaults: defaults))
        XCTAssertFalse(UsageLimits.isDismissed(UsageWarning(kind: .weekly, percent: 80, resetAt: reset.addingTimeInterval(86400),
                                                            level: 75), userId: "u", defaults: defaults))
    }
}
