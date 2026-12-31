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
