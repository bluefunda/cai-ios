import SwiftUI

struct HamburgerButton: View {
    @Binding var sidebarOpen: Bool
    /// A small dot until the user opens the drawer (see RequestsDrawerIntro).
    var showsDot = false
    var body: some View {
        Button {
            withAnimation(.spring(duration: 0.25)) { sidebarOpen.toggle() }
        } label: {
            VStack(spacing: 5) {
                Capsule().frame(width: 22, height: 2)
                Capsule().frame(width: 22, height: 2)
            }
            .foregroundStyle(BFColor.primary)
            .overlay(alignment: .topTrailing) {
                if showsDot {
                    Circle()
                        .fill(BFColor.primary)
                        .frame(width: 7, height: 7)
                        .offset(x: 5, y: -5)
                        .accessibilityHidden(true)
                }
            }
        }
        .accessibilityValue(showsDot ? "New" : "")
        .accessibilityIdentifier("hamburgerButton")
        .bfPointerHover()
    }
}

// MARK: - Top Bar (iPhone only — iPad/Mac use real .toolbar items, see AppShell.iPadLayout)

struct ChatTopBar: View {
    @EnvironmentObject var chatManager: ChatManager
    @Binding var sidebarOpen: Bool
    let onNewChat: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            HamburgerButton(sidebarOpen: $sidebarOpen)
            NewChatButton(action: onNewChat)
            Spacer()
            AttachmentButton(conversationId: chatManager.currentConversation?.id)
        }
        .padding(.horizontal, BFSpacing._4)
        .padding(.vertical, 12)
        .background(BFColor.surfaceCanvas)
        .overlay(alignment: .bottom) { BFHairline() }
    }
}

// MARK: - Code Top Bar

struct CodeTopBar: View {
    @Binding var sidebarOpen: Bool
    let onSystems: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            HamburgerButton(sidebarOpen: $sidebarOpen)

            Text("Code")
                .font(BFFont.h5)

            Spacer()

            Button(action: onSystems) {
                Image(systemName: "server.rack")
                    .font(.system(size: BFFont.toolbarIconPt))
            }
            .bfPointerHover()
        }
        .padding(.horizontal, BFSpacing._4)
        .padding(.vertical, 12)
        .background(BFColor.surfaceCanvas)
        .overlay(alignment: .bottom) { BFHairline() }
    }
}

// MARK: - New Chat / Attachment (shared by iPhone's inline bar and iPad/Mac's toolbar)

// iPad/Mac only — toggles the sidebar column (cai-ios#256). Lives in the
// detail column's trailing toolbar group, next to Attachment.
struct SidebarToggleButton: View {
    @Binding var columnVisibility: NavigationSplitViewVisibility

    var body: some View {
        Button {
            withAnimation {
                columnVisibility = columnVisibility == .detailOnly ? .doubleColumn : .detailOnly
            }
        } label: {
            Image(systemName: "sidebar.left")
                .font(.system(size: BFFont.toolbarIconPt))
        }
        .bfPointerHover()
    }
}

#if targetEnvironment(macCatalyst)
import UIKit

// Mac Catalyst bridges NavigationSplitView to a real UISplitViewController,
// which always draws its own native sidebar-toggle icon at the window's
// top-left — that's native window chrome, not a SwiftUI toolbar item, so
// none of SwiftUI's .toolbar APIs can remove it. This finds that ancestor
// and sets displayModeButtonVisibility = .never on it, which IS applied
// (confirmed via logging) but does NOT actually remove the button — Mac
// Catalyst's top-left toggle isn't governed by this UIKit-level property
// the way it is on iPadOS. Left in as a harmless no-op pending a real fix;
// tabled for now (cai-ios#256) — see that issue before spending more time
// here. Next step if revisited: this needs reasserting continuously (e.g.
// viewDidLayoutSubviews on a UIViewController subclass) rather than once,
// and/or the button may only be removable via NSToolbar-level APIs that
// aren't reachable from pure UIKit code in a Catalyst target.
private struct HideNativeSplitViewToggle: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> SplitViewControllerHost {
        SplitViewControllerHost()
    }

    func updateUIViewController(_ uiViewController: SplitViewControllerHost, context: Context) {
        uiViewController.removeSidebarToggle()
    }
}

private class SplitViewControllerHost: UIViewController {
    private static var hasRegisteredObserver = false

    override func viewDidLoad() {
        super.viewDidLoad()
        setupObserverIfNeeded()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        removeSidebarToggle()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        removeSidebarToggle()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.removeSidebarToggle() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.removeSidebarToggle() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.removeSidebarToggle() }
    }

    private func setupObserverIfNeeded() {
        guard !Self.hasRegisteredObserver else { return }
        Self.hasRegisteredObserver = true

        let notifNames = [
            NSNotification.Name("NSToolbarWillAddItemNotification"),
            NSNotification.Name("NSWindowDidBecomeKeyNotification")
        ]
        for name in notifNames {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                SplitViewControllerHost.stripToggleFromAllToolbars()
            }
        }
    }

    func removeSidebarToggle() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if let window = self.view.window {
                var queue: [UIViewController] = []
                if let root = window.rootViewController { queue.append(root) }
                while !queue.isEmpty {
                    let vc = queue.removeFirst()
                    if let split = vc as? UISplitViewController {
                        split.displayModeButtonVisibility = .never
                        split.presentsWithGesture = false
                    }
                    queue.append(contentsOf: vc.children)
                }
            }

            Self.stripToggleFromAllToolbars()
        }
    }

    static func stripToggleFromAllToolbars() {
        // UIWindowScene.titlebar.toolbar is UIKit's own supported Catalyst API for
        // reaching the window's NSToolbar — unlike the NSClassFromString/value(forKey:)
        // approach this replaced, it can't throw an uncaught NSUnknownKeyException if a
        // given OS build's NSApplication/NSWindow internals don't answer to those keys.
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene,
                  let toolbar = windowScene.titlebar?.toolbar else { continue }
            for (index, item) in toolbar.items.enumerated().reversed() {
                let id = item.itemIdentifier.rawValue
                if item.itemIdentifier == .toggleSidebar || id == "NSToolbarToggleSidebarItemIdentifier" || id.contains("ToggleSidebar") {
                    toolbar.removeItem(at: index)
                }
            }
        }
    }
}

extension View {
    func hidingNativeSplitViewToggle() -> some View {
        background(HideNativeSplitViewToggle().frame(width: 0, height: 0))
    }
}
#endif

struct NewChatButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "square.and.pencil")
                .font(.system(size: BFFont.toolbarIconPt))
        }
        .foregroundStyle(BFColor.primary)
        .bfPointerHover()
    }
}

struct AttachmentButton: View {
    // Always visible (rather than only appearing once a conversation exists)
    // for a consistent toolbar across screens — disabled until there's a
    // conversation to attach files to.
    let conversationId: String?
    @State private var showFiles = false

    var body: some View {
        Button { showFiles = true } label: {
            Image(systemName: "paperclip")
                .font(.system(size: BFFont.toolbarIconPt - 2))
        }
        .foregroundStyle(.secondary)
        .disabled(conversationId == nil)
        .bfPointerHover()
        .sheet(isPresented: $showFiles) {
            if let conversationId {
                NavigationStack {
                    ConversationFilesView(conversationId: conversationId)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Done") { showFiles = false }
                                    .bfPointerHover()
                            }
                        }
                }
            }
        }
    }
}
