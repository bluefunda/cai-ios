import SwiftUI

// MARK: - Space Tab Bar
// iPhone only: the Assistant / Requests switch, and Notifications, as a bottom bar below the
// content (and so below the chat input), like the ChatGPT and Claude apps (cai-ios#508). iPad and Mac keep
// the segmented SpaceSwitcher at the top of their persistent sidebar. The selected item
// uses the structure colour (`secondaryAdaptive`), not the Happy Blue accent, which stays
// reserved for tappable details (P13) — the same rule as SpaceSwitcher.

struct SpaceTabBar: View {
    let tabs: [BottomTab]
    let selection: BottomTab
    var badges: [BottomTab: Int] = [:]
    let onSelect: (BottomTab) -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(tabs) { tab in
                SpaceTabItem(tab: tab, isSelected: tab == selection, badge: badges[tab] ?? 0) {
                    onSelect(tab)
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
    let tab: BottomTab
    let isSelected: Bool
    let badge: Int
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: tab.icon)
                    .font(.system(size: 20, weight: isSelected ? .semibold : .regular))
                    .frame(height: 24)
                    .overlay(alignment: .topTrailing) {
                        if badge > 0 {
                            UnreadBadge(count: badge)
                                .offset(x: 14, y: -6)
                        }
                    }
                Text(tab.title)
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
        .accessibilityIdentifier(tab.accessibilityIdentifier)
    }
}

// MARK: - Keyboard visibility

extension View {
    /// Keeps `isVisible` true while a software keyboard is on screen. The bottom bar uses it
    /// to get out of the way, so the chat input sits directly above the keyboard. Judged by the
    /// keyboard's frame, not by the show / hide notifications alone: with a hardware keyboard
    /// attached (the simulator's default) the field is focused and `keyboardWillShow` still
    /// fires, for a shortcut bar only a few dozen points tall that takes no room from the bar.
    func trackingKeyboard(_ isVisible: Binding<Bool>) -> some View {
        onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
            let frame = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue ?? .zero
            let screen = (note.object as? UIScreen)?.bounds ?? frame
            // A software keyboard is 200+ pt tall and reaches well up the screen.
            isVisible.wrappedValue = frame.height > 120 && frame.minY < screen.maxY
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            isVisible.wrappedValue = false
        }
    }
}
