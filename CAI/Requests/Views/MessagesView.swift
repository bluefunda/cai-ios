import SwiftUI

// MARK: - Messages Destination
// The BlueRequests web app's Messages screen: the user's conversations, and each one's
// messages with a reply box. Same trm-gw routes as the web (see RQMessages.swift).

struct MessagesView: View {
    @ObservedObject var state: RequestsState
    var navigationControl: ShellNavigationControl = .none

    /// The open conversation, so one can be opened by id (from the notifications bell).
    @State private var path: [RQConversation] = []

    var body: some View {
        NavigationStack(path: $path) {
            if let model = state.messages {
                MessagesListScreen(state: state, model: model, navigationControl: navigationControl)
                    .task(id: state.pendingConversationId) {
                        guard let id = state.pendingConversationId else { return }
                        await model.loadIfNeeded()
                        if model.conversations.first(where: { $0.id == id }) == nil {
                            await model.load()
                        }
                        if let conversation = model.conversations.first(where: { $0.id == id }) {
                            path = [conversation]
                        }
                        state.pendingConversationId = nil
                    }
                    // The open conversation stops counting at once, in the badge and its row.
                    .onChange(of: path) { _, newPath in
                        state.openConversationId = newPath.last?.id
                        if let id = newPath.last?.id { model.clearUnread(conversationId: id) }
                    }
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .shellNavigationControl(navigationControl)
            }
        }
    }
}

private struct MessagesListScreen: View {
    @State private var pendingDelete: RQConversation?
    @State private var pendingClear: RQConversation?
    @ObservedObject var state: RequestsState
    @ObservedObject var model: MessagesListViewModel
    let navigationControl: ShellNavigationControl
    @State private var isComposing = false

    var body: some View {
        VStack(spacing: 0) {
            ListScreenHeader(searchText: $model.searchText, searchPrompt: "Search messages")
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(BFColor.surfaceCanvas)
        .navigationTitle("Messages")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { isComposing = true } label: {
                    Label("New message", systemImage: "square.and.pencil")
                }
                .help("New message")
                .bfPointerHover()
                .accessibilityIdentifier("messages.newMessage")
            }
        }
        .shellNavigationControl(navigationControl)
        .navigationDestination(for: RQConversation.self) { conversation in
            MessageThreadScreen(model: model.makeConversationModel(for: conversation))
        }
        .task {
            await model.loadIfNeeded()
            while !Task.isCancelled {
                try? await Task.sleep(for: MessagesListViewModel.refreshInterval)
                guard !Task.isCancelled else { break }
                await model.refreshQuietly()
            }
        }
        .refreshable { await model.load() }
        .sheet(isPresented: $isComposing) {
            if let newModel = state.makeNewConversationModel() {
                NewConversationView(model: newModel) {
                    Task { await model.load() }
                }
            }
        }
        .confirmationDialog("Clear chat history?", isPresented: Binding(
            get: { pendingClear != nil }, set: { if !$0 { pendingClear = nil } }
        ), titleVisibility: .visible, presenting: pendingClear) { conversation in
            Button("Clear", role: .destructive) { Task { await model.clearHistory(conversation) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("The messages so far are hidden for you only. The others keep theirs.")
        }
        .confirmationDialog("Delete chat?", isPresented: Binding(
            get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }
        ), titleVisibility: .visible, presenting: pendingDelete) { conversation in
            Button("Delete", role: .destructive) { Task { await model.delete(conversation) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("It's removed from your list only, and comes back if someone sends a new message.")
        }
    }

    /// The row's ··· actions (CR 131).
    @ViewBuilder
    private func rowActions(_ conversation: RQConversation) -> some View {
        if conversation.unreadCount > 0 {
            Button("Mark as read", systemImage: "envelope.open") { Task { await model.markRead(conversation) } }
        }
        Button("Clear chat history", systemImage: "eraser") { pendingClear = conversation }
        Button("Delete chat", systemImage: "trash", role: .destructive) { pendingDelete = conversation }
    }

    @ViewBuilder
    private var content: some View {
        if model.isLoading && model.conversations.isEmpty {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let error = model.error, model.conversations.isEmpty {
            RequestsErrorCard(message: RequestsErrorCard.message(for: error, subject: "messages")) {
                Task { await model.load() }
            }
        } else if model.filteredConversations.isEmpty {
            if model.searchText.isEmpty {
                ContentUnavailableView(
                    "No messages yet",
                    systemImage: "bubble.left.and.bubble.right",
                    description: Text("Conversations with your team will show up here.")
                )
            } else {
                ContentUnavailableView.search(text: model.searchText)
            }
        } else {
            List {
                if let error = model.error {
                    InlineErrorBanner(message: error) { Task { await model.load() } }
                        .listRowSeparator(.hidden)
                }
                ForEach(model.filteredConversations) { conversation in
                    NavigationLink(value: conversation) {
                        MessageThreadRow(conversation: conversation, currentUserId: model.currentUserId)
                    }
                    .listRowBackground(BFColor.surfaceCanvas)
                    .listRowSeparatorTint(BFColor.hairline)
                    .contextMenu { rowActions(conversation) }
                    .swipeActions(edge: .trailing) {
                        Button("Delete", role: .destructive) { pendingDelete = conversation }
                        if conversation.unreadCount > 0 {
                            Button("Mark as read") { Task { await model.markRead(conversation) } }
                                .tint(BFColor.primary)
                        }
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }
}

private struct MessageThreadRow: View {
    let conversation: RQConversation
    let currentUserId: String?

    private var others: [RQParticipant] { conversation.others(excluding: currentUserId) }

    private var title: String { conversation.title(excluding: currentUserId) }

    var body: some View {
        HStack(spacing: BFSpacing._3) {
            RQAvatar(urlString: others.first?.profileImage, size: 32)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(title)
                        .font(RQFont.rowTitle)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if conversation.kind == .cr, let number = conversation.changeRequestNumber
                        ?? conversation.changeRequestId.map({ "CR \($0)" }) {
                        Text(number)
                            .font(RQFont.pill)
                            .foregroundStyle(BFColor.statusBlueText)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(BFColor.statusBlueFill, in: Capsule())
                    } else if conversation.kind == .group {
                        Image(systemName: "person.3").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: BFSpacing._2)
                    if let date = conversation.lastMessage?.createdAt {
                        Text(date.relativeDescription)
                            .font(RQFont.meta)
                            .foregroundStyle(.tertiary)
                    }
                }
                HStack {
                    Text(conversation.lastMessage?.text ?? "No messages yet")
                        .font(RQFont.body)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: BFSpacing._2)
                    if conversation.unreadCount > 0 {
                        Text("\(conversation.unreadCount)")
                            .font(RQFont.pill)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(BFColor.primary, in: Capsule())
                    }
                }
            }
        }
        .padding(.vertical, 6)
    }
}

// MARK: - New Conversation

/// Owns its view model (`@StateObject`), like NewChangeRequestView, so re-running the
/// sheet's content closure doesn't wipe what was typed.
private struct NewConversationView: View {
    @StateObject private var model: NewConversationViewModel
    let onCreated: () -> Void
    @Environment(\.dismiss) private var dismiss

    init(model: NewConversationViewModel, onCreated: @escaping () -> Void) {
        _model = StateObject(wrappedValue: model)
        self.onCreated = onCreated
    }

    private func sendNew() {
        guard model.canSend else { return }
        Task {
            if await model.send() != nil {
                onCreated()
                dismiss()
            }
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Kind", selection: $model.kind) {
                        ForEach(ConversationKind.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("messages.new.kind")
                } footer: {
                    switch model.kind {
                    case .direct: Text("A chat with one person. If you already have one, it opens again.")
                    case .cr: Text("A chat about a change request. Type # in the topic to pick one.")
                    case .group: Text("A chat with several people.")
                    }
                }
                Section("To") {
                    ForEach(model.recipients) { user in
                        HStack(spacing: BFSpacing._3) {
                            RQAvatar(urlString: user.profileImage, size: 24)
                            Text(user.name).font(RQFont.body)
                            Spacer()
                            Button { model.remove(user) } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Remove \(user.name)")
                        }
                    }
                    TextField("Search people", text: $model.searchText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        // Return picks the top match (as Enter does on the web).
                        .onSubmit {
                            if let first = model.matches.first { model.add(first) }
                        }
                    if model.isSearching && model.matches.isEmpty {
                        ProgressView()
                    }
                    ForEach(model.matches) { user in
                        Button { model.add(user) } label: {
                            HStack(spacing: BFSpacing._3) {
                                RQAvatar(urlString: user.profileImage, size: 24)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(user.name).font(RQFont.body).foregroundStyle(.primary)
                                    if !user.email.isEmpty {
                                        Text(user.email).font(RQFont.meta).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }

                Section {
                    TextField("Topic (optional)", text: $model.topic)
                        .onSubmit(sendNew)
                    ForEach(model.requestMatches) { request in
                        Button { model.attach(request) } label: {
                            HStack(spacing: BFSpacing._2) {
                                Text(request.requestNumber).font(RQFont.number).foregroundStyle(.secondary)
                                Text(request.title).font(RQFont.body).foregroundStyle(.primary).lineLimit(1)
                            }
                        }
                        .accessibilityIdentifier("messages.new.requestMatch")
                    }
                    if let request = model.changeRequest {
                        Label("\(request.requestNumber) \(request.title)", systemImage: "link")
                            .font(RQFont.meta)
                            .foregroundStyle(.secondary)
                    }
                } footer: {
                    Text("Type # to attach a change request: yours first, then a search.")
                }

                Section("Message") {
                    TextField("Write a message", text: $model.message, axis: .vertical)
                        .lineLimit(3...8)
                        .formMultilineField()
                }

                if let error = model.error {
                    Section { Text(error).foregroundStyle(.red).font(RQFont.meta) }
                }
            }
            .navigationTitle("New message")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(action: sendNew) {
                        if model.isSending { ProgressView() } else { Text("Send") }
                    }
                    .disabled(!model.canSend)
                }
            }
            // Debounced: a fresh search 300 ms after typing stops (and once on open).
            .task(id: model.searchText) {
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
                await model.search()
            }
        }
    }
}

// MARK: - Conversation

private struct MessageThreadScreen: View {
    @StateObject private var model: ConversationViewModel
    @State private var showFileImporter = false
    @State private var openError: String?

    init(model: ConversationViewModel) {
        _model = StateObject(wrappedValue: model)
    }

    /// While the conversation is open, new messages are picked up this often (the web app
    /// streams them; polling keeps this screen simple).
    private static let refreshInterval: Duration = .seconds(10)

    /// Same reading column as the AI chat (ChatView.maxChatWidth), so a wide Mac window
    /// doesn't push bubbles to its far edges.
    private static let columnWidth: CGFloat = 800

    private var others: [RQParticipant] { model.conversation.others(excluding: model.currentUserId) }

    private var title: String { model.conversation.title(excluding: model.currentUserId) }

    var body: some View {
        VStack(spacing: 0) {
            header
            messageList
            composer
        }
        .background(BFColor.surfaceCanvas)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await model.load()
            // Live while the stream lasts; polling when it isn't available or drops.
            await model.listen()
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.refreshInterval)
                guard !Task.isCancelled else { break }
                await model.refreshLatest()
            }
        }
    }

    /// Who the conversation is with; the inline navigation title alone is easy to miss
    /// (and Mac Catalyst hides window titles).
    private var header: some View {
        HStack(spacing: BFSpacing._3) {
            RQAvatar(urlString: others.first?.profileImage, size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(RQFont.rowTitle)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                let names = others.map(\.name).filter { !$0.isEmpty }
                if !names.isEmpty, !model.conversation.topic.isEmpty {
                    Text(names.joined(separator: ", "))
                        .font(RQFont.meta)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, BFSpacing._4)
        .padding(.vertical, BFSpacing._3)
        .frame(maxWidth: Self.columnWidth)
        .frame(maxWidth: .infinity)
        .overlay(alignment: .bottom) { BFHairline() }
    }

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: BFSpacing._2) {
                    if model.hasEarlier {
                        Button {
                            Task { await model.loadEarlier() }
                        } label: {
                            if model.isLoadingEarlier {
                                ProgressView()
                            } else {
                                Text("Load earlier messages").font(RQFont.meta)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, BFSpacing._2)
                    }
                    if model.isLoading && model.messages.isEmpty {
                        ProgressView().frame(maxWidth: .infinity).padding(.top, BFSpacing._4)
                    }
                    if let error = model.error {
                        InlineErrorBanner(message: error) { Task { await model.load() } }
                    }
                    ForEach(Array(model.messages.enumerated()), id: \.element.id) { index, message in
                        MessageBubble(message: message, isMine: model.isMine(message),
                                      showsSender: model.startsGroup(at: index)) { attachment in
                            open(attachment)
                        }
                        .id(message.id)
                    }
                }
                .padding(BFSpacing._4)
                .frame(maxWidth: Self.columnWidth)
                .frame(maxWidth: .infinity)
            }
            .onChange(of: model.messages.last?.id) { _, lastId in
                guard let lastId else { return }
                withAnimation { proxy.scrollTo(lastId, anchor: .bottom) }
            }
        }
    }

    private func open(_ attachment: RQAttachment) {
        Task {
            do {
                let file = try await model.download(attachment)
                await ShareSheetPresenter.present(data: file.data, fileName: file.fileName)
            } catch {
                openError = error.localizedDescription
            }
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: BFSpacing._2) {
            if !model.pendingAttachments.isEmpty || model.isUploadingAttachment {
                pendingChips
            }
            composerRow
        }
        .padding(BFSpacing._3)
        .frame(maxWidth: Self.columnWidth)
        .frame(maxWidth: .infinity)
        .overlay(alignment: .top) { BFHairline() }
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.item]) { result in
            guard case .success(let url) = result else { return }
            Task {
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                await model.attach(fileURL: url)
            }
        }
        .alert("Couldn't open that attachment", isPresented: .constant(openError != nil)) {
            Button("OK") { openError = nil }
        } message: {
            Text(openError ?? "")
        }
    }

    private var pendingChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: BFSpacing._2) {
                ForEach(model.pendingAttachments) { attachment in
                    HStack(spacing: 4) {
                        Image(systemName: "paperclip")
                        Text(attachment.fileName).lineLimit(1)
                        Button {
                            model.removePending(attachment)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove \(attachment.fileName)")
                    }
                    .font(RQFont.meta)
                    .padding(.horizontal, BFSpacing._2)
                    .padding(.vertical, 4)
                    .background(BFColor.surfaceSunken, in: Capsule())
                }
                if model.isUploadingAttachment {
                    ProgressView().controlSize(.small)
                }
            }
        }
    }

    private var composerRow: some View {
        HStack(alignment: .bottom, spacing: BFSpacing._2) {
            Button {
                showFileImporter = true
            } label: {
                Image(systemName: "paperclip")
                    .font(.system(size: 18))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .disabled(!model.canAttach)
            .accessibilityLabel("Attach a file")
            .accessibilityIdentifier("requests.message.attach")
            .bfPointerHover()
            TextField("Write a message", text: $model.draft, axis: .vertical)
                .font(RQFont.body)
                .lineLimit(1...5)
                .textFieldStyle(.plain)
                .padding(.horizontal, BFSpacing._3)
                .padding(.vertical, BFSpacing._2)
                .background(BFColor.surfaceSunken, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .onSubmit { Task { await model.send() } }
                // A hardware keyboard's Return sends; Shift+Return starts a new line (as on
                // the web). The on-screen keyboard's Return still adds a line.
                .onKeyPress(.return, phases: .down) { press in
                    guard !press.modifiers.contains(.shift) else { return .ignored }
                    Task { await model.send() }
                    return .handled
                }
            Button {
                Task { await model.send() }
            } label: {
                if model.isSending {
                    ProgressView()
                } else {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 28))
                }
            }
            .buttonStyle(.plain)
            .foregroundStyle(model.canSend ? BFColor.primary : Color.secondary)
            .disabled(!model.canSend)
            .accessibilityLabel("Send")
        }
    }
}

private struct MessageBubble: View {
    let message: RQMessage
    let isMine: Bool
    /// The first of consecutive messages from one sender shows their name and avatar.
    var showsSender = true
    let onOpen: (RQAttachment) -> Void

    var body: some View {
        HStack(alignment: .bottom, spacing: BFSpacing._2) {
            if isMine { Spacer(minLength: 48) } else if showsSender {
                RQAvatar(urlString: message.sender?.profileImage, size: 24)
            } else {
                Color.clear.frame(width: 24, height: 1)
            }
            VStack(alignment: isMine ? .trailing : .leading, spacing: 4) {
                if !isMine, showsSender, let name = message.sender?.name, !name.isEmpty {
                    Text(name).font(RQFont.meta).foregroundStyle(.secondary)
                }
                if !message.text.isEmpty {
                    Text(message.text)
                        .font(RQFont.body)
                        .foregroundStyle(isMine ? Color.white : Color.primary)
                        .textSelection(.enabled)
                        .padding(.horizontal, BFSpacing._3)
                        .padding(.vertical, BFSpacing._2)
                        .background(isMine ? BFColor.primary : BFColor.surfaceSunken,
                                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        // Long messages wrap at a readable width, as the AI chat's bubbles do.
                        .frame(maxWidth: 560, alignment: isMine ? .trailing : .leading)
                }
                ForEach(message.attachments) { attachment in
                    Button {
                        onOpen(attachment)
                    } label: {
                        Label(attachment.fileName, systemImage: "paperclip")
                            .font(RQFont.meta)
                            .lineLimit(1)
                            .padding(.horizontal, BFSpacing._3)
                            .padding(.vertical, 6)
                            .background(BFColor.surfaceSunken, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("requests.message.attachment")
                    .bfPointerHover()
                }
                if message.isLocal {
                    Text("Sending…")
                        .font(RQFont.meta)
                        .foregroundStyle(.tertiary)
                } else if let date = message.createdAt {
                    Text(date.formatted(date: .abbreviated, time: .shortened))
                        .font(RQFont.meta)
                        .foregroundStyle(.tertiary)
                }
            }
            if !isMine { Spacer(minLength: 48) }
        }
        .opacity(message.isLocal ? 0.6 : 1)
        .frame(maxWidth: .infinity, alignment: isMine ? .trailing : .leading)
    }
}
