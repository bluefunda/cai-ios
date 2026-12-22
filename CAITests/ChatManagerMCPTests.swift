import XCTest
@testable import CAI

// MARK: - Multi-MCP Wire Format & Per-Conversation Scoping Tests
// Covers bluefunda/cai-ios#171 (send the full enabledMCPServers list instead
// of collapsing to nil) and bluefunda/cai-ios#172 (scope enabledMCPServers
// per-conversation instead of one global set).

@MainActor
final class ChatManagerMCPTests: XCTestCase {

    private func makeServer(_ id: String, name: String? = nil, url: String = "http://example/mcp") -> MCPServer {
        MCPServer(id: id, name: name ?? id, url: url, description: nil, label: nil)
    }

    /// sendMessage() kicks off streaming in a detached `Task` and returns as
    /// soon as it's scheduled — it does not await the request actually
    /// reaching the service. Poll for it instead of asserting immediately.
    private func waitForCondition(timeout: TimeInterval = 3, _ condition: @escaping () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    // MARK: - ChatRequest.toJSON() wire format

    func test_toJSON_includesMcpServersWhenMultipleSet() {
        let request = ChatRequest(
            chatId: "c1",
            prompt: "hi",
            model: "auto",
            mcpServers: [
                MCPServerRef(name: "abaper-mcp", url: "http://abaper-mcp:8015/sse"),
                MCPServerRef(name: "github-mcp", url: nil)
            ]
        )
        let json = request.toJSON(userId: "u1", realm: "individual")

        guard let servers = json["mcpServers"] as? [[String: Any]] else {
            return XCTFail("expected mcpServers array in JSON payload")
        }
        XCTAssertEqual(servers.count, 2)
        XCTAssertEqual(servers[0]["name"] as? String, "abaper-mcp")
        XCTAssertEqual(servers[0]["url"] as? String, "http://abaper-mcp:8015/sse")
        XCTAssertEqual(servers[1]["name"] as? String, "github-mcp")
        XCTAssertNil(servers[1]["url"], "url key should be omitted, not sent as null, when a ref has no URL")
    }

    func test_toJSON_omitsMcpServersWhenNil() {
        let request = ChatRequest(chatId: "c1", prompt: "hi", model: "auto", mcpServers: nil)
        let json = request.toJSON(userId: "u1", realm: "individual")
        XCTAssertNil(json["mcpServers"])
    }

    func test_toJSON_omitsMcpServersWhenEmpty() {
        let request = ChatRequest(chatId: "c1", prompt: "hi", model: "auto", mcpServers: [])
        let json = request.toJSON(userId: "u1", realm: "individual")
        XCTAssertNil(json["mcpServers"])
    }

    // MARK: - ChatManager.sendMessage — wire-format flip (#171)

    func test_sendMessage_singleServer_usesListWithDefaultFetchTool() async {
        let mock = MockChatService()
        let chatManager = ChatManager(service: mock)
        let server = makeServer("github-mcp", url: "http://github-mcp:8020/mcp")
        chatManager.availableMCPServers = [server]
        chatManager.enabledMCPServers = [server.id]

        await chatManager.sendMessage("hello")
        await waitForCondition { mock.sendMessageCalled }

        // bluefunda/cai-ios#338: a single enabled agent must not take the legacy singular-field path.
        XCTAssertNil(mock.lastRequest?.mcpServerName)
        XCTAssertNil(mock.lastRequest?.mcpServerURL)
        // Named-agent routing excludes cai-llm-router's default tools — must not request it.
        XCTAssertNil(mock.lastRequest?.agentName)
        let names = Set((mock.lastRequest?.mcpServers ?? []).map(\.name))
        XCTAssertEqual(names, [server.name, "fetch-mcp"], "must still include the default web-fetch tool")
    }

    func test_sendMessage_multipleServers_populatesMcpServersListWithDefaultFetchTool() async {
        let mock = MockChatService()
        let chatManager = ChatManager(service: mock)
        let serverA = makeServer("abaper-mcp", url: "http://abaper-mcp:8015/sse")
        let serverB = makeServer("github-mcp", url: "http://github-mcp:8020/mcp")
        chatManager.availableMCPServers = [serverA, serverB]
        chatManager.enabledMCPServers = [serverA.id, serverB.id]

        await chatManager.sendMessage("hello")
        await waitForCondition { mock.sendMessageCalled }

        // The multi-select path must not also populate the legacy singular field.
        XCTAssertNil(mock.lastRequest?.mcpServerName)
        XCTAssertNil(mock.lastRequest?.mcpServerURL)
        let names = Set((mock.lastRequest?.mcpServers ?? []).map(\.name))
        XCTAssertEqual(names, [serverA.name, serverB.name, "fetch-mcp"])
    }

    func test_sendMessage_singleServer_alreadyNamedFetchMcp_isNotDuplicated() async {
        let mock = MockChatService()
        let chatManager = ChatManager(service: mock)
        let server = makeServer("fetch-mcp", url: "http://fetch-mcp:8023/mcp")
        chatManager.availableMCPServers = [server]
        chatManager.enabledMCPServers = [server.id]

        await chatManager.sendMessage("hello")
        await waitForCondition { mock.sendMessageCalled }

        // Must not send a duplicate fetch-mcp entry when it's already the enabled server.
        let servers = mock.lastRequest?.mcpServers ?? []
        XCTAssertEqual(servers.count, 1)
    }

    func test_sendMessage_noServersEnabled_sendsNoMcpFields() async {
        let mock = MockChatService()
        let chatManager = ChatManager(service: mock)
        chatManager.availableMCPServers = [makeServer("abaper-mcp")]
        chatManager.enabledMCPServers = []

        await chatManager.sendMessage("hello")
        await waitForCondition { mock.sendMessageCalled }

        XCTAssertTrue(mock.sendMessageCalled)
        XCTAssertNil(mock.lastRequest?.mcpServerName)
        XCTAssertNil(mock.lastRequest?.mcpServerURL)
        XCTAssertNil(mock.lastRequest?.mcpServers)
    }

    // MARK: - Per-conversation scoping (#172)

    func test_switchingConversations_isolatesEnabledMCPServers() {
        let chatManager = ChatManager(service: MockChatService())
        let serverA = makeServer("abaper-mcp")
        let serverB = makeServer("github-mcp")
        chatManager.availableMCPServers = [serverA, serverB]

        let conversationA = Conversation(id: "conv-a", title: "A", messages: [], model: "auto", createdAt: Date())
        let conversationB = Conversation(id: "conv-b", title: "B", messages: [], model: "auto", createdAt: Date())

        chatManager.currentConversation = conversationA
        chatManager.enabledMCPServers = [serverA.id]

        // Switching to a never-seen conversation must default to no tools,
        // not inherit conversation A's selection.
        chatManager.currentConversation = conversationB
        XCTAssertTrue(chatManager.enabledMCPServers.isEmpty)

        chatManager.enabledMCPServers = [serverB.id]

        // Switching back to A must restore exactly what A had, unaffected by B.
        chatManager.currentConversation = conversationA
        XCTAssertEqual(chatManager.enabledMCPServers, [serverA.id])

        // And B must still have its own selection intact.
        chatManager.currentConversation = conversationB
        XCTAssertEqual(chatManager.enabledMCPServers, [serverB.id])
    }

    func test_inPlaceConversationUpdate_doesNotResetEnabledMCPServers() {
        let chatManager = ChatManager(service: MockChatService())
        let server = makeServer("abaper-mcp")
        chatManager.availableMCPServers = [server]

        var conversation = Conversation(id: "conv-a", title: "A", messages: [], model: "auto", createdAt: Date())
        chatManager.currentConversation = conversation
        chatManager.enabledMCPServers = [server.id]

        // Same id, updated content (e.g. loadMessages replacing the struct
        // with a fresher copy) — must NOT be treated as a conversation switch.
        conversation.title = "A (renamed)"
        chatManager.currentConversation = conversation

        XCTAssertEqual(chatManager.enabledMCPServers, [server.id])
    }

    func test_disconnect_clearsPerConversationMCPState() async {
        let chatManager = ChatManager(service: MockChatService())
        let server = makeServer("abaper-mcp")
        chatManager.availableMCPServers = [server]

        let conversationA = Conversation(id: "conv-a", title: "A", messages: [], model: "auto", createdAt: Date())
        chatManager.currentConversation = conversationA
        chatManager.enabledMCPServers = [server.id]

        await chatManager.disconnect()

        chatManager.currentConversation = conversationA
        XCTAssertTrue(chatManager.enabledMCPServers.isEmpty, "per-conversation tool state must not survive disconnect/logout")
    }

    // MARK: - Apollo.io (per-user one-tap connector)

    func test_apollo_isRecognisedByServerName() {
        let apollo = MCPServer(id: "9", name: "apollo-mcp", url: "http://apollo-mcp:8009/mcp", description: nil, label: "Apollo.io")
        XCTAssertTrue(apollo.isApollo)
        XCTAssertEqual(apollo.connectorIconName, "person.fill.viewfinder")

        let lookalike = MCPServer(id: "x", name: "other-mcp", url: "http://x/mcp", description: nil, label: "Apollo.io")
        XCTAssertFalse(lookalike.isApollo, "matched by server name, not label")
    }

    func test_apollo_connectedFollowsTheUsersServerSideConnection() {
        let chatManager = ChatManager(service: MockChatService())
        let apollo = MCPServer(id: "9", name: "apollo-mcp", url: "http://apollo-mcp:8009/mcp", description: nil, label: "Apollo.io")
        chatManager.availableMCPServers = [apollo]
        // A device-local flip no longer connects it: only the user's cai-bff connection does.
        let saved = chatManager.locallyConnectedServerIDs
        defer { chatManager.locallyConnectedServerIDs = saved }
        chatManager.locallyConnectedServerIDs = ["9"]
        chatManager.connectedOneTapNames = []
        XCTAssertFalse(chatManager.connectedMCPServers.contains(where: { $0.id == "9" }))

        chatManager.connectedOneTapNames = ["apollo-mcp"]
        XCTAssertTrue(chatManager.connectedMCPServers.contains(where: { $0.id == "9" }))

        chatManager.resetConnectorConnections()
        XCTAssertTrue(chatManager.connectedOneTapNames.isEmpty, "sign-out clears it")
    }

    // MARK: - BlueFunda KB (built-in agent)

    private let kb = MCPServer(
        id: "10", name: "kb-mcp", url: "http://mcp-gateway:3000/kb-mcp", description: nil, label: "BlueFunda KB"
    )

    func test_kb_isRecognisedByServerName() {
        XCTAssertTrue(kb.isKB)
        XCTAssertTrue(kb.isBuiltIn)
        XCTAssertEqual(kb.connectorIconName, "book")

        let lookalike = MCPServer(
            id: "x", name: "other-mcp", url: "http://x/mcp", description: nil, label: "BlueFunda KB"
        )
        XCTAssertFalse(lookalike.isKB, "matched by server name, not label")
        XCTAssertFalse(lookalike.isBuiltIn)
    }

    func test_blender_isBuiltIn() {
        let blender = MCPServer(
            id: "11", name: "blender-mcp", url: "http://mcp-gateway:3000/blender-mcp",
            description: nil, label: "Blender"
        )
        XCTAssertTrue(blender.isBlender)
        XCTAssertTrue(blender.isBuiltIn, "nothing to connect: shown as Included, on in new chats")
        XCTAssertEqual(blender.connectorIconName, "cube")
        XCTAssertFalse(kb.isBlender)
    }

    func test_image_isBuiltIn() {
        let image = MCPServer(
            id: "12", name: "image-mcp", url: "http://mcp-gateway:3000/image-mcp",
            description: nil, label: "Image"
        )
        XCTAssertTrue(image.isImage)
        XCTAssertTrue(image.isBuiltIn, "nothing to connect: shown as Included, on in new chats")
        XCTAssertEqual(image.connectorIconName, "photo")
        XCTAssertFalse(kb.isImage)

        let lookalike = MCPServer(
            id: "x", name: "other-mcp", url: "http://x/mcp", description: nil, label: "Image"
        )
        XCTAssertFalse(lookalike.isImage, "matched by server name, not label")
        XCTAssertFalse(lookalike.isBuiltIn)
    }

    func test_kb_allowedOnlyForTRMMembersWithABlueFundaEmail() {
        XCTAssertTrue(MCPServer.isKBAllowed(organizations: ["trm"], email: "dev@bluefunda.com"))
        XCTAssertTrue(MCPServer.isKBAllowed(organizations: ["acme", "trm"], email: "Dev@BlueFunda.com"))
        XCTAssertFalse(MCPServer.isKBAllowed(organizations: ["trm"], email: "dev@gmail.com"), "trm alone isn't enough")
        XCTAssertFalse(MCPServer.isKBAllowed(organizations: ["acme"], email: "dev@bluefunda.com"), "the email alone isn't enough")
        XCTAssertFalse(MCPServer.isKBAllowed(organizations: [], email: "dev@bluefunda.com"))
        XCTAssertFalse(MCPServer.isKBAllowed(organizations: ["trm"], email: "dev@notbluefunda.com"))
        XCTAssertFalse(MCPServer.isKBAllowed(organizations: ["trm"], email: ""))
    }

    func test_kb_listedOnlyForAllowedUsers_otherServersUntouched() {
        let apollo = makeServer("9", name: "apollo-mcp")
        let allowed = ChatManager.listableMCPServers(
            [apollo, kb], organizations: ["trm"], email: "dev@bluefunda.com"
        )
        XCTAssertEqual(allowed.map(\.name), ["apollo-mcp", "kb-mcp"])

        let refused = ChatManager.listableMCPServers([apollo, kb], organizations: ["trm"], email: "dev@gmail.com")
        XCTAssertEqual(refused.map(\.name), ["apollo-mcp"])
    }

    func test_kb_countsAsConnectedWithoutAnyConnection_whenListed() {
        let chatManager = ChatManager(service: MockChatService())
        let saved = chatManager.locallyConnectedServerIDs
        defer { chatManager.locallyConnectedServerIDs = saved }
        chatManager.locallyConnectedServerIDs = []
        chatManager.connectedOneTapNames = []
        chatManager.availableMCPServers = [kb, makeServer("9", name: "apollo-mcp")]
        XCTAssertEqual(chatManager.connectedMCPServers.map(\.name), ["kb-mcp"])
        XCTAssertTrue(chatManager.defaultConnectedMCPServerIDs.contains("10"), "on in every new chat")

        chatManager.availableMCPServers = [makeServer("9", name: "apollo-mcp")]
        XCTAssertTrue(chatManager.connectedMCPServers.isEmpty, "not listed → not connected")
    }
}
