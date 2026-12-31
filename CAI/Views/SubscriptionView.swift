import SwiftUI
import StoreKit

/// Modal presentation of the subscription screen (used from ContentView's sheet) — wraps
/// `SubscriptionContent` in its own NavigationStack plus a "Done" button to dismiss.
struct SubscriptionView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            SubscriptionContent()
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Done") { dismiss() }
                            .bfPointerHover()
                    }
                }
        }
    }
}

/// The actual subscription content, with no dismiss chrome or NavigationStack of its own —
/// also embedded directly inside SettingsView's Subscription detail pane (which already
/// provides its own NavigationStack/back button via the split view), matching cai-android's
/// flat Settings -> Subscription navigation instead of pushing through an extra screen.
struct SubscriptionContent: View {
    @EnvironmentObject var iapManager: IAPManager
    @EnvironmentObject var authManager: AuthManager
    @Environment(\.openURL) private var openURL

    @State private var selectedProductID: String = "com.bluefunda.ai.pro.yearly"

    private var selectedProduct: Product? {
        iapManager.products.first { $0.id == selectedProductID }
    }
    private var yearlyProduct: Product? { iapManager.products.first { $0.id.contains("yearly") } }
    private var monthlyProduct: Product? { iapManager.products.first { $0.id.contains("monthly") } }

    private let privacyURL = URL(string: "https://bluefunda.com/privacy/")!
    private let termsURL   = URL(string: "https://bluefunda.com/terms/")!

    var body: some View {
        Group {
            if iapManager.isOrgPlan {
                orgPlanView
            } else if iapManager.hasActiveSubscription {
                subscribedView
            } else {
                upgradeView
            }
        }
        .navigationTitle(iapManager.isOrgPlan || iapManager.hasActiveSubscription ? "Your Plan" : "Upgrade to Pro")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            // Re-checks on every visit instead of relying solely on the app-level
            // auth-change hook (CAIApp.swift), which only fires on a false->true
            // transition and can miss an already-authenticated persisted session on
            // cold launch — silently leaving a real Stripe/Apple/Google subscriber
            // stuck showing "Upgrade to Pro". Mirrors cai-android's UpgradeViewModel
            // .loadIfNeeded(), which already re-syncs every time that screen opens.
            await iapManager.syncWithBackend()
            if iapManager.products.isEmpty {
                await iapManager.loadProducts()
            }
        }
    }

    // MARK: - Already subscribed

    private var badgeSize: CGFloat {
        #if targetEnvironment(macCatalyst)
        return 48
        #else
        return 80
        #endif
    }

    private var badgeIconSize: CGFloat {
        #if targetEnvironment(macCatalyst)
        return 22
        #else
        return 38
        #endif
    }

    private var buttonHeight: CGFloat {
        #if targetEnvironment(macCatalyst)
        return 34
        #else
        return 50
        #endif
    }

    private var subscribedView: some View {
        VStack(spacing: 0) {
            Spacer()
            VStack(spacing: 20) {
                ZStack {
                    Circle()
                        .fill(BFColor.primary.opacity(0.12))
                        .frame(width: badgeSize, height: badgeSize)
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: badgeIconSize))
                        .foregroundStyle(BFColor.primary)
                }

                VStack(spacing: 6) {
                    Text("You're on Pro")
                        #if targetEnvironment(macCatalyst)
                        .font(MacSettingsFont.pageHeader)
                        #else
                        .font(BFFont.h3)
                        #endif
                    Text("This includes:")
                        #if targetEnvironment(macCatalyst)
                        .font(MacSettingsFont.row)
                        #else
                        .font(BFFont.body)
                        #endif
                        .foregroundStyle(BFColor.textTertiary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                }

                VStack(alignment: .leading, spacing: 12) {
                    FeatureBullet(icon: "checkmark.circle", text: "Everything in Free")
                    FeatureBullet(icon: "sparkles", text: "Extended access to models from OpenAI, Llama, DeepSeek")
                    FeatureBullet(icon: "infinity", text: "Extended limits on general chat, file uploads and data analysis")
                }
                .padding(.horizontal, 32)
                .padding(.top, 8)
            }
            Spacer()

            Button {
                if let url = URL(string: "itms-apps://apps.apple.com/account/subscriptions") {
                    openURL(url)
                }
            } label: {
                Label("Manage Subscription", systemImage: "arrow.up.right")
                    #if targetEnvironment(macCatalyst)
                    .font(MacSettingsFont.rowMedium)
                    #else
                    .font(BFFont.body)
                    #endif
                    .frame(maxWidth: .infinity)
                    .frame(height: buttonHeight)
                    .background(Color(.systemGray6), in: RoundedRectangle(cornerRadius: 12))
                    .foregroundStyle(.primary)
                    .contentShape(RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)
            .bfPointerHover()
            .padding(.horizontal, 24)
            .padding(.bottom, 40)
        }
    }

    // MARK: - Organization plan

    /// The organization provides the plan: never "Upgrade to Pro". Manage Subscription only
    /// when the user also pays for Pro themselves, so they can stop it in the App Store.
    private var orgPlanView: some View {
        VStack(spacing: 0) {
            Spacer()
            VStack(spacing: 20) {
                ZStack {
                    Circle()
                        .fill(BFColor.primary.opacity(0.12))
                        .frame(width: badgeSize, height: badgeSize)
                    Image(systemName: "building.2")
                        .font(.system(size: badgeIconSize))
                        .foregroundStyle(BFColor.primary)
                }
                Text(PlanDisplay.orgPlanTitle(iapManager.orgName ?? authManagerOrganization))
                    #if targetEnvironment(macCatalyst)
                    .font(MacSettingsFont.pageHeader)
                    #else
                    .font(BFFont.h4)
                    #endif
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                Text("Provided by your organization")
                    #if targetEnvironment(macCatalyst)
                    .font(MacSettingsFont.row)
                    #else
                    .font(BFFont.body)
                    #endif
                    .foregroundStyle(BFColor.textTertiary)
                if iapManager.canManageOrganization, let bff = iapManager.bffService {
                    NavigationLink {
                        OrgPlanView(service: bff)
                    } label: {
                        Label("Plan and members", systemImage: "person.2")
                    }
                    .buttonStyle(.bordered)
                    .bfPointerHover()
                    .accessibilityIdentifier("subscription.orgPlan")
                }
            }
            Spacer()
            if iapManager.ownsStoreSubscription {
                Text("Your organization covers you, so you can cancel your own subscription.")
                    #if targetEnvironment(macCatalyst)
                    .font(MacSettingsFont.secondary)
                    #else
                    .font(BFFont.bodySmall)
                    #endif
                    .foregroundStyle(BFColor.textTertiary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
                    .padding(.bottom, 12)
                Button {
                    if let url = URL(string: "itms-apps://apps.apple.com/account/subscriptions") {
                        openURL(url)
                    }
                } label: {
                    Label("Manage Subscription", systemImage: "arrow.up.right")
                        .frame(maxWidth: .infinity)
                        .frame(height: buttonHeight)
                        .background(Color(.systemGray6), in: RoundedRectangle(cornerRadius: 12))
                        .foregroundStyle(.primary)
                        .contentShape(RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                .bfPointerHover()
                .padding(.horizontal, 24)
                .padding(.bottom, 40)
            }
        }
    }

    /// The token's organization claim, when the subscription check names none.
    private var authManagerOrganization: String? { authManager.currentUser?.organization }

    // MARK: - Upgrade flow

    private var upgradeView: some View {
        ScrollView {
            VStack(spacing: 0) {
                // Header
                VStack(spacing: 10) {
                    ZStack {
                        Circle()
                            .fill(BFColor.primary.gradient)
                            .frame(width: 72, height: 72)
                            .bfShadow(BFShadow.md)
                        Image(systemName: "brain.head.profile")
                            .font(.system(size: 32))
                            .foregroundStyle(BFColor.textInverse)
                    }
                    Text("BlueFunda AI Pro")
                        #if targetEnvironment(macCatalyst)
                        .font(MacSettingsFont.pageHeader)
                        #else
                        .font(BFFont.h4)
                        #endif
                    Text("Full access to all features")
                        #if targetEnvironment(macCatalyst)
                        .font(MacSettingsFont.row)
                        #else
                        .font(BFFont.bodySmall)
                        #endif
                        .foregroundStyle(BFColor.textTertiary)
                }
                .padding(.top, 28)
                .padding(.bottom, 24)

                // Features
                VStack(alignment: .leading, spacing: 12) {
                    FeatureBullet(icon: "bubble.left.and.bubble.right", text: "AI-powered chat with leading models")
                    FeatureBullet(icon: "chevron.left.forwardslash.chevron.right", text: "ABAP code assistant & object browser")
                    FeatureBullet(icon: "sparkles", text: "Multiple AI assistants & MCP servers")
                    FeatureBullet(icon: "lock.shield", text: "Secure, private conversations")
                }
                .padding(.horizontal, 32)
                .padding(.bottom, 24)

                // Plan cards
                if iapManager.isLoadingProducts {
                    ProgressView().frame(height: 130)
                } else if iapManager.products.isEmpty {
                    Text("Unable to load plans. Check your connection and try again.")
                        #if targetEnvironment(macCatalyst)
                        .font(MacSettingsFont.secondary)
                        #else
                        .font(BFFont.bodySmall)
                        #endif
                        .foregroundStyle(BFColor.textTertiary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                        .frame(height: 130)
                } else {
                    VStack(spacing: 10) {
                        if let yearly = yearlyProduct {
                            PlanCard(product: yearly, badge: savingsBadge,
                                     isSelected: selectedProductID == yearly.id) {
                                selectedProductID = yearly.id
                            }
                        }
                        if let monthly = monthlyProduct {
                            PlanCard(product: monthly, badge: nil,
                                     isSelected: selectedProductID == monthly.id) {
                                selectedProductID = monthly.id
                            }
                        }
                    }
                    .padding(.horizontal, 20)
                }

                // Error
                if let err = iapManager.purchaseError {
                    Text(err)
                        #if targetEnvironment(macCatalyst)
                        .font(MacSettingsFont.secondary)
                        #else
                        .font(BFFont.bodySmall)
                        #endif
                        .foregroundStyle(BFColor.error)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                        .padding(.top, 10)
                }

                // CTA
                Button {
                    guard let product = selectedProduct else { return }
                    Task { await iapManager.purchase(product) }
                } label: {
                    Group {
                        if iapManager.isPurchasing {
                            ProgressView().tint(.white)
                        } else {
                            Text(ctaLabel)
                                #if targetEnvironment(macCatalyst)
                                .font(MacSettingsFont.rowSemibold)
                                #else
                                .font(BFFont.body.weight(.semibold))
                                #endif
                        }
                    }
                    .frame(maxWidth: .infinity)
                    #if targetEnvironment(macCatalyst)
                    .frame(height: 38)
                    #else
                    .frame(height: 52)
                    #endif
                    .background(BFColor.primary, in: Capsule())
                    .foregroundStyle(.white)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(iapManager.isPurchasing || selectedProduct == nil)
                .bfPointerHover()
                .padding(.horizontal, 24)
                .padding(.top, 20)

                // Footer
                VStack(spacing: 10) {
                    Button("Restore Purchases") {
                        Task { await iapManager.restorePurchases() }
                    }
                    #if targetEnvironment(macCatalyst)
                    .font(MacSettingsFont.secondary)
                    #else
                    .font(BFFont.bodySmall)
                    #endif
                    .foregroundStyle(BFColor.primary)
                    .disabled(iapManager.isPurchasing)
                    .bfPointerHover()

                    Text("Subscriptions auto-renew until cancelled. Manage in Settings.")
                        #if targetEnvironment(macCatalyst)
                        .font(MacSettingsFont.caption)
                        #else
                        .font(BFFont.micro)
                        #endif
                        .foregroundStyle(BFColor.textMuted)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)

                    HStack(spacing: 16) {
                        Button("Privacy Policy") { openURL(privacyURL) }
                            .bfPointerHover()
                        Text("·").foregroundStyle(BFColor.textMuted)
                        Button("Terms of Service") { openURL(termsURL) }
                            .bfPointerHover()
                    }
                    #if targetEnvironment(macCatalyst)
                    .font(MacSettingsFont.caption)
                    #else
                    .font(BFFont.micro)
                    #endif
                    .foregroundStyle(BFColor.textMuted)
                }
                .padding(.top, 14)
                .padding(.bottom, 40)
            }
        }
    }

    private var ctaLabel: String {
        guard let product = selectedProduct else { return "Subscribe" }
        return "Subscribe · \(product.displayPrice)"
    }

    private var savingsBadge: String? {
        guard let monthly = monthlyProduct, let yearly = yearlyProduct else { return "Best Value" }
        let monthlyAnnual = monthly.price * 12
        guard monthlyAnnual > 0 else { return "Best Value" }
        let saving = (monthlyAnnual - yearly.price) / monthlyAnnual * 100
        let rounded = Int((saving as NSDecimalNumber).doubleValue.rounded())
        return rounded > 0 ? "Save \(rounded)%" : "Best Value"
    }
}

// MARK: - Shared subviews

struct FeatureBullet: View {
    let icon: String
    let text: String

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                #if targetEnvironment(macCatalyst)
                .font(.system(size: 14))
                #else
                .font(.system(size: 16))
                #endif
                .foregroundStyle(BFColor.primary)
                .frame(width: 22)
            Text(text)
                #if targetEnvironment(macCatalyst)
                .font(MacSettingsFont.row)
                #else
                .font(BFFont.body)
                #endif
                .foregroundStyle(.primary)
            Spacer()
        }
    }
}

private struct PlanCard: View {
    let product: Product
    let badge: String?
    let isSelected: Bool
    let action: () -> Void

    private var period: String {
        product.id.contains("yearly") ? "/ year" : product.id.contains("monthly") ? "/ month" : ""
    }

    var body: some View {
        Button(action: action) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(product.displayName)
                            #if targetEnvironment(macCatalyst)
                            .font(MacSettingsFont.rowSemibold)
                            #else
                            .font(BFFont.body.weight(.semibold))
                            #endif
                            .foregroundStyle(.primary)
                        if let badge {
                            Text(badge)
                                .font(BFFont.micro.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(BFColor.primary, in: Capsule())
                        }
                    }
                    Text(product.description)
                        #if targetEnvironment(macCatalyst)
                        .font(MacSettingsFont.secondary)
                        #else
                        .font(BFFont.bodySmall)
                        #endif
                        .foregroundStyle(BFColor.textTertiary)
                        .lineLimit(1)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text(product.displayPrice)
                        #if targetEnvironment(macCatalyst)
                        .font(MacSettingsFont.rowSemibold)
                        #else
                        .font(BFFont.body.weight(.bold))
                        #endif
                        .foregroundStyle(.primary)
                    Text(period)
                        #if targetEnvironment(macCatalyst)
                        .font(MacSettingsFont.caption)
                        #else
                        .font(BFFont.micro)
                        #endif
                        .foregroundStyle(BFColor.textTertiary)
                }
            }
            .padding(16)
            .contentShape(RoundedRectangle(cornerRadius: BFRadius.md))
            .background(
                RoundedRectangle(cornerRadius: BFRadius.md)
                    .fill(Color(.systemBackground))
                    .shadow(color: .black.opacity(isSelected ? 0.08 : 0.04),
                            radius: isSelected ? 8 : 4, y: 2)
            )
            .overlay(
                RoundedRectangle(cornerRadius: BFRadius.md)
                    .stroke(isSelected ? BFColor.primary : Color(.systemGray5),
                            lineWidth: isSelected ? 2 : 1)
            )
        }
        .buttonStyle(.plain)
        .bfPointerHover()
        .animation(.easeInOut(duration: 0.15), value: isSelected)
    }
}

#Preview {
    SubscriptionView()
        .environmentObject(IAPManager())
}
