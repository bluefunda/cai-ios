import Foundation

// MARK: - Plan display
// One place for how a plan is labeled and which calls to action it gets, as on the web
// (utilities/planDisplay.js). Plans: free -> pro (bought in a store; `premium` is the old
// name) -> org (granted by organization membership) -> enterprise. The server can add plans
// before the app knows them, so an unknown plan is shown by its capitalized name: never as
// "Free", and never with an upgrade prompt.

enum PlanDisplay {
    private static let storePlans: Set<String> = ["pro", "premium"]

    private static func normalize(_ plan: String?) -> String {
        (plan ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func isFreePlan(_ plan: String?) -> Bool {
        let value = normalize(plan)
        return value.isEmpty || value == "free"
    }

    static func isStorePlan(_ plan: String?) -> Bool { storePlans.contains(normalize(plan)) }

    /// True when access comes from the organization rather than a purchase: the subscription
    /// check says `source: "org"`, or the plan is org, enterprise or one the app doesn't know.
    static func isOrgProvided(plan: String?, source: String? = nil) -> Bool {
        normalize(source) == "org" || (!isFreePlan(plan) && !isStorePlan(plan))
    }

    /// Whether to offer "Upgrade to Pro": never when the organization provides the plan.
    static func showsUpgrade(plan: String?, source: String? = nil) -> Bool {
        !isOrgProvided(plan: plan, source: source)
    }

    /// "Free", "Pro", "Org", "Org · TRM" (withPlan) or just the organization's name for the org
    /// plan; an unknown plan is its capitalized name.
    static func label(_ plan: String?, organization: String? = nil, withPlan: Bool = false) -> String {
        let value = normalize(plan)
        if value.isEmpty || value == "free" { return "Free" }
        if storePlans.contains(value) { return "Pro" }
        if value == "org" {
            guard let organization, !organization.isEmpty else { return "Org" }
            return withPlan ? "Org · \(organization)" : organization
        }
        return value.prefix(1).uppercased() + value.dropFirst()
    }

    /// "You're on TRM's plan", or the organization's plan without a name.
    static func orgPlanTitle(_ organization: String?) -> String {
        guard let organization, !organization.isEmpty else { return "You're on your organization's plan" }
        return "You're on \(organization)'s plan"
    }

    /// Whether the user pays for Pro themselves (Stripe or the App Store): a store block is
    /// active and its plan (or, when it names none, the top-level plan) is a paid personal
    /// plan. A store record on the Free plan is not a subscription.
    static func hasStoreSubscription(_ subscription: SubscriptionDTO) -> Bool {
        func paid(_ blockPlan: String?) -> Bool {
            isStorePlan((blockPlan?.isEmpty == false ? blockPlan : nil) ?? subscription.plan)
        }
        if let stripe = subscription.stripe, stripe.hasSubscription, paid(stripe.plan) { return true }
        if let apple = subscription.apple, apple.registered, paid(apple.plan) { return true }
        return false
    }
}
