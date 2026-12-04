import SwiftUI

// MARK: - Notifications inbox
// The list behind the Notifications item: a tab on iPhone (the bottom bar), and the context
// column beside the feature rail on iPad and Mac. Opening a notification marks it read and
// opens its change request or conversation.

struct InboxListView: View {
    @EnvironmentObject var inbox: InboxStore
    @Environment(\.dismiss) private var dismiss
    let onOpen: (InboxItem) -> Void
    /// In the iPad / Mac context column, which has no navigation bar: the title and
    /// "Mark all read" sit in a header row instead.
    var embedded = false

    var body: some View {
        Group {
            if embedded {
                VStack(spacing: 0) {
                    HStack {
                        Text("Notifications").font(BFFont.sidebarHeader)
                        Spacer()
                        markAllReadButton
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 20)
                    .padding(.bottom, 10)
                    content
                }
            } else {
                NavigationStack {
                    content
                        .navigationTitle("Notifications")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) { markAllReadButton }
                        }
                }
            }
        }
        .task { await inbox.load() }
    }

    private var markAllReadButton: some View {
        Button("Mark all read") {
            Task { await inbox.markAllRead() }
        }
        .disabled(inbox.unreadCount == 0)
        .accessibilityIdentifier("inbox.markAllRead")
    }

    @ViewBuilder
    private var content: some View {
        switch inbox.listState {
        case .idle, .loading:
            ProgressView("Loading notifications…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            VStack(spacing: 12) {
                Text(message).foregroundStyle(.secondary)
                Button("Retry") { Task { await inbox.load() } }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .loaded where inbox.items.isEmpty:
            ContentUnavailableView(
                "You're all caught up",
                systemImage: "bell",
                description: Text("Approvals, decisions and mentions on your requests show up here.")
            )
        case .loaded:
            list
        }
    }

    private var list: some View {
        List {
            ForEach(inbox.items) { item in
                Button {
                    Task { await inbox.markRead(item) }
                    onOpen(item)
                } label: {
                    InboxRow(item: item)
                }
                .buttonStyle(.plain)
                .listRowBackground(item.isUnread ? BFColor.primary.opacity(0.06) : Color.clear)
            }
            if inbox.nextBefore != nil {
                Button(inbox.isLoadingMore ? "Loading…" : "Show older") {
                    Task { await inbox.loadMore() }
                }
                .disabled(inbox.isLoadingMore)
                .frame(maxWidth: .infinity)
            }
        }
        .listStyle(.plain)
        .refreshable { await inbox.load() }
    }
}

private struct InboxRow: View {
    let item: InboxItem

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            // The kind's icon in a tinted circle; an unread one carries a blue dot.
            Image(systemName: item.symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 30, height: 30)
                .background(tint.opacity(0.12), in: Circle())
                .overlay(alignment: .topTrailing) {
                    if item.isUnread {
                        Circle()
                            .fill(BFColor.primary)
                            .frame(width: 9, height: 9)
                            .overlay(Circle().stroke(Color(uiColor: .systemBackground), lineWidth: 2))
                    }
                }
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title)
                    .font(item.isUnread ? RQFont.rowTitle : RQFont.body)
                    .foregroundStyle(.primary)
                if !item.summary.isEmpty {
                    Text(item.summary)
                        .font(RQFont.meta)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Text(meta)
                    .font(RQFont.meta)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityValue(item.isUnread ? "Unread" : "")
    }

    private var tint: Color {
        switch item.kind {
        case .action: return .orange
        case .good: return .green
        case .bad: return .red
        case .info: return BFColor.primary
        }
    }

    private var meta: String {
        let when = item.createdAt.formatted(.relative(presentation: .named))
        return item.actorName.isEmpty ? when : "\(item.actorName) · \(when)"
    }
}
