import Foundation
import SwiftData
import UIKit
import SwiftUI

// MARK: - Chat Manager
// Coordinates between UI, streaming chat service (BFFChatService), and REST API service (BFFAPIService).

/// UserDefaults key backing ChatManager.locallyConnectedServerIDs — top-level
/// (not a `static let` on the class) since a stored property initializer
/// can't reference `Self`.
private let locallyConnectedServerIDsKey = "locallyConnectedMCPServerIDs"

@MainActor
final class ChatManager: ObservableObject {

    // MARK: - Published State

    @Published var conversations: [Conversation] = []

    /// Which MCP servers ("Connectors") were enabled the last time each
    /// conversation was active (bluefunda/cai-ios#172). Keyed by conversation
    /// id, in-memory only for now (not persisted across relaunches). A
    /// conversation with no entry — including every brand-new chat — defaults
    /// to `defaultConnectedMCPServerIDs` (every connected connector), rather
    /// than inheriting whatever was active elsewhere. Not private —
    /// ChatManager+Connectors.swift's loadMCPServers() reads/writes this.
    var enabledMCPServersByConversationID: [String: Set<String>] = [:]

    /// Per-conversation SAP Persona toggle/override state (bluefunda/cai-ios#217),
    /// keyed by conversation id — in-memory only, not persisted across
    /// relaunches. A conversation with no entry — including every brand-new
    /// chat — defaults to the toggle off (General), never inheriting another
    /// conversation's selection or the Settings default persona.
    private var personaEnabledByConversationID: [String: Bool] = [:]
    private var personaOverrideByConversationID: [String: Persona] = [:]

    // MARK: - Tip Engine (bluefunda/cai-ios#155) — see ChatManager+TipEngine.swift
    // for the behavior; state lives here because Swift extensions can't hold
    // stored properties. Not `private` (also `fileprivate` wouldn't reach a
    // different file): accessed from that extension.
    let tipInterestProfile = InterestProfile()
    let tipTopicSource: TurnTopicSource = HeuristicTurnTopicSource()
    var lastTurnPersonaId: String?
    let tipCatalog = TipCatalog()
    let tipAntiAnnoyance = AntiAnnoyance()
    let tipRewardLog = TipRewardLog()
    @Published var activeTip: TipManifestEntry?
    weak var iapManager: IAPManager?

    @Published var currentConversation: Conversation? {
        didSet {
            // Guard against in-place refreshes of the *same* conversation
            // (e.g. loadMessages replacing it with an updated copy) — only
            // save/restore the tool/persona selection on an actual conversation switch.
            guard oldValue?.id != currentConversation?.id else { return }
            if let previous = oldValue {
                // A real switch between two conversations — persist the
                // outgoing one's selection and restore the incoming one's
                // (defaulting to every connected connector for one never
                // seen before, not to none).
                enabledMCPServersByConversationID[previous.id] = enabledMCPServers
                enabledMCPServers = currentConversation.flatMap { enabledMCPServersByConversationID[$0.id] } ?? defaultConnectedMCPServerIDs

                personaEnabledByConversationID[previous.id] = chatPersonaEnabled
                personaOverrideByConversationID[previous.id] = chatPersonaOverride
                chatPersonaEnabled = currentConversation.flatMap { personaEnabledByConversationID[$0.id] } ?? false
                chatPersonaOverride = currentConversation.flatMap { personaOverrideByConversationID[$0.id] }
            } else if let new = currentConversation {
                // No prior "current" conversation — this is the first one
                // established this session, e.g. a lazily-created draft from
                // sendMessage(), possibly after the user already toggled
                // connectors via the composer before any conversation existed.
                // Keep the active selection as-is rather than resetting it;
                // just start tracking it under this conversation's id going
                // forward.
                enabledMCPServersByConversationID[new.id] = enabledMCPServers
                personaEnabledByConversationID[new.id] = chatPersonaEnabled
                personaOverrideByConversationID[new.id] = chatPersonaOverride
            }
        }
    }
    @Published var isStreaming = false

    /// The specific assistant message currently streaming — mirrors cai-android's
    /// `ChatViewModel.streamingMessageId`. ChatView keys its spinner off this id, not off "is this
    /// the last message in the array" (`index == messages.count - 1`), which broke once an early
    /// Stop could remove trailing messages: the new "last" message would then be an older, already-
    /// completed response that briefly inherited `isStreaming`'s true value and looked like it had
    /// resumed streaming.
    @Published var streamingMessageId: String?

    /// The message a user-initiated Stop actually landed on — captured at stop time since
    /// `streamingMessageId` itself clears to nil right after. Same identity-vs-position reasoning
    /// as `streamingMessageId`: `didStopCurrentMessage` alone, matched by array position in
    /// ChatView, would apply "stopped" styling to whatever is now last after an early Stop removes
    /// trailing messages — an older, unrelated response.
    @Published var stoppedMessageId: String?

    /// True only during `reconcileAfterBackground()`'s server re-fetch retry loop — distinct
    /// from `isStreaming` because that flag is deliberately cleared *before* the loop starts (to
    /// stop the dead local stream task from racing the fetch), but the UI still needs to show
    /// "still working" (StreamingIndicator, Stop button) rather than an empty response bubble and
    /// a mic button for the several seconds reconciliation can take.
    @Published var isReconciling = false
    /// True from the moment a conversation is tapped in the drawer until ChatView's scroll-settle
    /// loop finishes for it. Owned here (not local to ChatView) so the drawer's own tap handler
    /// (ContentView) can set it immediately — before calling selectConversation, which is what
    /// actually triggers the expensive part (a long conversation's full List row diff) — so the
    /// drawer-close animation and the loading spinner both get a real chance to render *first*,
    /// instead of competing with that heavier work for the same SwiftUI update pass.
    @Published var isSwitchingConversation = false
    /// Conversations whose history fetch is in flight — opening a chat triggers loadMessages
    /// from both selectConversation and ChatView's .task(id:); without this both fetched.
    var loadingConversationIds: Set<String> = []
    /// Set at the moment the user taps Stop, cleared when the next message starts sending.
    /// Lets PacedMarkdownView tell "the user explicitly stopped this response" (snap the reveal
    /// to whatever has arrived so far) apart from "the network side finished naturally" (keep
    /// trickling out the last bit smoothly — the deliberate, pre-existing behavior) — both look
    /// identical from isStreaming alone, since it flips to false in both cases.
    @Published var didStopCurrentMessage = false
    /// True while PacedMarkdownView is still visibly revealing the last assistant message,
    /// independent of isStreaming — which reflects the *network* side finishing, not the local
    /// reveal catching up to it. Without this, a fast/short response could finish on the wire
    /// (isStreaming already false) while the paced reveal was still visibly printing it, and the
    /// composer would show the mic button instead of Stop for text the user could see was still
    /// "streaming" on screen.
    @Published var isRevealingLastMessage = false
    @Published var isLoadingChats = false
    /// Cursor for the next page of the chat list; nil once the last page is loaded (cai-ios#370).
    @Published var chatListNextCursor: String?
    @Published var isLoadingMoreChats = false
    @Published var error: String? {
        didSet { if error != nil, oldValue == nil { Haptic.notify(.error) } }
    }
    @Published var connectionStatus: ConnectionStatus = .disconnected

    @Published var selectedModel: LLMModel = LLMModel.defaultModel

    /// Backend-driven SAP persona catalog (cai-mcp-go's `/personas`,
    /// bluefunda/cai-ios#242-ish), replacing the old hardcoded enum. Seeded
    /// synchronously from `PersonaCatalog`'s disk cache (or the hardcoded
    /// fallback on first-ever launch) so pickers have something to show with
    /// zero network latency; refreshed in the background by `loadPersonas()`.
    @Published var availablePersonas: [Persona] = PersonaCatalog.loadCached()

    /// The user's home SAP persona (bluefunda/cai-ios#177), sent as chat
    /// context on every request. Persisted across launches; takes effect on
    /// the next message sent, no restart required.
    @Published var persona: Persona = {
        let raw = UserDefaults.standard.string(forKey: "cai_persona") ?? Persona.general.id
        return Persona.resolve(raw, in: PersonaCatalog.loadCached()) ?? .general
    }() {
        didSet { UserDefaults.standard.set(persona.id, forKey: "cai_persona") }
    }

    /// Whether the SAP persona feature is on at all (bluefunda/cai-ios#203).
    /// Defaults to true (the key is absent pre-upgrade) so users who already
    /// had a persona selected under #177 see no behavior change. When false:
    /// no persona is applied anywhere, regardless of the stored default above
    /// or any per-conversation override — this is a device-wide kill-switch,
    /// distinct from the per-conversation toggle below.
    @Published var personaEnabled: Bool = {
        UserDefaults.standard.object(forKey: "cai_persona_enabled") == nil
            ? true
            : UserDefaults.standard.bool(forKey: "cai_persona_enabled")
    }() {
        didSet { UserDefaults.standard.set(personaEnabled, forKey: "cai_persona_enabled") }
    }

    /// Whether SAP Persona mode is on for the *current* conversation
    /// (bluefunda/cai-ios#217) — lives in the composer, not Settings. Not
    /// persisted; every new chat starts with this off (General), swapped
    /// per-conversation by `currentConversation`'s didSet below.
    ///
    /// General is meant to be reachable only by switching this off — turning
    /// it on must always land on a real persona, never silently stay on
    /// General because the Settings default was never changed from its
    /// factory value. The `currentConversation` restore below assigns this
    /// before restoring the saved override on the very next line, so this
    /// didSet's fallback pick is harmlessly overwritten there when a real
    /// override already exists for that conversation.
    @Published var chatPersonaEnabled: Bool = false {
        didSet {
            guard chatPersonaEnabled, !oldValue else { return }
            if chatPersonaOverride == nil, persona == .general {
                chatPersonaOverride = availablePersonas.first
            }
        }
    }

    /// This conversation's in-chat persona override (bluefunda/cai-ios#217) —
    /// nil means "use the Settings default persona" (`persona` above). Sticks
    /// for the life of the conversation once set; never written back to the
    /// Settings default. Swapped per-conversation alongside the toggle above.
    @Published var chatPersonaOverride: Persona?

    /// User-facing multi-select state (bluefunda/cai-ios#167).
    @Published var enabledMCPServers: Set<String> = []

    /// The default web-fetch tool's server name. Not part of `availableMCPServers`
    /// (cai-mcp-go's catalog scopes it to the CLI channel only), and never shown as
    /// a user-facing toggle — it's cai-llm-router's `default` agent's own static
    /// tool, normally attached for free whenever a request carries no explicit MCP
    /// selection at all. The moment any explicit selection is sent (legacy singular
    /// fields, or a client-driven `mcpServers` list of any length), cai-llm-router
    /// treats that selection as exhaustive and does NOT union it with `default`'s
    /// tools (bluefunda/cai-ios#338) — so it must be included here explicitly to
    /// keep general prompts working once the user enables any agent.
    private static let defaultFetchMCPServerName = "fetch-mcp"

    /// Client-driven multi-select payload (bluefunda/cai-ios#171, #338). `nil` only
    /// when zero agents are enabled, which omits every MCP-related field from the
    /// request and lets it fall through to cai-llm-router's own default agent
    /// (which already carries `fetch-mcp`). As soon as one or more agents are
    /// enabled, the full list — including the baseline `fetch-mcp` entry above —
    /// is sent, since cai-llm-router's client-driven multi-MCP path merges every
    /// entry in this list together rather than choosing just one (bluefunda/cai-ios#338;
    /// previously a single enabled agent took a separate legacy singular-field path
    /// that silently dropped `fetch-mcp`).
    private var enabledMCPServerRefs: [MCPServerRef]? {
        guard !enabledMCPServers.isEmpty else { return nil }
        let servers = availableMCPServers.filter { enabledMCPServers.contains($0.id) }
        guard !servers.isEmpty else { return nil }
        var refs = servers.map { MCPServerRef(name: $0.name, url: $0.url) }
        if !refs.contains(where: { $0.name == Self.defaultFetchMCPServerName }) {
            refs.append(MCPServerRef(name: Self.defaultFetchMCPServerName, url: nil))
        }
        return refs
    }

    /// Reasoning effort sent with each message. Persisted across launches.
    @Published var thinkingMode: ThinkingMode = {
        let raw = UserDefaults.standard.string(forKey: "cai_thinking_mode") ?? "auto"
        return ThinkingMode(rawValue: raw) ?? .auto
    }() {
        didSet { UserDefaults.standard.set(thinkingMode.rawValue, forKey: "cai_thinking_mode") }
    }

    /// True when the user explicitly picked an LLM (vs. letting the thinking
    /// mode drive model selection). Mirrors the web app's `modelExplicit`.
    /// Not persisted — resets to false each launch so a mode is active by default.
    @Published var userPickedModel: Bool = false

    /// Select a thinking mode — clears the explicit-model flag so the mode
    /// drives model selection on the backend.
    func selectThinkingMode(_ mode: ThinkingMode) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            thinkingMode = mode
            userPickedModel = false
        }
    }

    /// Select a specific LLM — marks the model as explicit so the backend
    /// uses it and ignores the thinking mode.
    func selectModel(_ model: LLMModel) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            selectedModel = model
            userPickedModel = true
        }
    }

    @Published var availableModels: [LLMModel] = LLMModel.defaultModels
    @Published var availableMCPServers: [MCPServer] = []
    @Published var subscribedMCPServerIds: Set<String> = []

    /// GitHub's and Figma's connect status (Settings → Connectors, `refresh…ConnectionStatus()`);
    /// `nil` username means connected but the display name hasn't resolved — mirrors OAuthStatusDTO.
    @Published var connectedGitHub = false
    @Published var githubUsername: String?
    @Published var connectedFigma = false
    @Published var figmaUsername: String?

    /// ABAPer's connect status (Settings → Agents), see
    /// `refreshSAPConnectionStatus()` — same real, server-verified pattern as
    /// GitHub (cai-bff#160's /sap/status), not the local-only flip
    /// `locallyConnectedServerIDs` below uses for connectors with no backend.
    /// How often a streaming reply's text is republished into the conversation (see the `.chunk`
    /// handler). Each republish re-renders the whole chat — a ~50ms stall on the Mac — so the
    /// answer itself is fed from `liveAnswer` instead, about 30 times a second.
    static let chunkPublishInterval: TimeInterval = 1.0
    /// How often `liveAnswer` takes the streamed text: close to the web app's continuous flow.
    static let liveAnswerInterval: TimeInterval = 0.033

    /// The streaming answer's text as it arrives — observed only by the answer view (and the
    /// follow-to-bottom scroll), so new text reaches the screen without re-rendering the chat.
    let liveAnswer = LiveAnswerText()

    /// What every failed request shows, whatever went wrong on the server ("LLM error", a
    /// timeout, a 500…): raw backend messages meant nothing to users. The raw error is logged.
    /// Rate limits and an expired sign-in keep their own flows.
    static let serverErrorMessage = "Internal server error. Please try again later."
    @Published var connectedSAP = false
    @Published var sapHost: String?
    /// The OData connector's own system (separate from ABAPer's), same pattern.
    @Published var odataConnection: ODataConnectionStatusDTO?
    /// One-tap connectors (Apollo.io) this user connected, by server name — kept
    /// per user in cai-bff, so the choice follows the user to every device.
    @Published var connectedOneTapNames: Set<String> = []

    /// Server ids "connected" via a simple local flip — no OAuth, no
    /// credentials, just a Connect tap (e.g. Sales Tracker today; reusable
    /// for any future connector needing the same lightweight treatment,
    /// rather than a dedicated flag per connector). No backend to fetch this
    /// from, so it's persisted in UserDefaults instead (device-local only,
    /// unlike GitHub's real server-side connection) so it survives
    /// relaunches/rebuilds.
    @Published var locallyConnectedServerIDs: Set<String> = Set(
        UserDefaults.standard.stringArray(forKey: locallyConnectedServerIDsKey) ?? []
    ) {
        didSet {
            UserDefaults.standard.set(Array(locallyConnectedServerIDs), forKey: locallyConnectedServerIDsKey)
        }
    }

    // visibleMCPServers, defaultConnectedMCPServerIDs, connectedMCPServers moved to
    // ChatManager+Connectors.swift (bluefunda/cai-ios#261 precedent) to stay under
    // SwiftLint's type_body_length limit — no behavior change, purely a structural split.

    @Published var rateLimit: RateLimitInfo?
    /// Set when loadRateLimit() fails to produce usable data (network error, or a stale backend
    /// response missing required fields) — scoped separately from the general `error` alert since
    /// this is a background settings-screen refresh, not something that should interrupt chat.
    @Published var rateLimitError: String?
    @Published var showRateLimitModal = false
    /// A refused send's notice above the composer, and where its buttons asked to go.
    @Published var usageLimitNotice: UsageLimitNotice?
    @Published var usageNavigation: UsageNavigation?
    // Fallback data from the rate_limited event itself, used when API call fails
    private(set) var rateLimitEventPeriod: String = "weekly"
    private(set) var rateLimitEventResetLabel: String = ""
    @Published var greeting: String = ""
    /// True only when a fresh draft was just created via newConversation(). Cleared on first use.
    @Published var shouldAutoFocusInput: Bool = false

    // MARK: - Private

    private let service: ChatServiceProtocol
    let fileStore: FileStore
    /// Used only to fetch LLM-output files detected in markdown responses; injectable for tests.
    /// Not `private`: also used by `downloadAndPersist` in `ChatManager+FileHistory.swift`.
    let urlSession: URLSession
    var apiService: BFFAPIService?
    /// Not `private`: also cancelled from the `ChatManager+Background.swift`
    /// extension's `reconcileAfterBackground()`.
    var streamingTask: Task<Void, Never>?
    /// Not `private`: also used by the `ChatManager+Cache.swift` extension.
    var modelContext: ModelContext?
    /// iOS background-task assertion covering an in-flight stream, so a
    /// response already generating gets a short grace window (~30s, OS-
    /// controlled) to finish after the app backgrounds rather than being
    /// suspended mid-stream (bluefunda/cai-ios#261).
    /// Not `private`: managed from the `ChatManager+Background.swift` extension.
    var streamBackgroundTask: UIBackgroundTaskIdentifier = .invalid
    /// Set when the app backgrounds while a response is still streaming —
    /// the connection almost never survives full backgrounding, but
    /// generation continues server-side regardless, so
    /// `reconcileAfterBackground()` (in `ChatManager+Background.swift`)
    /// re-fetches this conversation's messages once the app returns to the
    /// foreground instead of leaving whatever the ticker last painted
    /// (bluefunda/cai-ios#261). Not `private` for the same reason as above.
    var interruptedStreamConversationID: String?
    /// Latest access token — updated by CAIApp whenever AuthManager refreshes.
    private var currentBFFToken: String = ""
    /// Source of truth for auth. Used to refresh the access token before each
    /// request and to expire the session when it can no longer be refreshed.
    /// Not `private`: also used by `uploadAttachment` in `ChatManager+FileHistory.swift`.
    weak var authManager: AuthManager?

    // MARK: - Init

    init(service: ChatServiceProtocol, fileStore: FileStore = LocalFileStore(), urlSession: URLSession = .shared) {
        self.service = service
        self.fileStore = fileStore
        self.urlSession = urlSession
        tipAntiAnnoyance.startSession()
        Task { [tipCatalog] in await tipCatalog.refresh() }
    }

    // Called once by CAIApp to hand off the AuthManager, the source of truth for
    // token refresh. Without it, ChatManager falls back to the last-known token.
    func bind(authManager: AuthManager) {
        self.authManager = authManager
    }

    // Called once by CAIApp alongside bind(authManager:) — see ChatManager+TipEngine.swift.
    func bind(iapManager: IAPManager) {
        self.iapManager = iapManager
    }

    /// Update the stored access token (called from CAIApp on auth state changes).
    func updateToken(_ token: String) {
        currentBFFToken = token
    }

    /// Returns a fresh, non-empty access token, refreshing via AuthManager when
    /// one is bound. Returns nil only when there is no usable token (the caller
    /// should treat that as an expired session).
    private func freshToken() async -> String? {
        if let auth = authManager, let token = await auth.validAccessToken() {
            currentBFFToken = token
            return token
        }
        return currentBFFToken.isEmpty ? nil : currentBFFToken
    }

    /// Refreshes the access token if needed and pushes it into the streaming
    /// service before a send. Returns false when the session has expired — at
    /// which point AuthManager has already flipped the app back to sign-in.
    private func ensureFreshSession() async -> Bool {
        // No AuthManager bound (e.g. unit tests) → proceed with existing token.
        guard let auth = authManager else { return true }
        guard let token = await auth.validAccessToken() else { return false }
        currentBFFToken = token
        if let credentials = auth.getCredentials() {
            try? await service.connect(credentials: credentials)
        }
        return true
    }

    // MARK: - Connection

    func connect(credentials: ServiceCredentials) async {
        currentBFFToken = credentials.accessToken

        do {
            connectionStatus = .connecting
            try await service.connect(credentials: credentials)
            connectionStatus = .connected

            // Wire up REST API service; the token provider refreshes via
            // AuthManager so long-lived sessions don't send a stale access token.
            if let bffURL = credentials.bffBaseURL {
                apiService = BFFAPIService(baseURL: bffURL, tokenProvider: { [weak self] in
                    guard let self else { throw APIError.unauthorized }
                    guard let token = await self.freshToken() else { throw APIError.unauthorized }
                    return token
                })
            }

            // Load initial data in parallel
            await loadInitialData()

        } catch {
            print("[ChatManager] connect error: \(error)")
            self.error = Self.serverErrorMessage
            connectionStatus = .error(Self.serverErrorMessage)
        }
    }

    func disconnect() async {
        await service.disconnect()
        connectionStatus = .disconnected
        apiService = nil
        conversations = []
        currentConversation = nil
        clearCache()
        subscribedMCPServerIds = []
        enabledMCPServers = []
        enabledMCPServersByConversationID = [:]
        resetConnectorConnections()
        personaEnabledByConversationID = [:]
        personaOverrideByConversationID = [:]
        rateLimit = nil
    }

    // loadMessages moved to ChatManager+MessageHistory.swift to stay under
    // SwiftLint's type_body_length limit — no behavior change.

    // Conversations (new/select/delete) live in the Data Loading extension below,
    // to keep this class body under SwiftLint's type_body_length — no behavior change.

    // MARK: - Messaging

    /// - Parameter requestPromptOverride: When set, sent to the backend as
    ///   `ChatRequest.prompt` instead of `text` — used by the ST22 dump
    ///   decoder (bluefunda/cai-ios#182) to wrap the user's pasted dump in a
    ///   structured instruction template without cluttering their own chat
    ///   bubble (which always shows exactly what they typed/pasted).
    /// - Parameter personaOverride: When set, used as this message's persona
    ///   instead of the global default (bluefunda/cai-ios#205) — a one-off
    ///   override for this send only, resolved once here and never persisted;
    ///   the composer's own override state resets independently (#206).
    /// Local-only half of sending a message: resolves persona and appends the
    /// user + placeholder assistant messages to the conversation so they're
    /// visible immediately, without building or firing the network request.
    /// Split out from `sendMessage` so a pending attachment upload only delays
    /// the network call, not the user's own message appearing on screen — it
    /// previously waited on the upload to resolve first, which for a slow or
    /// stalled upload left even the just-typed prompt invisible for several
    /// seconds after tapping send.
    struct PendingUserTurn {
        var conversation: Conversation
        let isFirstMessage: Bool
        let effectivePersona: Persona?
        let userMessage: ChatMessage
        let assistantMessage: ChatMessage
    }

    func beginUserTurn(
        _ text: String,
        fileUrl: String? = nil,
        personaOverride: Persona? = nil,
        // An attachment-only send displays an empty bubble (the real prompt, e.g. "Analyze the
        // attached file.", goes to continueSendingMessage's own `text` param instead) — see
        // ChatView.sendMessage.
        allowBlankText: Bool = false
    ) async -> PendingUserTurn? {
        guard allowBlankText || !text.isBlank, !isStreaming else { return nil }
        Haptic.impact(.medium)   // message sent
        didStopCurrentMessage = false
        stoppedMessageId = nil
        isRevealingLastMessage = false

        // Refresh the session *before* touching the conversation. If it has
        // expired, AuthManager routes the app back to sign-in — so we bail out
        // instead of appending a doomed message and then surfacing an "LLM error".
        guard await ensureFreshSession() else { return nil }

        if currentConversation == nil { newConversation(focus: false) }
        guard var conversation = currentConversation else { return nil }

        let isFirstMessage = conversation.messages.isEmpty

        // Resolved once per send (bluefunda/cai-ios#177/#205/#208): override
        // takes precedence over the global default; disabled means no persona
        // at all, regardless of any override that may have been set before
        // the feature was turned off.
        let effectivePersona: Persona? = personaEnabled ? (personaOverride ?? persona) : nil

        // Append user message
        let userMessage = ChatMessage(role: .user, content: text, fileUrl: fileUrl, persona: effectivePersona?.rawValue)
        conversation.messages.append(userMessage)
        // Publish the prompt alone first and let the List measure it: inserting both rows in one
        // update placed the reply row at the prompt's not-yet-measured height, underneath it, so
        // "Thinking…" stayed hidden until the answer forced a re-layout.
        currentConversation = conversation
        try? await Task.sleep(for: .milliseconds(32))

        // Append empty assistant placeholder — same persona as the user
        // message it's answering, so the turn's lens stays paired (#207).
        let assistantMessage = ChatMessage(role: .assistant, content: "", persona: effectivePersona?.rawValue)
        conversation.messages.append(assistantMessage)

        // Show truncated prompt immediately so sidebar isn't blank while API generates a real title.
        if isFirstMessage { conversation.title = text.truncated(to: 50) }
        currentConversation = conversation
        // Insert the draft into history now that it has its first message.
        upsertConversation(conversation)

        // Flip streaming state on here rather than in continueSendingMessage — an attachment's
        // upload runs between the two, and the placeholder bubble above would otherwise sit with
        // no spinner (isStreaming still false, so isThisMessageStreaming in ChatView is false)
        // for however long that upload takes, showing an empty invisible bubble instead.
        isStreaming = true
        streamingMessageId = assistantMessage.id
        error = nil

        // Persist user message server-side (best-effort, non-blocking)
        if let api = apiService {
            Task {
                try? await api.persistMessage(chatId: conversation.id, role: "user", content: text)
            }
        }

        return PendingUserTurn(
            conversation: conversation,
            isFirstMessage: isFirstMessage,
            effectivePersona: effectivePersona,
            userMessage: userMessage,
            assistantMessage: assistantMessage
        )
    }

    /// Builds and fires the actual network request for a turn already begun
    /// via `beginUserTurn` — `fileUrl` is passed again here (rather than read
    /// back off `pending`) since it may have only just resolved from an
    /// attachment upload that started after the user's message was already
    /// shown on screen.
    func continueSendingMessage(
        _ pending: PendingUserTurn,
        text: String,
        fileUrl: String? = nil,
        requestPromptOverride: String? = nil
    ) async {
        let conversation = pending.conversation
        let isFirstMessage = pending.isFirstMessage
        let effectivePersona = pending.effectivePersona
        var assistantMessage = pending.assistantMessage

        let request = ChatRequest(
            chatId: conversation.id,
            prompt: requestPromptOverride ?? text,
            model: selectedModel.id,
            isNewChat: isFirstMessage,
            mcpServers: enabledMCPServerRefs,
            thinkingMode: thinkingMode.rawValue,
            modelExplicit: userPickedModel,
            fileUrl: fileUrl,
            // Gated separately from the local metadata above (bluefunda/cai-ios#203-207
            // keep working purely client-side) — the backend doesn't support this field
            // yet, so it's held back from the wire until BFFeatureFlags.personaWireEnabled
            // is flipped on. Uses wireValue (not rawValue) so .general is omitted rather
            // than sent as the literal string "general" — see Persona.wireValue.
            persona: BFFeatureFlags.personaWireEnabled ? effectivePersona?.wireValue : nil
        )

        beginStreamBackgroundTask()

        streamingTask = Task {
            var finalContent = ""
            var wasRateLimited = false

            let assistantId = assistantMessage.id
            let assistantTimestamp = assistantMessage.timestamp
            let assistantPersona = assistantMessage.persona

            // Live tool-use status steps (bluefunda/cai-ios#310), upserted by
            // `stepId` as `.status` events arrive. `nil` (not just empty) so a
            // turn with no backend tool activity threads `nil` through every
            // `ChatMessage` below and `ThinkingStepsView` never renders for it.
            var currentSteps: [MessageStep]?
            // When the first step appeared — lets us compute a real, persistable
            // "Thought for Ns" duration instead of relying on the view's own
            // local wall-clock timer, which has nothing to measure from once a
            // message is reloaded from history (bluefunda/cai-ios#310 follow-up).
            var stepsStartedAt: Date?
            // Thinking is timed from the send (assistantTimestamp) — the same clock as the
            // "Thinking… Ns" placeholder, so the count never jumps back when steps arrive.
            var thinkingDurationSeconds: Int?

            var lastPublishAt = Date.distantPast
            var lastLiveAt = Date.distantPast
            // Files the assistant created this turn (stream_file, #371); nil like currentSteps.
            var currentFiles: [MessageFileMetadata]?

            do {
                for try await event in service.sendMessage(request) {
                    // Task cancellation is cooperative — streamingTask?.cancel() in stopStreaming()
                    // just sets a flag, it doesn't interrupt an in-flight iteration. Without this
                    // check, chunks already buffered/in-flight when the user taps Stop kept being
                    // written via updateLastMessage for a moment afterward, surfacing as a small
                    // burst of text arriving seconds after the stream was supposedly stopped.
                    if Task.isCancelled { break }
                    switch event {
                    case .streamStart:
                        usageLimitNotice = nil

                    case .chunk(let content, _, _):
                        finalContent += content
                        // First answer text ends thinking: freeze the duration now (thinking time
                        // only, not answer time) and publish straight away so the card flips.
                        if !content.isEmpty, thinkingDurationSeconds == nil, let started = stepsStartedAt {
                            currentSteps?.finishAll()
                            thinkingDurationSeconds = MessageStep.thinkingDuration(since: started)
                            lastPublishAt = .distantPast
                        }
                        let now = Date()
                        if now.timeIntervalSince(lastLiveAt) >= Self.liveAnswerInterval {
                            lastLiveAt = now
                            liveAnswer.update(messageID: assistantId, text: finalContent)
                        }
                        // Once a second, not per chunk: each republish re-renders the whole chat,
                        // which on a fast model (600+ chunks in 2s) starved the main thread. The
                        // answer view reads liveAnswer meanwhile.
                        if now.timeIntervalSince(lastPublishAt) >= Self.chunkPublishInterval {
                            lastPublishAt = now
                            let interimMessage = ChatMessage(
                                id: assistantId,
                                role: .assistant,
                                content: finalContent,
                                timestamp: assistantTimestamp,
                                fileMetadata: currentFiles,
                            persona: assistantPersona,
                                steps: currentSteps,
                                thinkingDurationSeconds: thinkingDurationSeconds,
                                thinkingStartedAt: stepsStartedAt
                            )
                            updateLastMessage(interimMessage, in: conversation.id)
                        }

                    case .status(let stepEvent):
                        if stepsStartedAt == nil { stepsStartedAt = assistantTimestamp }
                        var steps = currentSteps ?? []
                        steps.apply(stepEvent, thinkingLocked: thinkingDurationSeconds != nil)
                        currentSteps = steps
                        let interimMessage = ChatMessage(
                            id: assistantId,
                            role: .assistant,
                            content: finalContent,
                            timestamp: assistantTimestamp,
                            fileMetadata: currentFiles,
                            persona: assistantPersona,
                            steps: currentSteps,
                            thinkingDurationSeconds: thinkingDurationSeconds,
                            thinkingStartedAt: stepsStartedAt
                        )
                        updateLastMessage(interimMessage, in: conversation.id)

                    case .streamEnd(_, let full, _, let mood):
                        FinalMoodStore.shared.record(mood, messageId: assistantId)
                        if !full.isEmpty {
                            finalContent = full
                        }
                        // Usually already closed at the first answer chunk; this covers answer-less turns.
                        currentSteps?.finishAll()
                        if let stepsStartedAt, thinkingDurationSeconds == nil {
                            thinkingDurationSeconds = MessageStep.thinkingDuration(since: stepsStartedAt)
                        }
                        let interimMessage = ChatMessage(
                            id: assistantId,
                            role: .assistant,
                            content: finalContent,
                            timestamp: assistantTimestamp,
                            fileMetadata: currentFiles,
                            persona: assistantPersona,
                            steps: currentSteps,
                            thinkingDurationSeconds: thinkingDurationSeconds
                        )
                        updateLastMessage(interimMessage, in: conversation.id)
                        Haptic.impact(.light)   // response complete

                        // Persist AI message (best-effort) — steps/thinkingDurationSeconds
                        // included so cai-mcp-go stores them server-side, not just in this
                        // device's SwiftData cache (see BFFAPIService.persistMessage).
                        if let api = apiService, !finalContent.isEmpty {
                            Task {
                                try? await api.persistMessage(
                                    chatId: conversation.id,
                                    role: "AI",
                                    content: finalContent,
                                    steps: currentSteps,
                                    thinkingDurationSeconds: thinkingDurationSeconds
                                )
                            }
                        }

                        if !finalContent.isEmpty {
                            persistOutputFiles(from: finalContent, conversationId: conversation.id)
                        }

                    case .file(let file):
                        // Shown with the reply's next update (its text follows the tool call).
                        if currentFiles?.contains(where: { $0.s3Path == file.s3Path }) != true {
                            currentFiles = (currentFiles ?? []) + [file]
                        }

                    case .heartbeat:
                        break

                    case .error(let message, _, _):
                        // Remove the empty assistant placeholder — the alert already
                        // communicates the failure, and leaving it behind produced a
                        // permanently empty response bubble (no spinner, since isStreaming
                        // is about to end; no text, since none ever arrived).
                        removeTrailingEmptyAssistantPlaceholder(in: conversation.id)
                        print("[ChatManager] stream error: \(message)")
                        self.error = Self.serverErrorMessage

                    case .rateLimited(let period, let resetLabel, let resetInSeconds, let message):
                        removeTrailingEmptyAssistantPlaceholder(in: conversation.id)
                        wasRateLimited = true
                        rateLimitEventPeriod = period
                        rateLimitEventResetLabel = resetLabel
                        // Says when it resets; nothing switches on its own.
                        usageLimitNotice = UsageLimits.notice(period: period, resetInSeconds: resetInSeconds,
                                                              message: message)
                        Task { await loadRateLimit() }
                    }
                }
            } catch is CancellationError {
                // User stopped the stream — not an error.
            } catch ChatServiceError.unauthorized {
                // Token was rejected mid-stream (expired/revoked). Route to
                // sign-in rather than showing a generic error popup.
                authManager?.expireSession()
            } catch {
                // URLError(.cancelled) is a *different* type than Swift's native
                // CancellationError above — it's what URLSession actually throws when
                // stopStreaming()'s currentTask?.cancel() interrupts the in-flight read, so it
                // was slipping past the check above and surfacing "cancelled" as a raw, confusing
                // error alert on every user-initiated Stop instead of being treated the same way.
                if (error as? URLError)?.code != .cancelled {
                    print("[ChatManager] stream failed: \(error)")
                    self.error = Self.serverErrorMessage
                }
            }

            if !wasRateLimited, !Task.isCancelled, !finalContent.isEmpty {
                if let stepsStartedAt, thinkingDurationSeconds == nil {
                    thinkingDurationSeconds = MessageStep.thinkingDuration(since: stepsStartedAt)
                }
                currentSteps?.finishAll()
                assistantMessage = ChatMessage(
                    id: assistantId,
                    role: .assistant,
                    content: finalContent,
                    timestamp: assistantTimestamp,
                    fileMetadata: currentFiles,
                            persona: assistantPersona,
                    steps: currentSteps,
                    thinkingDurationSeconds: thinkingDurationSeconds
                )
                updateLastMessage(assistantMessage, in: conversation.id)
            }

            // The stream ended without any text and without an explicit error
            // (e.g. the backend returned an empty completion). Don't leave a
            // blank assistant bubble with nothing shown — surface a clear,
            // retryable message. Skipped on user-stop and on session expiry.
            if !Task.isCancelled,
               !wasRateLimited,
               finalContent.isEmpty,
               self.error == nil,
               authManager?.isAuthenticated != false {
                assistantMessage = ChatMessage(
                    id: assistantMessage.id,
                    role: .assistant,
                    content: "I couldn't generate a response for that. Please try rephrasing or send it again.",
                    timestamp: assistantMessage.timestamp,
                    fileMetadata: currentFiles,
                    persona: assistantMessage.persona,
                    // A turn can stream real reasoning steps and still end with no answer text
                    // (e.g. the backend's final completion came back empty) — omitting these would
                    // silently default them to nil via ChatMessage's memberwise init, wiping out a
                    // thinking card the user was actually watching. Mirrors cai-android's equivalent
                    // fix to ChatViewModel's blank-completion branch.
                    steps: currentSteps,
                    thinkingDurationSeconds: thinkingDurationSeconds
                )
                updateLastMessage(assistantMessage, in: conversation.id)
            }

            if !Task.isCancelled {
                recordCompletedTurnForTipEngine(assistantPersona: assistantPersona, wasRateLimited: wasRateLimited)
            }

            // A stopped stream's text so far, which the last once-a-second republish may not have.
            if Task.isCancelled, !finalContent.isEmpty {
                updateMessage(id: assistantId, content: finalContent, in: conversation.id)
            }
            liveAnswer.clear(messageID: assistantId)

            isStreaming = false
            // Guarded on identity: if the user stopped this stream and immediately sent another
            // message, streamingMessageId already points at the new turn's placeholder by the time
            // this (now-stale, cancelled) task reaches here — clearing it unconditionally would
            // incorrectly erase the new turn's streaming id. Mirrors cai-android's identity guard
            // on _streamingConversationId in ChatViewModel.continueSendingMessage's finally block.
            if streamingMessageId == assistantId { streamingMessageId = nil }
            endStreamBackgroundTask()

            // Now that the chat exists on the server (stream_start has fired),
            // call the title API. This avoids a 404 when the POST /title fires
            // before the backend has created the chat record.
            if isFirstMessage {
                updateConversationTitle(conversation.id, from: text)
            }

            // Persist the completed exchange locally
            if let conv = currentConversation {
                cacheConversations([conv])
                cacheMessages(conv.messages, for: conv.id)
            }
        }
    }

    /// - Parameter requestPromptOverride: When set, sent to the backend as
    ///   `ChatRequest.prompt` instead of `text` — used by the ST22 dump
    ///   decoder (bluefunda/cai-ios#182) to wrap the user's pasted dump in a
    ///   structured instruction template without cluttering their own chat
    ///   bubble (which always shows exactly what they typed/pasted).
    /// - Parameter personaOverride: When set, used as this message's persona
    ///   instead of the global default (bluefunda/cai-ios#205) — a one-off
    ///   override for this send only, resolved once here and never persisted;
    ///   the composer's own override state resets independently (#206).
    ///
    /// Convenience wrapper over `beginUserTurn`/`continueSendingMessage` for
    /// the common case where there's no attachment upload to wait on — the
    /// user message appears and the request fires in the same call, as before.
    func sendMessage(
        _ text: String,
        fileUrl: String? = nil,
        requestPromptOverride: String? = nil,
        personaOverride: Persona? = nil
    ) async {
        guard let pending = await beginUserTurn(text, fileUrl: fileUrl, personaOverride: personaOverride) else { return }
        await continueSendingMessage(
            pending, text: text, fileUrl: fileUrl, requestPromptOverride: requestPromptOverride
        )
    }

    func stopStreaming() async {
        guard let conversation = currentConversation else { return }
        guard isStreaming else {
            // The network side already finished — isRevealingLastMessage is the only reason
            // Stop is even visible right now (see its doc comment). Nothing to tell the server;
            // just snap the local reveal straight to the end instead of no-op'ing on a stream
            // that's already over. Still worth a cleanup pass: if the stream's natural end raced
            // with this tap and landed on a genuinely empty response, the placeholder was never
            // removed (the normal completion path only does that via .error/.rateLimited).
            guard isRevealingLastMessage else { return }
            didStopCurrentMessage = true
            stoppedMessageId = conversation.messages.last?.id
            removeTrailingEmptyAssistantPlaceholder(in: conversation.id)
            return
        }

        isStreaming = false
        stoppedMessageId = streamingMessageId
        streamingMessageId = nil
        didStopCurrentMessage = true
        streamingTask?.cancel()
        streamingTask = nil

        // Stopping before any content arrived at all otherwise left a permanently empty response
        // bubble behind — same fix as the .error/.rateLimited stream-end cases. Done here, before
        // the network round-trip below, rather than after: the cancelled streamingTask's loop only
        // notices cancellation on its next iteration (see the Task.isCancelled check added there),
        // so doing this cleanup after an awaited call gave it a whole extra window to interleave.
        removeTrailingEmptyAssistantPlaceholder(in: conversation.id)

        // The local stream reader is already cancelled above regardless — the UI always looks
        // stopped from here. But service.stopStreaming now actually surfaces a failure (cai-bff
        // waits for cai-llm-router's ack instead of a fire-and-forget publish — bluefunda/cai-ios
        // stop-fix), so a failure here means the *server* likely never got the signal and
        // generation may still be running. Surfacing it, rather than silently discarding it like
        // before, is the whole point of the fix: the user can at least tell something didn't land
        // instead of assuming Stop always works.
        do {
            try await service.stopStreaming(chatId: conversation.id)
        } catch {
            self.error = "Stop may not have reached the server — the response might keep going."
        }

        isStreaming = false
        endStreamBackgroundTask()
    }

    // Background/foreground reconciliation (beginStreamBackgroundTask,
    // endStreamBackgroundTask, noteBackgrounding, reconcileAfterBackground)
    // lives in ChatManager+Background.swift — split out to stay under
    // SwiftLint's file_length limit (bluefunda/cai-ios#261).
    //
    // Private message-mutation helpers (updateConversation, upsertConversation,
    // removeTrailingEmptyAssistantPlaceholder, updateLastMessage,
    // updateConversationTitle) live in ChatManager+MessageMutation.swift — split
    // out to stay under SwiftLint's type_body_length limit.

}

// MARK: - Data Loading
// Split from the main ChatManager body to stay under SwiftLint's
// type_body_length limit — extensions are measured independently even
// within the same file.
extension ChatManager {
    // MARK: - Conversations

    func newConversation(focus: Bool = true) {
        // Create a draft only — it is NOT added to history until the first
        // message is sent (see sendMessage → upsertConversation). This keeps
        // empty "New Chat" entries out of the sidebar when the user taps New
        // Chat without typing anything (ChatGPT-style).
        currentConversation = Conversation(
            id: UUID().uuidString,
            title: "New Chat",
            messages: [],
            model: selectedModel.id,
            createdAt: Date()
        )
        if focus { shouldAutoFocusInput = true }
    }

    func selectConversation(_ conversation: Conversation) {
        Haptic.selection()
        shouldAutoFocusInput = false
        // Re-tapping the open chat changes no id, so neither a load nor a scroll-settle
        // would run to clear the cover the sidebar raised before calling this.
        if currentConversation?.id == conversation.id {
            isSwitchingConversation = false
            return
        }
        currentConversation = conversation
        Task { await loadMessages(for: conversation.id) }
    }

    func deleteConversation(_ conversation: Conversation) {
        Haptic.impact(.rigid)
        conversations.removeAll { $0.id == conversation.id }
        if currentConversation?.id == conversation.id {
            currentConversation = conversations.first
        }
        deleteFromCache(conversation)
        Task { try? await fileStore.deleteAll(conversationId: conversation.id) }
    }

    private func loadInitialData() async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.loadChats() }
            group.addTask { await self.loadModels() }
            group.addTask { await self.loadMCPServers() }
            group.addTask { await self.loadGreeting() }
            group.addTask { await self.loadPersonas() }
            group.addTask { await self.refreshGitHubConnectionStatus() }
            group.addTask { await self.refreshFigmaConnectionStatus() }
            group.addTask { await self.refreshSAPConnectionStatus() }
            group.addTask { await self.refreshODataConnectionStatus() }
            group.addTask { await self.refreshOneTapConnectors() }
        }
    }

    // refreshGitHubConnectionStatus, refreshSAPConnectionStatus moved to
    // ChatManager+Connectors.swift (bluefunda/cai-ios#261 precedent) to stay under
    // SwiftLint's file_length limit — no behavior change.

    // loadChats moved to ChatManager+MessageHistory.swift (alongside loadMessages) to stay
    // under SwiftLint's file_length/type_body_length limits — no behavior change.

    func loadModels() async {
        guard let api = apiService else { return }

        do {
            let dtos = try await api.fetchModels()
            guard !dtos.isEmpty else { return }

            availableModels = dtos.map { dto in
                LLMModel(id: dto.id, name: dto.name, provider: dto.provider ?? dto.id)
            }

            // Keep selected model valid
            if !availableModels.contains(where: { $0.id == selectedModel.id }),
               let first = availableModels.first {
                selectedModel = first
            }
        } catch {
            // Fallback to hardcoded defaults already in place
            print("[ChatManager] loadModels error: \(error)")
        }
    }

    /// Refreshes the persona catalog from cai-mcp-go's `/personas` (via
    /// cai-bff), skipping the network round-trip entirely when the disk
    /// cache is still fresh — the catalog changes rarely, so there's no
    /// reason to pay latency for it on every launch. On failure, silently
    /// keeps whatever was already loaded (cache or hardcoded fallback): the
    /// persona lens is a display enhancement, never worth failing over.
    func loadPersonas() async {
        guard let api = apiService else { return }
        guard PersonaCatalog.isStale || availablePersonas.isEmpty else { return }

        do {
            let fetched = try await api.fetchPersonas()
            // The backend catalog includes a "general" entry (cai-mcp-go's
            // personas.yaml, wire_value ""), but General is a UI sentinel
            // reachable only by switching persona mode off — it was never
            // meant to be a selectable list item, matching the old
            // hardcoded-enum behavior (Persona.allCases.filter { != .general }).
            let selectable = fetched.filter { $0.id != Persona.general.id }
            guard !selectable.isEmpty else { return }

            availablePersonas = selectable.sorted { $0.order < $1.order }
            PersonaCatalog.store(availablePersonas)

            // Keep the current default/override valid if the catalog moved on
            // without them (e.g. a persona was retired server-side).
            if persona != .general, !availablePersonas.contains(where: { $0.id == persona.id }) {
                persona = .general
            }
        } catch {
            print("[ChatManager] loadPersonas error: \(error)")
        }
    }

    // loadMCPServers moved to ChatManager+Connectors.swift (bluefunda/cai-ios#261 precedent)
    // to stay under SwiftLint's file_length limit — no behavior change.

    func loadRateLimit() async {
        guard let api = apiService else { return }

        // Cleared here, not just on success — otherwise a stale error from an earlier failed
        // attempt (e.g. the very first fetch racing app cold start before auth/network was
        // ready) stays displayed through this entire new attempt, since RateLimitView's body
        // checks rateLimit == nil before falling through to rateLimitError. Without this, a
        // fresh in-flight retry incorrectly renders the old error screen instead of Loading.
        rateLimitError = nil

        do {
            let dto = try await api.fetchRateLimit()
            // 0 is a real, meaningful value (an explicitly configured "no cap" plan) — falling
            // back to it here for a *missing* field would make an invalid/stale backend response
            // (e.g. one still sending only daily/monthly fields) indistinguishable from a
            // genuinely unlimited plan. Only proceed once both are actually present.
            guard let hourlyLimit = dto.stats?.hourlyTokensLimit,
                  let weeklyLimit = dto.stats?.weeklyTokensLimit else {
                // Logs exactly what the backend actually sent so a real deployed-backend gap
                // (vs. a stale-client-state issue) is visible in the console instead of just
                // showing "missing required fields" with no way to see which ones or why.
                let hourlyStr = dto.stats?.hourlyTokensLimit.map(String.init) ?? "nil"
                let weeklyStr = dto.stats?.weeklyTokensLimit.map(String.init) ?? "nil"
                print("""
                [ChatManager] loadRateLimit: missing hourly/weekly limit fields. \
                planName=\(dto.stats?.planName ?? "nil") hourlyLimit=\(hourlyStr) \
                weeklyLimit=\(weeklyStr) statsIsNil=\(dto.stats == nil)
                """)
                rateLimitError = "Couldn't load usage data — the backend response is missing required fields"
                return
            }
            rateLimitError = nil
            rateLimit = RateLimitInfo(
                planName: dto.stats?.planName ?? "—",
                hourlyUsed: dto.stats?.hourlyTokensUsed ?? 0,
                hourlyLimit: hourlyLimit,
                weeklyUsed: dto.stats?.weeklyTokensUsed ?? 0,
                weeklyLimit: weeklyLimit,
                isBlocked: dto.isBlocked ?? false,
                blockReason: dto.blockReason,
                resetLabel: dto.resetLabel ?? RateLimitInfo.formatResetLabel(seconds: dto.resetInSeconds ?? 0),
                hourlyResetLabel: RateLimitInfo.formatResetLabel(seconds: dto.stats?.hourlyResetSeconds ?? 0),
                hourlyResetsAt: dto.stats?.hourlyResetSeconds.map { Date().addingTimeInterval(TimeInterval($0)) },
                weeklyResetsAt: dto.resetInSeconds.map { Date().addingTimeInterval(TimeInterval($0)) }
            )
        } catch {
            print("[ChatManager] loadRateLimit error: \(error)")
            rateLimitError = "Couldn't load usage data — \(error.localizedDescription)"
        }
    }

    private func loadGreeting() async {
        guard let api = apiService else { return }

        do {
            let dto = try await api.fetchGreetings()
            let text = dto.displayGreeting
            if !text.isEmpty { greeting = text }
        } catch {
            // Non-critical
        }
    }
}

// File Attachment Persistence and Stuck Chat Title Retry extensions live in
// ChatManager+FileHistory.swift (split out to stay under SwiftLint's
// file_length limit, bluefunda/cai-ios#261).

// MARK: - Supporting Models

struct Conversation: Identifiable, Equatable {
    let id: String
    var title: String
    var messages: [ChatMessage]
    var model: String
    let createdAt: Date
    /// Distinct from `messages.isEmpty` — tracks whether a live fetch has
    /// actually confirmed this conversation's message list, so a chat that
    /// genuinely has zero messages can be told apart from one that just
    /// hasn't been fetched yet (the "continuously loading" spinner on an
    /// empty chat). Only ever set by ChatManager.loadMessages.
    var messagesLoaded: Bool = false
    /// Pinned chats sit in their own section above the date-grouped list (cai-ios#335).
    var isPinned: Bool = false

    static func == (lhs: Conversation, rhs: Conversation) -> Bool { lhs.id == rhs.id }

    /// Markdown export of the whole transcript for the iOS share sheet.
    var markdownExport: String {
        var out = "# \(title)\n\n"
        for message in messages where !message.content.isEmpty {
            let who = message.role == .user ? "You" : "BlueFunda AI"
            out += "**\(who):** \(message.content)\n\n"
        }
        return out
    }

}

extension Conversation {
    init(from persisted: PersistedConversation) {
        self.id = persisted.id
        self.title = persisted.title
        self.model = persisted.model
        self.createdAt = persisted.createdAt
        self.messages = persisted.messages
            .sorted(by: { $0.timestamp < $1.timestamp })
            .compactMap { ChatMessage(from: $0) }
    }
}

// Reasoning effort, mirrors the cai web app's thinking-mode selector.
enum ThinkingMode: String, CaseIterable, Identifiable {
    case auto
    case quick
    case deep

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto:  return "Auto"
        case .quick: return "Quick Response"
        case .deep:  return "Think Deeper"
        }
    }

    var detail: String {
        switch self {
        case .auto:  return "Balanced speed and quality"
        case .quick: return "Answers right away"
        case .deep:  return "Thinks longer for better answers"
        }
    }

    var icon: String {
        switch self {
        case .auto:  return "wand.and.stars"
        case .quick: return "bolt"
        case .deep:  return "brain"
        }
    }
}

struct LLMModel: Identifiable, Hashable {
    let id: String
    let name: String
    let provider: String

    static let defaultModel = LLMModel(id: "groq", name: "Groq", provider: "Groq")

    static let defaultModels: [LLMModel] = [
        LLMModel(id: "groq",      name: "Groq",      provider: "Groq"),
        LLMModel(id: "gemini",    name: "Gemini",    provider: "Gemini"),
        LLMModel(id: "anthropic", name: "Anthropic", provider: "Anthropic"),
        LLMModel(id: "sarvam",    name: "Sarvam",    provider: "Sarvam"),
        LLMModel(id: "openai",    name: "OpenAI",    provider: "OpenAI"),
    ]
}

struct MCPServer: Identifiable, Hashable {
    let id: String
    let name: String        // technical ID sent to backend (e.g. "abaper-mcp")
    let url: String
    let description: String?
    /// Clean short display name (bluefunda/cai-mcp-go#262) — preferred over
    /// `description`, which may be more verbose ("GitHub MCP Server").
    let label: String?

    /// User-facing label: `label` from BFF when set, else `description`,
    /// else the technical name cleaned up (strip "-mcp", title-case each word).
    var displayName: String {
        if let l = label, !l.isEmpty { return l }
        if let d = description, !d.isEmpty { return d }
        return name
            .replacingOccurrences(of: "-mcp", with: "")
            .split(separator: "-")
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }
            .joined(separator: " ")
    }

    /// Matches cai-llm-router's `isGitHubMCP` exact-hostname check
    /// (internal/mcp/principal.go) — the only connector with a real,
    /// working OAuth connect flow so far (Settings → Connectors).
    var isGitHub: Bool { name == "github-mcp" }
    /// OAuth connect like GitHub's (bluefunda/infra#54); cai-mcp-go lists it only for allowed orgs.
    var isFigma: Bool { name == "figma-mcp" }

    /// No OAuth or credential form for this one — "Connect" just adds this
    /// server's id to `ChatManager.locallyConnectedServerIDs`, no backend call.
    var isSalesTracker: Bool { displayName.lowercased() == "sales tracker" }

    /// Apollo.io (apollo-mcp): the server holds one shared Apollo sign-in, so there's
    /// nothing for the user to sign in to — connected with one tap, stored per user in
    /// cai-bff (`ChatManager.connectedOneTapNames`) like the other connectors.
    var isApollo: Bool { name == "apollo-mcp" }

    var isABAPer: Bool { displayName.lowercased() == "abaper" }
    var isSAPAnalytics: Bool { displayName.lowercased() == "sap analytics" }
    /// odata-mcp (labelled "SAP Analytics"): connected with its own host/credentials form.
    var isOData: Bool { name == "cai-odata-cache" }

    /// SF Symbol for connector rows (Settings → Agents, composer's Agents
    /// tab) — every connector except GitHub, Figma and ABAPer, which use their real
    /// marks ("GitHubMark", "FigmaMark", "ABAPerMark" assets) instead of a generic
    /// symbol; callers branch on `isGitHub`/`isFigma`/`isABAPer` separately since
    /// that's a different Image initializer. Their symbols below are only fallbacks.
    var connectorIconName: String {
        if isFigma { return "pencil.and.ruler" }
        if isABAPer { return "curlybraces" }
        // "Reports from your system" — a neutral symbol, not SAP's logo (trademark).
        if isOData || isSAPAnalytics { return "chart.bar.doc.horizontal" }
        if isSalesTracker { return "chart.line.uptrend.xyaxis" }
        if isApollo { return "person.fill.viewfinder" }
        if isKB { return "book" }
        if isBlender { return "cube" }
        if isImage { return "photo" }
        return "brain.head.profile"
    }
}
