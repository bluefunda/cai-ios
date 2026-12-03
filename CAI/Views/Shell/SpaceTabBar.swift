import SwiftUI

// MARK: - Space Tab Bar
// iPhone only: the Assistant / Requests switch as a bottom bar below the content (and so
// below the chat input), like the ChatGPT and Claude apps (cai-ios#508). iPad and Mac keep
// the segmented SpaceSwitcher at the top of their persistent sidebar. The selected item
// uses the structure colour (`secondaryAdaptive`), not the Happy Blue accent, which stays
// reserved for tappable details (P13) — the same rule as SpaceSwitcher.

struct SpaceTabBar: View {
    let spaces: [AppSpace]
    let selection: AppSpace
    var badges: [AppSpace: Int] = [:]
    let onSelect: (AppSpace) -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(spaces) { space in
                SpaceTabItem(space: space, isSelected: space == selection, badge: badges[space] ?? 0) {
                    onSelect(space)
                }
            }
        }
        .padding(.top, 6)
        .padding(.bottom, 2)
        .background(.bar, ignoresSafeAreaEdges: .bottom)
        .overlay(alignment: .top) { BFHairline() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Space")
        .accessibilityIdentifier("bottombar")
    }
}

private struct SpaceTabItem: View {
    let space: AppSpace
    let isSelected: Bool
    let badge: Int
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: space.icon)
                    .font(.system(size: 20, weight: isSelected ? .semibold : .regular))
                    .frame(height: 24)
                    .overlay(alignment: .topTrailing) {
                        if badge > 0 {
                            UnreadBadge(count: badge)
                                .offset(x: 14, y: -6)
                        }
                    }
                Text(space.title)
                    .font(.caption2.weight(isSelected ? .semibold : .regular))
                    .lineLimit(1)
            }
            .foregroundStyle(isSelected ? BFColor.secondaryAdaptive : Color.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityValue(badge > 0 ? "\(badge) unread" : "")
        .accessibilityIdentifier("bottombar.space.\(space.rawValue)")
    }
}

// MARK: - Keyboard visibility

extension View {
    /// Keeps `isVisible` true while the software keyboard is up. The bottom bar uses it to
    /// get out of the way, so the chat input sits directly above the keyboard.
    func trackingKeyboard(_ isVisible: Binding<Bool>) -> some View {
        onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            isVisible.wrappedValue = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            isVisible.wrappedValue = false
        }
    }
}
