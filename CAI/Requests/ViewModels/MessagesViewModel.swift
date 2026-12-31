import Foundation

// MARK: - Messages List

@MainActor
final class MessagesListViewModel: ObservableObject {
    @Published private(set) var conversations: [RQConversation] = []
    @Published private(set) var isLoading = false
    /// True once a load has finished — see TeamsListViewModel.hasLoaded.
    @Published private(set) var hasLoaded = false
    @Published var searchText = ""
    @Published var error: String?

    let service: MessagesServicing
    let currentUserId: String?
    /// Uploads and opens message attachments — the same file store as comment attachments.
    let attachmentService: AttachmentServicing?

    init(service: MessagesServicing, currentUserId: String?, attachmentService: AttachmentServicing? = nil) {
        self.service = service
        self.currentUserId = currentUserId
        self.attachmentService = attachmentService
    }

    var filteredConversations: [RQConversation] {
        let query = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        return conversations.filter { $0.matches(query) }
    }

    // MARK: Row actions (···)

    func markRead(_ conversation: RQConversation) async {
        clearUnread(conversationId: conversation.id)
        try? await service.markSeen(conversationId: conversation.id)
    }

    /// Hides every message up to now, for this user only; the others keep theirs.
    func clearHistory(_ conversation: RQConversation) async {
        do {
            try await service.clearHistory(conversationId: conversation.id)
            await refreshQuietly()
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Removes the chat from this user's list; a new message brings it back.
    func delete(_ conversation: RQConversation) async {
        do {
            try await service.deleteConversation(conversationId: conversation.id)
            conversations.removeAll { $0.id == conversation.id }
        } catch {
            self.error = error.localizedDescription
        }
    }

    func loadIfNeeded() async {
        guard !hasLoaded, !isLoading else { return }
        await load()
    }

    func load() async {
        isLoading = true
        error = nil
        do {
            let loaded = try await service.listConversations()
            conversations = loaded.sorted { lhs, rhs in
                let left: Date = lhs.lastMessage?.createdAt ?? .distantPast
                let right: Date = rhs.lastMessage?.createdAt ?? .distantPast
                return left > right
            }
        } catch {
            self.error = error.localizedDescription
        }
        isLoading = false
        hasLoaded = true
    }

    /// How often the list re-reads itself while it's on screen (as on the web).
    static let refreshInterval: Duration = .seconds(5)

    /// Conversations with unread messages, for the Messages badge (as Slack and Teams
    /// badge it): three unread messages from one person count as 1.
    var unreadConversationCount: Int { unreadConversationIds.count }
    var unreadConversationIds: Set<String> { Set(conversations.filter { $0.unreadCount > 0 }.map(\.id)) }

    /// A conversation just opened: its row's unread count clears at once (the server records
    /// the read a moment later).
    func clearUnread(conversationId: String) {
        guard let index = conversations.firstIndex(where: { $0.id == conversationId }),
              conversations[index].unreadCount > 0 else { return }
        conversations[index].unreadCount = 0
    }

    /// Re-reads the list without a loading state, so new conversations and unread counts
    /// show up while it stays open; a failure keeps what's shown.
    func refreshQuietly() async {
        guard hasLoaded, !isLoading, let loaded = try? await service.listConversations() else { return }
        conversations = loaded.sorted { lhs, rhs in
            let left: Date = lhs.lastMessage?.createdAt ?? .distantPast
            let right: Date = rhs.lastMessage?.createdAt ?? .distantPast
            return left > right
        }
    }

    func makeConversationModel(for conversation: RQConversation) -> ConversationViewModel {
        ConversationViewModel(conversation: conversation, service: service, currentUserId: currentUserId,
                              attachmentService: attachmentService)
    }
}

// MARK: - New Conversation

/// The web's New message drawer (createNewChat.js): pick recipients from the tenant's
/// users, a topic, and a first message. Like the web, every user is loaded once and the
/// typed name is matched here: asking the server for `name=…&status=active` found no one
/// in production.
@MainActor
final class NewConversationViewModel: ObservableObject {
    @Published var searchText = ""
    @Published private(set) var matches: [RQAdminUser] = []
    @Published private(set) var recipients: [RQAdminUser] = []
    @Published var topic = "" {
        didSet { refreshRequestMatches() }
    }
    @Published var message = ""
    /// Direct (one person; the pair's existing chat reopens), Request or Group.
    @Published var kind: ConversationKind = .direct
    /// The change request a Request chat is about.
    @Published private(set) var changeRequest: ChangeRequest?
    /// Requests matching the text after `#` in the topic: the user's own first.
    @Published private(set) var requestMatches: [ChangeRequest] = []
    @Published private(set) var isSearching = false
    @Published private(set) var isSending = false
    @Published var error: String?

    /// Set once POST /discussions succeeds, so a retry after the first message fails
    /// re-sends only the message instead of creating a second conversation.
    @Published private(set) var createdConversationId: String?

    private let messagesService: MessagesServicing
    private let searchUsers: (String) async throws -> [RQAdminUser]
    private let currentUserId: String?
    /// Everyone, loaded on the first search.
    private var everyone: [RQAdminUser]?
    static let matchLimit = 50

    private let searchRequests: ((String) async -> [ChangeRequest])?
    private var requestSearch: Task<Void, Never>?

    init(messagesService: MessagesServicing,
         searchUsers: @escaping (String) async throws -> [RQAdminUser],
         currentUserId: String?,
         searchRequests: ((String) async -> [ChangeRequest])? = nil) {
        self.messagesService = messagesService
        self.searchUsers = searchUsers
        self.currentUserId = currentUserId
        self.searchRequests = searchRequests
    }

    var canSend: Bool {
        !isSending && !recipients.isEmpty
            && !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (kind != .direct || recipients.count == 1)
            && (kind != .cr || linkedRequestId != nil)
    }

    /// The picked request, else a `#123` typed in the topic.
    var linkedRequestId: Int? {
        changeRequest.flatMap { Int($0.id) } ?? RQNewConversation.changeRequestId(inTopic: topic)
    }

    /// The text after the last `#` while it isn't a request number yet.
    nonisolated static func hashQuery(in topic: String) -> String? {
        guard let range = topic.range(of: "#", options: .backwards) else { return nil }
        let query = String(topic[range.upperBound...])
        guard !query.contains(" "), Int(query) == nil else { return nil }
        return query
    }

    private func refreshRequestMatches() {
        requestSearch?.cancel()
        guard let searchRequests, let query = Self.hashQuery(in: topic) else {
            requestMatches = []
            return
        }
        requestSearch = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            let found = await searchRequests(query)
            guard !Task.isCancelled else { return }
            self?.requestMatches = found
        }
    }

    /// Attaches a request picked from the `#` suggestions: the `#query` becomes `#<id>`.
    func attach(_ request: ChangeRequest) {
        changeRequest = request
        if let range = topic.range(of: "#", options: .backwards) {
            topic = String(topic[..<range.lowerBound]) + "#\(request.id)"
        }
        if kind == .direct { kind = .cr }
        requestMatches = []
    }

    /// Active users whose name or email contains `searchText` (everyone when it's empty),
    /// minus the current user and anyone already added. Relies on trm-backend-go
    /// migration 0009, which marks users from before the `status` column (stored null,
    /// sent as false) active; deactivating a user writes false.
    func search() async {
        isSearching = true
        defer { isSearching = false }
        do {
            if everyone == nil { everyone = try await searchUsers("") }
            refreshMatches()
            error = nil
        } catch is CancellationError {
            return
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func refreshMatches() {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        let chosen = Set(recipients.map(\.id))
        let found = (everyone ?? []).filter { user in
            user.isActive && user.id != currentUserId && !chosen.contains(user.id)
                && (query.isEmpty || user.name.localizedCaseInsensitiveContains(query)
                    || user.email.localizedCaseInsensitiveContains(query))
        }
        matches = Array(found.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            .prefix(Self.matchLimit))
    }

    func add(_ user: RQAdminUser) {
        guard !recipients.contains(user) else { return }
        recipients.append(user)
        matches.removeAll { $0.id == user.id }
    }

    /// Recipients can't change once the conversation exists (only the message is retried).
    func remove(_ user: RQAdminUser) {
        guard createdConversationId == nil else { return }
        recipients.removeAll { $0.id == user.id }
    }

    /// The new conversation's id, or nil (with `error` set) if it couldn't be created.
    func send() async -> String? {
        guard canSend else { return nil }
        isSending = true
        error = nil
        defer { isSending = false }
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let conversationId: String
            if let existing = createdConversationId {
                conversationId = existing
            } else {
                conversationId = try await messagesService.createConversation(
                    topic: title.isEmpty ? String(text.prefix(80)) : title,
                    recipientIds: recipients.map(\.id),
                    kind: kind,
                    changeRequestId: kind == .cr ? linkedRequestId : nil
                )
                createdConversationId = conversationId
            }
            try await messagesService.send(text, conversationId: conversationId)
            return conversationId
        } catch {
            self.error = createdConversationId == nil
                ? error.localizedDescription
                : "The conversation was created but the message didn't send. Press Send to try again."
            return nil
        }
    }
}

// MARK: - Conversation

@MainActor
final class ConversationViewModel: ObservableObject {
    @Published private(set) var messages: [RQMessage] = []
    @Published private(set) var isLoading = false
    @Published private(set) var isLoadingEarlier = false
    @Published private(set) var hasEarlier = false
    @Published private(set) var isSending = false
    @Published var draft = ""
    @Published var error: String?
    /// Uploaded and waiting to go with the next message, as the web's chat box holds them.
    @Published private(set) var pendingAttachments: [RQAttachment] = []
    @Published private(set) var isUploadingAttachment = false

    let conversation: RQConversation
    let currentUserId: String?
    private let service: MessagesServicing
    private let attachmentService: AttachmentServicing?

    static let batchSize = 30

    init(conversation: RQConversation, service: MessagesServicing, currentUserId: String?,
         attachmentService: AttachmentServicing? = nil) {
        self.conversation = conversation
        self.service = service
        self.currentUserId = currentUserId
        self.attachmentService = attachmentService
    }

    var canAttach: Bool { attachmentService != nil && !isUploadingAttachment && !isSending }

    var canSend: Bool {
        !isSending && !isUploadingAttachment
            && (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !pendingAttachments.isEmpty)
    }

    func attach(fileURL: URL) async {
        guard let attachmentService else { return }
        isUploadingAttachment = true
        defer { isUploadingAttachment = false }
        do {
            pendingAttachments.append(try await attachmentService.upload(fileURL: fileURL))
        } catch {
            self.error = error.localizedDescription
        }
    }

    func removePending(_ attachment: RQAttachment) {
        pendingAttachments.removeAll { $0.id == attachment.id }
    }

    func download(_ attachment: RQAttachment) async throws -> (data: Data, mimeType: String?, fileName: String) {
        guard let attachmentService else { throw RequestsAPIError.invalidURL }
        return try await attachmentService.download(id: attachment.id)
    }

    func isMine(_ message: RQMessage) -> Bool {
        message.senderId == currentUserId
    }

    /// The latest page, then marks the conversation seen (as the web app does on open).
    func load() async {
        isLoading = true
        error = nil
        do {
            let page = try await service.messages(conversationId: conversation.id, before: nil,
                                                 batchSize: Self.batchSize)
            merge(page)
            hasEarlier = page.count >= Self.batchSize
        } catch {
            self.error = error.localizedDescription
        }
        isLoading = false
        try? await service.markSeen(conversationId: conversation.id)
    }

    /// The page before the oldest message shown.
    func loadEarlier() async {
        guard hasEarlier, !isLoadingEarlier, let oldest = messages.first?.createdAtRaw else { return }
        isLoadingEarlier = true
        do {
            let countBefore = messages.count
            let page = try await service.messages(conversationId: conversation.id, before: oldest,
                                                 batchSize: Self.batchSize)
            merge(page)
            hasEarlier = messages.count > countBefore && page.count >= Self.batchSize
        } catch {
            self.error = error.localizedDescription
        }
        isLoadingEarlier = false
    }

    /// New messages since the latest one shown — after sending, and while the screen is open.
    /// Follows the conversation's live stream, fetching the latest messages on each event.
    /// Returns when the stream ends or fails (the screen then polls).
    func listen() async {
        do {
            for try await _ in service.events(conversationId: conversation.id) {
                await refreshLatest()
            }
        } catch {
            // Dropped or not available: polling takes over.
        }
    }

    /// Whether a message starts a run from its sender: the name and avatar show only on the
    /// first of consecutive messages from one person within five minutes.
    func startsGroup(at index: Int) -> Bool {
        guard index > 0, index < messages.count else { return true }
        let previous = messages[index - 1], message = messages[index]
        guard previous.senderId == message.senderId else { return true }
        guard let before = previous.createdAt, let now = message.createdAt else { return false }
        return now.timeIntervalSince(before) > 300
    }

    func refreshLatest() async {
        guard let page = try? await service.messages(conversationId: conversation.id, before: nil,
                                                    batchSize: Self.batchSize) else { return }
        let countBefore = messages.count
        merge(page)
        if messages.count > countBefore {
            try? await service.markSeen(conversationId: conversation.id)
        }
    }

    /// After sending, the latest page is re-read after these waits until the saved copy of
    /// the message replaces the local one.
    var confirmDelays: [Duration] = [.zero, .milliseconds(400), .milliseconds(1200), .seconds(3)]
    private var nextLocalId = -1

    /// Shown at once and the box cleared, then sent (as on the web). A failed send takes it
    /// back out and restores the draft.
    func send() async {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSend else { return }
        let attachments = pendingAttachments
        let local = RQMessage(id: nextLocalId, senderId: currentUserId ?? "", text: text,
                              createdAtRaw: ISO8601DateFormatter().string(from: Date()), sender: nil,
                              attachments: attachments)
        nextLocalId -= 1
        messages.append(local)
        draft = ""
        pendingAttachments = []
        isSending = true
        error = nil
        do {
            try await service.send(text, attachments: attachments, conversationId: conversation.id)
            isSending = false
            for wait in confirmDelays {
                try? await Task.sleep(for: wait)
                await refreshLatest()
                if !messages.contains(where: { $0.id == local.id }) { break }
            }
        } catch {
            messages.removeAll { $0.id == local.id }
            draft = text
            pendingAttachments = attachments
            self.error = error.localizedDescription
            isSending = false
        }
    }

    /// Pages overlap — the backend's page is inclusive of its boundary timestamp — so messages
    /// are merged by id and kept oldest first (trm#155's duplicates came from appending).
    /// A local message is dropped once the server has the same one: same sender and
    /// text, sent within a couple of minutes of it.
    private func merge(_ page: [RQMessage]) {
        var byId = Dictionary(messages.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for message in page { byId[message.id] = message }
        let saved = byId.values.filter { !$0.isLocal }
        for local in byId.values where local.isLocal {
            let confirmed = saved.contains { s in
                s.senderId == local.senderId && s.text == local.text
                    && abs((s.createdAt ?? .distantPast).timeIntervalSince(local.createdAt ?? .distantPast)) < 120
            }
            if confirmed { byId[local.id] = nil }
        }
        messages = byId.values.sorted { lhs, rhs in
            let left: Date = lhs.createdAt ?? .distantPast
            let right: Date = rhs.createdAt ?? .distantPast
            return left == right ? lhs.id < rhs.id : left < right
        }
    }
}
