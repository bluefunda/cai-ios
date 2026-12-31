import Foundation

// MARK: - Messages (discussions)
// The same conversations the BlueRequests web app's Messages screen shows, from the same
// trm-gw routes (trm-bff → trm-backend over NATS):
//   GET  /users/{userId}/conversations                     → RQConversationsResponse
//   GET  /conversations/{id}/messages?lastMessageTimestamp=&batchSize=  → RQConversationHistory
//   POST /discussions/{id}/messages                        ← RQNewMessage
//   PUT  /discussions/{id}/seen                            ← RQMarkSeen
// trm-backend v2 sends `conversationId`; responses from before v2 used `ConversationId`,
// so both are read.

/// A participant or message sender (trm-backend's model.User, trimmed to what's shown).
struct RQParticipant: Identifiable, Decodable, Hashable {
    let id: String
    let name: String
    let profileImage: String?

    private enum CodingKeys: String, CodingKey { case id, name, profileImage }

    init(id: String, name: String, profileImage: String?) {
        self.id = id
        self.name = name
        self.profileImage = profileImage
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? ""
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
        profileImage = (try? c.decode(String.self, forKey: .profileImage)).flatMap { $0.isEmpty ? nil : $0 }
    }
}

struct RQMessage: Identifiable, Decodable, Hashable {
    let id: Int
    let senderId: String
    let text: String
    let createdAt: Date?
    /// The timestamp exactly as the backend sent it — paging sends it back as
    /// `lastMessageTimestamp`, so it isn't re-formatted.
    let createdAtRaw: String?
    let sender: RQParticipant?
    /// Files sent with the message (`[{id, fileName}]`), downloaded like comment attachments.
    var attachments: [RQAttachment] = []

    private enum CodingKeys: String, CodingKey {
        case id, senderId, message, createdAt, attachments
        case sender = "SenderInfo"
    }

    /// Shown the moment it's sent, before the server has saved it (a negative id): trm-bff
    /// publishes it on NATS and answers before trm-backend stores it.
    var isLocal: Bool { id < 0 }

    init(id: Int, senderId: String, text: String, createdAtRaw: String?, sender: RQParticipant?,
         attachments: [RQAttachment] = []) {
        self.id = id
        self.senderId = senderId
        self.text = text
        self.createdAtRaw = createdAtRaw
        self.createdAt = createdAtRaw.flatMap { Date.fromISO8601($0) }
        self.sender = sender
        self.attachments = attachments
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(Int.self, forKey: .id)) ?? 0
        senderId = (try? c.decode(String.self, forKey: .senderId)) ?? ""
        text = (try? c.decode(String.self, forKey: .message)) ?? ""
        createdAtRaw = try? c.decode(String.self, forKey: .createdAt)
        // COALESCEd NULLs arrive as Go's zero time (year 1) — treat as unknown.
        createdAt = createdAtRaw.flatMap { Date.fromISO8601($0) }.flatMap { $0.timeIntervalSince1970 > 0 ? $0 : nil }
        sender = try? c.decode(RQParticipant.self, forKey: .sender)
        attachments = ((try? c.decodeIfPresent([RQAttachment].self, forKey: .attachments)) ?? nil) ?? []
    }
}

/// What a conversation is (CR 131): a direct chat between two people (opening it again
/// reopens the pair's chat), a request chat tagged with its change request, or a group.
enum ConversationKind: String, CaseIterable, Identifiable {
    case direct, cr, group
    var id: String { rawValue }
    var title: String {
        switch self {
        case .direct: return "Direct"
        case .cr: return "Request"
        case .group: return "Group"
        }
    }
}

struct RQConversation: Identifiable, Decodable, Hashable {
    let id: String
    let topic: String
    let isGroup: Bool
    let lastMessage: RQMessage?
    let participants: [RQParticipant]
    var unreadCount: Int
    var kind: ConversationKind = .direct
    /// The change request it's about: the backend's attached request, else a `#123` in the topic.
    var changeRequestId: Int?
    var changeRequestNumber: String?
    var changeRequestTitle: String?

    private enum CodingKeys: String, CodingKey {
        case conversationId, legacyConversationId = "ConversationId"
        case topic, isGroup, participants, kind, changeRequestId, legacyChangeRequestId = "ChangeRequestId"
        case changeRequestInfo
        case lastMessage = "lastMessageInfo"
        case unreadCount = "UnreadMessageCount"
    }

    private struct ChangeRequestInfo: Decodable {
        let id: Int?
        let requestId: String?
        let shortDescription: String?
    }

    init(id: String, topic: String, isGroup: Bool, lastMessage: RQMessage?,
         participants: [RQParticipant], unreadCount: Int) {
        self.id = id
        self.topic = topic
        self.isGroup = isGroup
        self.lastMessage = lastMessage
        self.participants = participants
        self.unreadCount = unreadCount
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .conversationId))
            ?? (try? c.decode(String.self, forKey: .legacyConversationId)) ?? ""
        topic = (try? c.decode(String.self, forKey: .topic)) ?? ""
        isGroup = (try? c.decode(Bool.self, forKey: .isGroup)) ?? false
        lastMessage = try? c.decode(RQMessage.self, forKey: .lastMessage)
        participants = (try? c.decode([RQParticipant].self, forKey: .participants)) ?? []
        unreadCount = (try? c.decode(Int.self, forKey: .unreadCount)) ?? 0
        let info = (try? c.decodeIfPresent(ChangeRequestInfo.self, forKey: .changeRequestInfo)) ?? nil
        changeRequestId = info?.id ?? ((try? c.decodeIfPresent(Int.self, forKey: .changeRequestId)) ?? nil)
            ?? ((try? c.decodeIfPresent(Int.self, forKey: .legacyChangeRequestId)) ?? nil)
            ?? RQNewConversation.changeRequestId(inTopic: topic)
        if let info, let crId = info.id {
            changeRequestNumber = info.requestId.flatMap { $0.isEmpty ? nil : $0 } ?? String(crId)
            changeRequestTitle = info.shortDescription.flatMap { $0.isEmpty ? nil : $0 }
        }
        let rawKind = (try? c.decodeIfPresent(String.self, forKey: .kind)) ?? nil
        kind = rawKind.flatMap(ConversationKind.init(rawValue:)) ?? (info?.id != nil ? .cr : isGroup ? .group : .direct)
    }

    /// A direct chat is the other person's name; a request chat without a topic its request's
    /// title; a group its topic, else the people in it.
    func title(excluding userId: String?) -> String {
        let names = others(excluding: userId).map(\.name).filter { !$0.isEmpty }
        if kind == .direct, let other = names.first { return other }
        if kind == .cr, topic.isEmpty, let title = changeRequestTitle { return title }
        if !topic.isEmpty { return topic }
        return names.isEmpty ? "Conversation" : names.joined(separator: ", ")
    }

    func matches(_ query: String) -> Bool {
        guard !query.isEmpty else { return true }
        return topic.lowercased().contains(query)
            || (changeRequestTitle ?? "").lowercased().contains(query)
            || (changeRequestNumber ?? "").lowercased().contains(query)
            || participants.contains { $0.name.lowercased().contains(query) }
    }

    /// Everyone but the signed-in user, for the row's avatars and title fallback.
    func others(excluding userId: String?) -> [RQParticipant] {
        participants.filter { $0.id != userId }
    }
}

/// `{"UserConversations": {"discussionsInfo": [...]}}` — either level may be missing for a
/// user with no conversations.
struct RQConversationsResponse: Decodable, EmptyDecodableResponse {
    let conversations: [RQConversation]

    static var empty: Self { .init(conversations: []) }

    private enum CodingKeys: String, CodingKey { case userConversations = "UserConversations" }
    private enum InnerKeys: String, CodingKey { case discussionsInfo }

    init(conversations: [RQConversation]) { self.conversations = conversations }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let inner = try? c.nestedContainer(keyedBy: InnerKeys.self, forKey: .userConversations)
        conversations = (try? inner?.decode([RQConversation].self, forKey: .discussionsInfo)) ?? []
    }
}

/// `{"conversationId": "…", "discussionDetail": {…, "Messages": [...]}}`.
struct RQConversationHistory: Decodable, EmptyDecodableResponse {
    let messages: [RQMessage]

    static var empty: Self { .init(messages: []) }

    private enum CodingKeys: String, CodingKey { case discussionDetail }
    private enum DetailKeys: String, CodingKey { case messages = "Messages" }

    init(messages: [RQMessage]) { self.messages = messages }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let detail = try? c.nestedContainer(keyedBy: DetailKeys.self, forKey: .discussionDetail)
        messages = (try? detail?.decode([RQMessage].self, forKey: .messages)) ?? []
    }
}

/// The web app's send payload (messageChatbox.js).
struct RQNewMessage: Encodable {
    let senderId: String
    let message: String
    let createdAt: String
    let mentions: [String]
    /// `{id, fileName}` of files already uploaded, as the web's chat box sends them.
    let attachments: [CommentAttachmentRef]
    let conversationId: String
}

/// POST /discussions, as trm's createNewChat.js sends it. `userIDs` includes the creator.
/// A `#123` in the topic links the conversation to change request 123.
struct RQNewConversation: Encodable {
    let userIDs: [String]
    let creatorId: String
    let topic: String
    let changeRequestId: Int?
    var kind: String?

    static func changeRequestId(inTopic topic: String) -> Int? {
        guard let match = topic.firstMatch(of: /#(\d+)/) else { return nil }
        return Int(match.1)
    }
}

/// POST /discussions' reply. The id's wire type isn't confirmed, so either is accepted.
struct RQCreatedConversation: Decodable {
    let conversationId: String

    private enum CodingKeys: String, CodingKey { case conversationId }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let number = try? container.decode(Int.self, forKey: .conversationId) {
            conversationId = String(number)
        } else {
            conversationId = try container.decode(String.self, forKey: .conversationId)
        }
    }
}

struct RQMarkSeen: Encodable {
    let userId: String
    let conversationId: String
}
