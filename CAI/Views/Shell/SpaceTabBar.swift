import SwiftUI

// MARK: - Space Tab Bar
// iPhone only: the Assistant / Requests switch, and Notifications, as a bottom bar below the
// content (and so below the chat input), like the ChatGPT and Claude apps (cai-ios#508).
// iPad and Mac use the feature rail instead (FeatureRail, cai-ios#510). The selected item
// uses the structure colour (`secondaryAdaptive`), not the Happy Blue accent, which stays
// reserved for tappable details (P13) — the same rule as FeatureRail.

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

#if !targetEnvironment(macCatalyst)
// MARK: - Tap outside to hide the keyboard

/// Hides the keyboard on a tap anywhere outside the text input while `isEnabled` (the chat
/// input is focused): the message list, the greeting, the composer's chrome, the bottom
/// bar — as ChatGPT and Claude do. A tap recognizer on the window that never cancels or
/// delays touches, so the button, link or message action under the finger still gets its
/// first tap; long presses and text selection aren't taps, so they're untouched.
/// iOS/iPadOS only: Mac Catalyst has no soft keyboard.
struct KeyboardDismissTapInstaller: UIViewRepresentable {
    var isEnabled: Bool
    let dismiss: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> InstallerView {
        let view = InstallerView()
        view.isUserInteractionEnabled = false
        view.coordinator = context.coordinator
        return view
    }

    func updateUIView(_ view: InstallerView, context: Context) {
        context.coordinator.isEnabled = isEnabled
        context.coordinator.dismiss = dismiss
    }

    static func dismantleUIView(_ view: InstallerView, coordinator: Coordinator) {
        coordinator.detach()
    }

    /// Moves the recognizer to whichever window this view lands in.
    final class InstallerView: UIView {
        weak var coordinator: Coordinator?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            coordinator?.attach(to: window)
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var isEnabled = false
        var dismiss: () -> Void = {}

        private lazy var recognizer: UITapGestureRecognizer = {
            let recognizer = UITapGestureRecognizer(target: self, action: #selector(tapped))
            recognizer.cancelsTouchesInView = false
            recognizer.delaysTouchesBegan = false
            recognizer.delaysTouchesEnded = false
            recognizer.delegate = self
            return recognizer
        }()

        func attach(to window: UIWindow?) {
            recognizer.view?.removeGestureRecognizer(recognizer)
            window?.addGestureRecognizer(recognizer)
        }

        func detach() {
            recognizer.view?.removeGestureRecognizer(recognizer)
        }

        @objc private func tapped() {
            if isEnabled { dismiss() }
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard isEnabled else { return false }
            let regions = KeyboardDismissTap.excludedRegions()
            return KeyboardDismissTap.shouldDismiss(forTapOn: touch.view, at: touch.location(in: nil), excluding: regions)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            true
        }
    }
}

/// Marks a text input's whole tappable frame (padding included) as part of the input, so
/// a tap there focuses it rather than hiding the keyboard. Put it in the field's background.
struct KeyboardDismissTapExclusion: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        KeyboardDismissTap.register(view)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {}
}

enum KeyboardDismissTap {
    @MainActor private static let markers = NSHashTable<UIView>.weakObjects()

    @MainActor static func register(_ view: UIView) {
        markers.add(view)
    }

    /// The marked input frames on screen, in window coordinates.
    @MainActor static func excludedRegions() -> [CGRect] {
        markers.allObjects.compactMap { $0.window == nil ? nil : $0.convert($0.bounds, to: nil) }
    }

    /// Whether a tap on `view` at `point` (window coordinates) should hide the keyboard:
    /// anything but a text input — an editable text view or a text field, something inside
    /// one, or a marked input frame. Selectable message text isn't an input, so a tap there
    /// counts as outside.
    @MainActor static func shouldDismiss(forTapOn view: UIView?, at point: CGPoint, excluding regions: [CGRect] = []) -> Bool {
        if regions.contains(where: { $0.contains(point) }) { return false }
        var current = view
        while let candidate = current {
            if candidate is UITextField { return false }
            if let textView = candidate as? UITextView, textView.isEditable { return false }
            current = candidate.superview
        }
        return true
    }
}
#endif
