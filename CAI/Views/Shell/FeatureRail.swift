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
    let onSelect: (RailItem) -> Void
    let onOpenSettings: () -> Void

    static let width: CGFloat = 76

    var body: some View {
        VStack(spacing: 0) {
            // Scrolls, so a short window or a long admin list never pushes Settings off screen.
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 4) {
                    ForEach(items) { item in
                        FeatureRailItem(item: item, isSelected: item == selection, badge: badges[item] ?? 0) {
                            onSelect(item)
                        }
                    }
                }
                .padding(.horizontal, 6)
                .padding(.top, 12)
            }
            BFHairline().padding(.horizontal, 12)
            Button(action: onOpenSettings) {
                Image(systemName: "gearshape")
                    .font(.system(size: 18))
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Settings")
            .accessibilityIdentifier("rail.settings")
            .bfPointerHover()
            .padding(.vertical, 6)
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
