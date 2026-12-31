import SwiftUI

// MARK: - Feature Rail
// iPad and Mac: a narrow rail of every feature at the left edge, like Microsoft Teams
// (cai-ios#510). Selecting one shows its list in the column beside the rail (chat history
// for Assistant, the inbox for Notifications, request filters for Requests) and the feature
// itself in the detail. The selected item uses the brand wash with Deep Blue text, the same
// as a sidebar destination row; the Happy Blue accent stays for tappable details (P13).
// iPhone has no rail: it uses the bottom bar (SpaceTabBar).

struct FeatureRail: View {
    let items: [RailItem]
    let selection: RailItem?
    var badges: [RailItem: Int] = [:]
    /// What More lists, and its Admin group.
    var moreDestinations: [SidebarDestination] = []
    var adminDestinations: [SidebarDestination] = []
    let onSelect: (RailItem) -> Void
    let onOpenSettings: () -> Void
    /// Plan and members, for an organization admin (GET /org/plan answered); nil hides it.
    var onOpenOrgPlan: (() -> Void)?
    var onOpenHelp: (() -> Void)?
    var onSignOut: (() -> Void)?
    @State private var confirmSignOut = false

    static let width: CGFloat = 76

    var body: some View {
        VStack(spacing: 0) {
            // Scrolls, so a short window or a long admin list never pushes Settings off screen.
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 4) {
                    ForEach(items) { item in
                        if item == .more {
                            moreMenu
                        } else {
                            FeatureRailItem(item: item, isSelected: item == selection, badge: badges[item] ?? 0) {
                                onSelect(item)
                            }
                        }
                    }
                }
                .padding(.horizontal, 6)
                .padding(.top, 12)
            }
            BFHairline().padding(.horizontal, 12)
            // The profile menu at the bottom, as the web's: Settings, Plan and members, Help, Sign out.
            Menu {
                Button("Settings", systemImage: "gearshape", action: onOpenSettings)
                    .accessibilityIdentifier("rail.settings")
                if let onOpenOrgPlan {
                    Button("Plan and members", systemImage: "person.2", action: onOpenOrgPlan)
                }
                if let onOpenHelp {
                    Button("Help", systemImage: "questionmark.circle", action: onOpenHelp)
                }
                if onSignOut != nil {
                    Divider()
                    Button("Sign out", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
                        confirmSignOut = true
                    }
                }
            } label: {
                Image(systemName: "person.crop.circle")
                    .font(.system(size: 20))
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Profile")
            .accessibilityIdentifier("rail.profile")
            .bfPointerHover()
            .padding(.vertical, 6)
            .confirmationDialog("Sign out?", isPresented: $confirmSignOut) {
                Button("Sign out", role: .destructive) { onSignOut?() }
                Button("Cancel", role: .cancel) {}
            }
        }
        .frame(width: Self.width)
        .frame(maxHeight: .infinity)
        .background(BFColor.surfaceSidebar)
        .overlay(alignment: .trailing) {
            Rectangle().fill(BFColor.hairline).frame(width: 0.5)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Features")
    }
}

extension FeatureRail {
    private var moreSelected: Bool {
        guard case .destination(let current)? = selection else { return false }
        return (moreDestinations + adminDestinations).contains(current)
    }

    /// Files, Agents, Teams, Git, SAP Trial, then the Admin group.
    private var moreMenu: some View {
        Menu {
            ForEach(moreDestinations) { destination in
                Button(destination.title, systemImage: destination.icon) { onSelect(.destination(destination)) }
            }
            if !adminDestinations.isEmpty {
                Section("Admin") {
                    ForEach(adminDestinations) { destination in
                        Button(destination.title, systemImage: destination.icon) { onSelect(.destination(destination)) }
                    }
                }
            }
        } label: {
            VStack(spacing: 4) {
                Image(systemName: RailItem.more.icon)
                    .font(.system(size: 19, weight: moreSelected ? .semibold : .regular))
                    .frame(height: 24)
                Text(RailItem.more.title)
                    .font(.system(size: 10, weight: moreSelected ? .semibold : .regular))
            }
            .foregroundStyle(moreSelected ? BFColor.secondaryAdaptive : Color.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(moreSelected ? BFColor.primaryTint : .clear, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .accessibilityIdentifier(RailItem.more.accessibilityIdentifier)
        .bfPointerHover()
    }
}

private struct FeatureRailItem: View {
    let item: RailItem
    let isSelected: Bool
    let badge: Int
    let action: () -> Void

    @State private var isHovered = false

    private var fill: Color {
        if isSelected { return BFColor.primaryTint }
        if isHovered { return BFColor.rowHover }
        return .clear
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: item.icon)
                    .font(.system(size: 19, weight: isSelected ? .semibold : .regular))
                    .frame(height: 24)
                    .overlay(alignment: .topTrailing) {
                        if badge > 0 {
                            UnreadBadge(count: badge)
                                .offset(x: 14, y: -6)
                        }
                    }
                Text(item.title)
                    .font(.system(size: 10, weight: isSelected ? .semibold : .regular))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(isSelected ? BFColor.secondaryAdaptive : Color.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(fill, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityValue(badge > 0 ? "\(badge) unread" : "")
        .accessibilityIdentifier(item.accessibilityIdentifier)
        .onHover { isHovered = $0 }
        .bfPointerHover()
    }
}
