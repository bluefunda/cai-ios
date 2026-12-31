import Foundation

// MARK: - LLM Models (/models)

/// Flexible container for /models response.
/// Backend returns {"llmInfo": [{name, label, modelId}]} or {"llmModels": [...]}
/// or legacy {"models": [...]} or a flat array.
struct ModelsResponse: Codable {
    let models: [LLMModelDTO]

    init(from decoder: Decoder) throws {
        if let container = try? decoder.container(keyedBy: CodingKeys.self) {
            if let m = try? container.decode([LLMModelDTO].self, forKey: .llmInfo)   { self.models = m; return }
            if let m = try? container.decode([LLMModelDTO].self, forKey: .llmModels) { self.models = m; return }
            if let m = try? container.decode([LLMModelDTO].self, forKey: .models)    { self.models = m; return }
        }
        let container = try decoder.singleValueContainer()
        self.models = try container.decode([LLMModelDTO].self)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(models, forKey: .models)
    }

    enum CodingKeys: String, CodingKey {
        case models, llmInfo, llmModels
    }
}

/// Backend format: {name: "deepseek", label: "DeepSeek", modelId: 1}
/// Legacy iOS format: {id: "deepseek", name: "DeepSeek", provider: "..."}
struct LLMModelDTO: Codable, Identifiable {
    let id: String       // alias sent to backend
    let name: String     // display name
    let provider: String?
    let description: String?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawId    = try? c.decode(String.self, forKey: .id)
        let rawName  = try? c.decode(String.self, forKey: .name)
        let rawLabel = try? c.decode(String.self, forKey: .label)

        if rawId == nil, let alias = rawName {
            // Backend format: name is the alias/ID, label is the display name
            self.id   = alias
            self.name = rawLabel.flatMap { $0.isEmpty ? nil : $0 } ?? alias.capitalized
        } else {
            // Legacy format: id and name are already separated
            self.id   = rawId ?? rawName ?? UUID().uuidString
            self.name = rawLabel ?? rawName ?? ""
        }
        self.provider    = try? c.decode(String.self, forKey: .provider)
        self.description = try? c.decode(String.self, forKey: .description)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id,   forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(provider,    forKey: .provider)
        try c.encodeIfPresent(description, forKey: .description)
    }

    enum CodingKeys: String, CodingKey {
        case id, name, label, provider, description
    }
}

// MARK: - Chats (/chats)

struct ChatSummaryDTO: Codable, Identifiable {
    let id: String
    let title: String?
    let firstMessage: String?
    let model: String?
    let createdAt: String?
    let updatedAt: String?
    let messageCount: Int?
    let pinned: Bool?

    enum CodingKeys: String, CodingKey {
        case id = "chatId"
        case title = "chatTitle"
        case firstMessage = "firstPrompt"   // BFF field name
        case model
        case createdAt
        case updatedAt
        case messageCount
        case pinned
    }
}

// MARK: - Chat List Page (/chats?paged=true, cai-ios#370/#335)

/// One page of the chat list, newest activity first. `pinnedChats` comes only with the first
/// page (no cursor). `nextCursor` is empty or absent on the last page — absent too from a
/// backend that doesn't page yet, whose response is then read as the complete list.
struct ChatPageResponse: Decodable {
    let chats: [ChatSummaryDTO]
    let pinnedChats: [ChatSummaryDTO]?
    let nextCursor: String?
}

// MARK: - Chat Search (/chats/search, cai-ios#370)

struct ChatSearchResponse: Decodable {
    let results: [ChatSearchResultDTO]
    let nextCursor: String?
}

struct ChatSearchResultDTO: Decodable, Identifiable {
    let id: String
    let title: String?
    /// The matching text with some context either side, on one line.
    let snippet: String
    /// "title" or "message".
    let matchedIn: String
    let lastUpdatedAt: String?
    let pinned: Bool?

    enum CodingKeys: String, CodingKey {
        case id = "chatId"
        case title = "chatTitle"
        case snippet, matchedIn, lastUpdatedAt, pinned
    }
}

// MARK: - Chat Messages (/chats/{id}/messages)

struct ChatMessagesResponse: Codable {
    let messages: [ChatMessageDTO]

    // BFF returns { "chatHistory": [...] } — also handle "messages" and flat arrays.
    init(from decoder: Decoder) throws {
        if let container = try? decoder.container(keyedBy: CodingKeys.self) {
            if let msgs = try? container.decode([ChatMessageDTO].self, forKey: .chatHistory) {
                self.messages = msgs; return
            }
            if let msgs = try? container.decode([ChatMessageDTO].self, forKey: .messages) {
                self.messages = msgs; return
            }
        }
        let container = try decoder.singleValueContainer()
        self.messages = (try? container.decode([ChatMessageDTO].self)) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(messages, forKey: .messages)
    }

    enum CodingKeys: String, CodingKey {
        case chatHistory, messages
    }
}

struct ChatMessageDTO: Codable {
    let id: String?
    let role: String       // "Human", "AI", "user", "assistant"
    let content: String
    let createdAt: String?
    /// Durable reference to a user-attached file, relayed by cai-bff from history.
    let fileUrl: String?
    /// Ready-to-use URL for an LLM-generated file.
    let fileDownloadUrl: String?
    /// Structured reference(s) for LLM-generated files.
    let fileMetadata: [FileMetadataDTO]?
    /// Persona active for this message (bluefunda/cai-ios#207). Optional
    /// since older history predates this field on the backend
    /// (cai-mcp-go#181) — absent means "unknown", not "none".
    let persona: String?
    /// Live "what's happening now" steps captured while this AI_RESPONSE streamed, persisted
    /// server-side by cai-mcp-go. Absent on history predating this field, or on any turn with
    /// no step activity.
    let steps: [MessageStep]?
    /// Wall-clock seconds from the first step to stream end, persisted alongside `steps`.
    let thinkingDurationSeconds: Int?

    enum CodingKeys: String, CodingKey {
        case id, role, content, createdAt, fileUrl, fileDownloadUrl, persona
        case fileMetadata = "file_metadata"
        case steps, thinkingDurationSeconds
    }

    /// Converts web role names ("Human", "AI") to canonical role strings ("user", "assistant")
    var normalizedRoleString: String {
        switch role.lowercased() {
        case "human", "user": return "user"
        case "ai", "assistant": return "assistant"
        case "system": return "system"
        default: return "user"
        }
    }
}

/// Structured, durable reference for a file involved in a chat message —
/// mirrors cai-bff's `FileMetadata` (relayed from cai-llm-router via cai-mcp-go).
struct FileMetadataDTO: Codable, Hashable {
    let originalURL: String?
    let s3Path: String?
    let downloadURL: String?
    let fileName: String?
    let fileSize: Int64?
    let source: String?

    enum CodingKeys: String, CodingKey {
        case originalURL = "original_url"
        case s3Path = "s3_path"
        case downloadURL = "download_url"
        case fileName = "file_name"
        case fileSize = "file_size"
        case source
    }
}

// MARK: - Chat Context (/chats/{id}/context)

struct ChatContextResponse: Codable {
    let context: [ChatContextItemDTO]

    init(from decoder: Decoder) throws {
        if let container = try? decoder.container(keyedBy: CodingKeys.self) {
            // Try both key names used by backend
            if let ctx = try? container.decode([ChatContextItemDTO].self, forKey: .chatContext) {
                self.context = ctx; return
            }
            if let ctx = try? container.decode([ChatContextItemDTO].self, forKey: .context) {
                self.context = ctx; return
            }
        }
        let container = try decoder.singleValueContainer()
        self.context = (try? container.decode([ChatContextItemDTO].self)) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(context, forKey: .context)
    }

    enum CodingKeys: String, CodingKey {
        case chatContext, context
    }
}

struct ChatContextItemDTO: Codable {
    let role: String
    let content: String
}

// MARK: - Title (/chats/{id}/title)

struct TitleResponse: Codable {
    let title: String?

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // Backend may use different key names
        title = (try? container.decode(String.self, forKey: .generatedTitle))
             ?? (try? container.decode(String.self, forKey: .title))
             ?? (try? container.decode(String.self, forKey: .chatTitle))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(title, forKey: .title)
    }

    enum CodingKeys: String, CodingKey {
        case generatedTitle, title, chatTitle
    }
}

// MARK: - User Info (/userinfo)

struct UserInfoDTO: Codable {
    let sub: String
    let email: String?
    let name: String?
    let givenName: String?
    let familyName: String?
    let preferredUsername: String?
    let realmAccess: RealmAccessDTO?

    enum CodingKeys: String, CodingKey {
        case sub, email, name
        case givenName = "given_name"
        case familyName = "family_name"
        case preferredUsername = "preferred_username"
        case realmAccess = "realm_access"
    }
}

struct RealmAccessDTO: Codable {
    let roles: [String]
}

// MARK: - Settings (/settings)

/// Settings are opaque — decode as raw JSON for flexibility.
struct UserSettingsDTO: Codable {
    let raw: [String: AnyCodable]

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        raw = (try? container.decode([String: AnyCodable].self)) ?? [:]
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(raw)
    }

    subscript(key: String) -> AnyCodable? { raw[key] }
}

/// Wrapper that allows encoding/decoding arbitrary JSON values.
struct AnyCodable: Codable {
    let value: Any

    init(_ value: Any) { self.value = value }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let v = try? container.decode(Bool.self) { value = v }
        else if let v = try? container.decode(Int.self) { value = v }
        else if let v = try? container.decode(Double.self) { value = v }
        else if let v = try? container.decode(String.self) { value = v }
        else if let v = try? container.decode([String: AnyCodable].self) { value = v }
        else if let v = try? container.decode([AnyCodable].self) { value = v }
        else { value = NSNull() }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch value {
        case let v as Bool:   try container.encode(v)
        case let v as Int:    try container.encode(v)
        case let v as Double: try container.encode(v)
        case let v as String: try container.encode(v)
        case let v as [String: AnyCodable]: try container.encode(v)
        case let v as [AnyCodable]: try container.encode(v)
        default: try container.encodeNil()
        }
    }
}

// MARK: - Rate Limit (/rate-limit)

struct RateLimitStatsDTO: Codable {
    let planName: String?
    let hourlyTokensUsed: Int?
    let hourlyTokensLimit: Int?
    let weeklyTokensUsed: Int?
    let weeklyTokensLimit: Int?
    /// The session (5h) window's own reset countdown — independent of RateLimitDTO's top-level
    /// resetInSeconds/resetLabel, which track whichever period is primary (weekly). Omitted by
    /// the backend (omitempty) whenever it's genuinely 0, not a staleness signal.
    let hourlyResetSeconds: Int?

    enum CodingKeys: String, CodingKey {
        case planName = "plan_name"
        case hourlyTokensUsed = "hourly_tokens_used"
        case hourlyTokensLimit = "hourly_tokens_limit"
        case weeklyTokensUsed = "weekly_tokens_used"
        case weeklyTokensLimit = "weekly_tokens_limit"
        case hourlyResetSeconds = "hourly_reset_seconds"
    }
}

struct RateLimitDTO: Codable {
    let stats: RateLimitStatsDTO?
    let isBlocked: Bool?
    let blockReason: String?
    let resetInSeconds: Int?
    let resetLabel: String?

    enum CodingKeys: String, CodingKey {
        case stats
        case isBlocked = "is_blocked"
        case blockReason = "block_reason"
        case resetInSeconds = "reset_in_seconds"
        case resetLabel = "reset_label"
    }

    var hourlyUsagePercent: Double {
        guard let used = stats?.hourlyTokensUsed, let limit = stats?.hourlyTokensLimit, limit > 0 else { return 0 }
        return min(Double(used) / Double(limit), 1.0)
    }

    var weeklyUsagePercent: Double {
        guard let used = stats?.weeklyTokensUsed, let limit = stats?.weeklyTokensLimit, limit > 0 else { return 0 }
        return min(Double(used) / Double(limit), 1.0)
    }
}

// MARK: - MCP Servers (/mcp, /mcp/user)

/// Backend returns {"mcpInfo": [{server_id, name, mcp_server_url, ...}]}
// MARK: - Connector OAuth: GitHub (bluefunda/cai-llm-router#345 Phase 2), Figma (bluefunda/infra#54)
// Both answer /oauth/<connector>/status and /authorize with the same shapes.

struct OAuthStatusDTO: Codable {
    let connected: Bool
    let username: String?
}

struct OAuthAuthorizeDTO: Codable {
    let authorizeUrl: String
}

// MARK: - SAP Credentials (ABAPer connector, bluefunda/cai-bff#160)

struct SAPCredentialsStatusDTO: Codable {
    let connected: Bool
    let host: String?
    let client: String?
    let username: String?
}

struct SAPCredentialsConnectRequest: Encodable {
    let host: String
    let client: String
    let username: String
    let password: String
}

// MARK: - OData connection (OData connector — its own system, separate from ABAPer's)

/// cai-bff's one-tap connectors (Apollo.io): the server names the user connected.
struct OneTapConnectorsDTO: Codable {
    let connected: [String]
}

struct ODataConnectionStatusDTO: Codable {
    let connected: Bool
    let host: String?
    let client: String?
    let username: String?
    let services: [String]?
}

/// `client` and `services` are optional: empty client for non-SAP OData, empty
/// services lets odata-mcp list them from the system's gateway catalog.
struct ODataConnectRequest: Encodable {
    let host: String
    let client: String
    let username: String
    let password: String
    let services: [String]
}

/// Decodes cai-bff's plain `{"status": "..."}` acknowledgment — connect and
/// disconnect both return this shape, with nothing else worth modeling.
struct StatusAckDTO: Decodable {
    let status: String
}

struct MCPListResponse: Codable {
    let servers: [MCPServerDTO]

    init(from decoder: Decoder) throws {
        if let container = try? decoder.container(keyedBy: CodingKeys.self) {
            if let s = try? container.decode([MCPServerDTO].self, forKey: .mcpInfo)    { self.servers = s; return }
            if let s = try? container.decode([MCPServerDTO].self, forKey: .mcpForUser) { self.servers = s; return }
            if let s = try? container.decode([MCPServerDTO].self, forKey: .servers)    { self.servers = s; return }
        }
        let container = try decoder.singleValueContainer()
        self.servers = (try? container.decode([MCPServerDTO].self)) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(servers, forKey: .servers)
    }

    enum CodingKeys: String, CodingKey { case servers, mcpInfo, mcpForUser }
}

struct SubscriptionStripeDTO: Codable {
    let hasSubscription: Bool
    let plan: String

    enum CodingKeys: String, CodingKey {
        case hasSubscription = "has_subscription"
        case plan
    }
}

struct SubscriptionAppleDTO: Codable {
    let registered: Bool
    let plan: String
    let status: String
}

struct SubscriptionDTO: Codable {
    let plan: String
    let source: String
    let isPro: Bool
    var stripe: SubscriptionStripeDTO?
    var apple: SubscriptionAppleDTO?
    /// The organization's name when the plan comes from one (`source: "org"`).
    var orgName: String?

    enum CodingKeys: String, CodingKey {
        case plan, source
        case isPro = "is_pro"
        case stripe, apple
        case orgName = "org_name"
    }

    init(plan: String, source: String, isPro: Bool, stripe: SubscriptionStripeDTO? = nil,
         apple: SubscriptionAppleDTO? = nil, orgName: String? = nil) {
        self.plan = plan
        self.source = source
        self.isPro = isPro
        self.stripe = stripe
        self.apple = apple
        self.orgName = orgName
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        plan = (try? c.decodeIfPresent(String.self, forKey: .plan)) ?? nil ?? "free"
        source = (try? c.decodeIfPresent(String.self, forKey: .source)) ?? nil ?? ""
        isPro = (try? c.decodeIfPresent(Bool.self, forKey: .isPro)) ?? nil ?? false
        stripe = (try? c.decodeIfPresent(SubscriptionStripeDTO.self, forKey: .stripe)) ?? nil
        apple = (try? c.decodeIfPresent(SubscriptionAppleDTO.self, forKey: .apple)) ?? nil
        orgName = ((try? c.decodeIfPresent(String.self, forKey: .orgName)) ?? nil).flatMap { $0.isEmpty ? nil : $0 }
    }
}

/// Backend MCPInfo: {server_id (int), name, label, mcp_server_url, shortDescription, isAvailable}
struct MCPServerDTO: Codable, Identifiable {
    let id: String           // derived from server_id (int → string)
    let name: String
    /// Clean short display name (bluefunda/cai-mcp-go#262) — separate from
    /// `description`, which is shortDescription/longDescription and may be
    /// more verbose ("GitHub MCP Server" vs. label "GitHub").
    let label: String?
    let url: String?
    let description: String?
    let enabled: Bool?

    var resolvedURL: String { url ?? "" }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // server_id is an int in the new backend format; fall back to string "id"
        if let intId = try? c.decode(Int.self, forKey: .serverId) {
            self.id = String(intId)
        } else {
            self.id = (try? c.decode(String.self, forKey: .id)) ?? UUID().uuidString
        }
        self.name        = (try? c.decode(String.self, forKey: .name)) ?? ""
        self.label       = try? c.decode(String.self, forKey: .label)
        // mcp_server_url is the canonical URL field; fall back to "url"
        self.url         = (try? c.decode(String.self, forKey: .mcpServerUrl))
                        ?? (try? c.decode(String.self, forKey: .url))
        // shortDescription is the canonical description field
        self.description = (try? c.decode(String.self, forKey: .shortDescription))
                        ?? (try? c.decode(String.self, forKey: .description))
        self.enabled     = (try? c.decode(Bool.self, forKey: .isAvailable))
                        ?? (try? c.decode(Bool.self, forKey: .enabled))
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id,   forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(label,       forKey: .label)
        try c.encodeIfPresent(url,         forKey: .url)
        try c.encodeIfPresent(description, forKey: .description)
        try c.encodeIfPresent(enabled,     forKey: .enabled)
    }

    enum CodingKeys: String, CodingKey {
        case id, name, label, url, description, enabled
        case serverId        = "server_id"
        case mcpServerUrl    = "mcp_server_url"
        case shortDescription = "shortDescription"
        case isAvailable     = "isAvailable"
    }
}

// MARK: - Storage (cai-gw /rest/{space}/v1/storage/* → trm-s3)
// The shapes trm-s3's storage.go answers with, as the web's CloudStoragePanel reads them.

/// Every storage reply: `{success, data, error}`.
struct StorageEnvelope<T: Decodable>: Decodable {
    let success: Bool
    let data: T?
    let error: String?
}

/// GET /storage/list: one folder level, its folders and files apart.
struct StorageListDTO: Decodable {
    let folders: [StorageObjectDTO]
    let files: [StorageObjectDTO]

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        folders = (try? container.decodeIfPresent([StorageObjectDTO].self, forKey: .folders)) ?? []
        files = (try? container.decodeIfPresent([StorageObjectDTO].self, forKey: .files)) ?? []
    }

    enum CodingKeys: String, CodingKey { case folders, files }
}

/// A file or folder, named relative to the listed prefix.
struct StorageObjectDTO: Codable, Identifiable {
    let name: String
    let size: Int64?
    let lastModified: String?
    let contentType: String?
    let isDir: Bool?

    var id: String { name }
    var displayName: String { name }

    var formattedSize: String {
        guard let size = size else { return "—" }
        let bytes = Double(size)
        if bytes < 1024 { return "\(size) B" }
        if bytes < 1_048_576 { return String(format: "%.1f KB", bytes / 1024) }
        return String(format: "%.1f MB", bytes / 1_048_576)
    }
}

/// POST /storage/upload: where the file was stored.
struct FileUploadResultDTO: Codable {
    let key: String?
    let message: String?
}

/// Response shape for `POST /fileupload` — the shared chat-attachment upload
/// contract also used by the web app (`{ file: [{ url, name, size, ... }] }`,
/// verified against the live gateway response — cai-gw's `is_collection`/
/// `mapping` config on this endpoint wraps trm-s3's raw JSON array under a
/// top-level "file" key, with no additional "data" nesting).
/// Deliberately separate from `FileUploadResultDTO`, which is the bucket-scoped
/// `/storage/upload` response used by the unrelated Storage browser feature.
struct FileUploadForPromptResponseDTO: Codable {
    struct FileEntry: Codable {
        let url: String?
    }
    let file: [FileEntry]?

    var resolvedURL: String? { file?.first?.url }
}

/// GET /storage/stats. `totalStorage` comes formatted ("1.2 MB").
struct StorageStatsDTO: Codable {
    let totalStorage: String?
    let totalFiles: Int?
    let folders: Int?
}

/// GET /storage/presigned-url: a link valid for an hour.
struct PresignedURLDTO: Codable {
    let url: String?
}

/// A storage call trm-s3 refused, with its message.
struct StorageError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

// MARK: - Greetings (/greetings)

struct GreetingsDTO: Codable {
    let greetings: [String]?
    let greeting: String?
    let message: String?

    var displayGreeting: String {
        if let greetings = greetings, !greetings.isEmpty {
            return greetings.randomElement() ?? ""
        }
        return greeting ?? message ?? ""
    }
}

// MARK: - Personas (/personas)

/// cai-bff wraps the persona catalog as `{"personas": [...], "success": true}`
/// (see cai-bff internal/nats/models.QueryResponse.Personas) — `Persona`
/// itself decodes directly since its fields already match the wire shape.
struct PersonasResponse: Codable {
    let personas: [Persona]
}

// MARK: - Generic API Error

struct APIErrorDTO: Codable {
    let error: String?
    let message: String?
    let code: Int?

    var displayMessage: String {
        message ?? error ?? "An unknown error occurred"
    }
}

/// POST /chats/{id}/file-link (#371).
struct FileLinkResponse: Decodable {
    let downloadUrl: String
}
