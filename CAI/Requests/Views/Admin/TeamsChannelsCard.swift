import SwiftUI

// MARK: - Teams notifications
// The Microsoft Teams channels a tenant posts change request events to (web
// admin/TeamsChannelsCard.js): approval needed, approved, rejected, completed, owner assigned,
// mentioned. Each channel posts through its Workflows webhook, which is write-only: sent on
// create and update, never returned (the list shows its host). Hidden when the caller can't
// manage channels.

struct RQTeamsChannel: Decodable, Identifiable, Equatable {
    let id: String
    var name: String
    var events: [String]
    var enabled: Bool
    var webhookUrlHint: String?
    var status: String?

    private enum CodingKeys: String, CodingKey { case id, name, events, enabled, webhookUrlHint, status, lastStatus }

    init(id: String, name: String, events: [String], enabled: Bool = true, webhookUrlHint: String? = nil) {
        self.id = id
        self.name = name
        self.events = events
        self.enabled = enabled
        self.webhookUrlHint = webhookUrlHint
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let number = try? c.decode(Int.self, forKey: .id) {
            id = String(number)
        } else {
            id = (try? c.decode(String.self, forKey: .id)) ?? UUID().uuidString
        }
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? nil ?? ""
        events = ((try? c.decodeIfPresent([String].self, forKey: .events)) ?? nil) ?? []
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? nil ?? true
        webhookUrlHint = (try? c.decodeIfPresent(String.self, forKey: .webhookUrlHint)) ?? nil
        status = ((try? c.decodeIfPresent(String.self, forKey: .lastStatus)) ?? nil)
            ?? ((try? c.decodeIfPresent(String.self, forKey: .status)) ?? nil)
    }
}

struct RQTeamsEventType: Decodable, Identifiable, Equatable {
    let type: String
    var description: String = ""
    var available = true
    var id: String { type }

    private enum CodingKeys: String, CodingKey { case type, description, available }

    init(type: String, description: String, available: Bool = true) {
        self.type = type
        self.description = description
        self.available = available
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = try c.decode(String.self, forKey: .type)
        description = (try? c.decodeIfPresent(String.self, forKey: .description)) ?? nil ?? ""
        available = (try? c.decodeIfPresent(Bool.self, forKey: .available)) ?? nil ?? true
    }

    /// The events a channel can subscribe to, when the server doesn't list them.
    static let fallback: [RQTeamsEventType] = [
        RQTeamsEventType(type: "cr.approval_requested", description: "A workflow step is waiting on approvers"),
        RQTeamsEventType(type: "cr.approved", description: "A workflow step was approved"),
        RQTeamsEventType(type: "cr.rejected", description: "A workflow step was rejected"),
        RQTeamsEventType(type: "cr.completed", description: "A change request was completed"),
        RQTeamsEventType(type: "cr.owner_assigned", description: "Someone was made the owner of a stage"),
        RQTeamsEventType(type: "comment.mentioned", description: "Someone was @mentioned in a comment")
    ]

    static func label(_ type: String) -> String {
        [
            "cr.approval_requested": "Approval needed", "cr.approved": "Approved", "cr.rejected": "Rejected",
            "cr.completed": "Completed", "cr.owner_assigned": "Owner assigned", "comment.mentioned": "Mentioned"
        ][type] ?? type
    }
}

/// Answers a bare list or one wrapped under any key (`{channels: [...]}`, `{eventTypes: [...]}`).
struct RQLooseList<Item: Decodable>: Decodable {
    let items: [Item]

    init(from decoder: Decoder) throws {
        if let list = try? decoder.singleValueContainer().decode([Item].self) {
            items = list
        } else {
            items = (try? RQListEnvelope<Item>(from: decoder))?.items ?? []
        }
    }
}

struct TeamsChannelPayload: Encodable, Equatable {
    var name: String?
    var kind: String?
    var webhookUrl: String?
    var events: [String]?
    var enabled: Bool?
}

protocol TeamsChannelsServicing {
    func channels() async throws -> [RQTeamsChannel]
    func eventTypes() async throws -> [RQTeamsEventType]
    func create(_ payload: TeamsChannelPayload) async throws
    func update(id: String, _ payload: TeamsChannelPayload) async throws
    func delete(id: String) async throws
    func test(id: String) async throws
}

struct TeamsChannelsService: TeamsChannelsServicing {
    let client: RequestsAPIClient
    private static let path = "/notifications/channels"

    private static func path(_ id: String) -> String {
        "\(path)/\(id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id)"
    }

    func channels() async throws -> [RQTeamsChannel] {
        let list: RQLooseList<RQTeamsChannel> = try await client.get(Self.path)
        return list.items
    }

    func eventTypes() async throws -> [RQTeamsEventType] {
        let list: RQLooseList<RQTeamsEventType> = try await client.get("/notifications/event-types")
        return list.items
    }

    func create(_ payload: TeamsChannelPayload) async throws {
        var body = payload
        body.kind = "teams"
        try await client.postDiscardingResponse(Self.path, body: body)
    }

    func update(id: String, _ payload: TeamsChannelPayload) async throws {
        try await client.patchDiscardingResponse(Self.path(id), body: payload)
    }

    func delete(id: String) async throws {
        try await client.deleteDiscardingResponse(Self.path(id))
    }

    func test(id: String) async throws {
        try await client.postDiscardingResponse(Self.path(id) + "/test", body: [String: String]())
    }
}

// MARK: - Card

struct TeamsChannelsCard: View {
    let service: TeamsChannelsServicing
    /// nil until loaded; stays nil (card hidden) when the caller can't manage channels.
    @State private var channels: [RQTeamsChannel]?
    @State private var eventTypes: [RQTeamsEventType] = RQTeamsEventType.fallback
    @State private var editing: RQTeamsChannel?
    @State private var isAdding = false
    @State private var deleting: RQTeamsChannel?
    @State private var error: String?
    @State private var notes: [String: String] = [:]
    @State private var busy: Set<String> = []

    var body: some View {
        Group {
            if let channels {
                VStack(alignment: .leading, spacing: BFSpacing._3) {
                    HStack(spacing: 8) {
                        Image(systemName: "person.3.sequence")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(BFColor.primary)
                        Text("Teams notifications").font(RQFont.rowTitle)
                        Text("\(channels.count)").font(RQFont.meta).foregroundStyle(.secondary).monospacedDigit()
                        Spacer()
                        Button {
                            isAdding = true
                        } label: {
                            Label("Add channel", systemImage: "plus")
                        }
                        .font(RQFont.meta)
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("admin.teams.add")
                    }
                    Text("Post change request events to a Microsoft Teams channel: approvals and decisions, new stage "
                         + "owners and @mentions. Owner and mention cards @mention the person, so Teams alerts them. "
                         + "Messages stay private.")
                        .font(RQFont.meta)
                        .foregroundStyle(.secondary)
                    if let error {
                        Text(error).font(RQFont.meta).foregroundStyle(BFColor.statusRedText)
                    }
                    if channels.isEmpty {
                        Text("No Teams channels yet.").font(RQFont.meta).foregroundStyle(.tertiary)
                    }
                    ForEach(Array(channels.enumerated()), id: \.element.id) { index, channel in
                        if index > 0 { Divider() }
                        row(channel)
                    }
                }
                .padding(BFSpacing._3)
                .background(BFColor.surfaceRaised, in: RoundedRectangle(cornerRadius: BFRadius.lg))
                .overlay(RoundedRectangle(cornerRadius: BFRadius.lg).stroke(BFColor.hairline))
            }
        }
        .task { await load() }
        .sheet(isPresented: $isAdding) {
            TeamsChannelSheet(channel: nil, eventTypes: eventTypes, service: service) { await load() }
        }
        .sheet(item: $editing) { channel in
            TeamsChannelSheet(channel: channel, eventTypes: eventTypes, service: service) { await load() }
        }
        .confirmationDialog("Delete Teams channel?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), titleVisibility: .visible, presenting: deleting) { channel in
            Button("Delete", role: .destructive) {
                Task {
                    do {
                        try await service.delete(id: channel.id)
                        await load()
                    } catch {
                        self.error = error.localizedDescription
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { channel in
            Text("\(channel.name) stops getting change request events.")
        }
    }

    private func row(_ channel: RQTeamsChannel) -> some View {
        HStack(alignment: .top, spacing: BFSpacing._2) {
            VStack(alignment: .leading, spacing: 2) {
                Text(channel.name).font(RQFont.body)
                Text(channel.events.map(RQTeamsEventType.label).joined(separator: " · ").ifEmpty("No events"))
                    .font(RQFont.meta).foregroundStyle(.secondary)
                let detail = [channel.webhookUrlHint, channel.status].compactMap { $0 }.filter { !$0.isEmpty }
                if !detail.isEmpty {
                    Text(detail.joined(separator: " · ")).font(RQFont.meta).foregroundStyle(.tertiary)
                }
                if let note = notes[channel.id] {
                    Text(note).font(RQFont.meta).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Menu {
                Button("Send test card", systemImage: "paperplane") { Task { await sendTest(channel) } }
                    .disabled(!channel.enabled)
                Button("Edit", systemImage: "pencil") { editing = channel }
                Button("Delete", systemImage: "trash", role: .destructive) { deleting = channel }
            } label: {
                Image(systemName: "ellipsis").frame(width: 28, height: 28).contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(busy.contains(channel.id))
            Toggle("\(channel.name) enabled", isOn: Binding(
                get: { channel.enabled },
                set: { enabled in Task { await setEnabled(channel, enabled) } }
            ))
            .labelsHidden()
            .disabled(busy.contains(channel.id))
        }
    }

    private func load() async {
        do {
            channels = try await service.channels()
            error = nil
            if let types = try? await service.eventTypes(), !types.isEmpty { eventTypes = types }
        } catch {
            // 403 / 404: the caller can't manage channels, or the backend has none: hidden.
            channels = nil
        }
    }

    private func setEnabled(_ channel: RQTeamsChannel, _ enabled: Bool) async {
        busy.insert(channel.id)
        defer { busy.remove(channel.id) }
        do {
            try await service.update(id: channel.id, TeamsChannelPayload(enabled: enabled))
            await load()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func sendTest(_ channel: RQTeamsChannel) async {
        busy.insert(channel.id)
        defer { busy.remove(channel.id) }
        do {
            try await service.test(id: channel.id)
            notes[channel.id] = "Test card sent. Check the channel in Teams."
        } catch {
            notes[channel.id] = "Couldn't send the test card: \(error.localizedDescription)"
        }
    }
}

private extension String {
    func ifEmpty(_ fallback: String) -> String { isEmpty ? fallback : self }
}

private struct TeamsChannelSheet: View {
    let channel: RQTeamsChannel?
    let eventTypes: [RQTeamsEventType]
    let service: TeamsChannelsServicing
    let onSaved: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var webhookUrl = ""
    @State private var events: Set<String> = []
    @State private var isSaving = false
    @State private var error: String?

    private var isEditing: Bool { channel != nil }

    private var canSave: Bool {
        !isSaving && !name.trimmingCharacters(in: .whitespaces).isEmpty && !events.isEmpty
            && (isEditing || !webhookUrl.trimmingCharacters(in: .whitespaces).isEmpty)
    }

    var body: some View {
        NavigationStack {
            Form {
                if let error {
                    Text(error).foregroundStyle(BFColor.statusRedText).font(RQFont.meta)
                }
                Section("Name") {
                    TextField("e.g. Change approvals", text: $name)
                }
                Section {
                    TextField(isEditing ? "Unchanged (\(channel?.webhookUrlHint ?? "saved"))" : "https://…logic.azure.com/…",
                              text: $webhookUrl)
                        .textContentType(.URL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("Workflows webhook URL")
                } footer: {
                    Text("In Teams: open the channel → ⋯ → Workflows → “Post to a channel when a webhook request is "
                         + "received”, then copy its URL here.")
                }
                Section("Post these events") {
                    ForEach(eventTypes.filter(\.available)) { type in
                        Toggle(isOn: Binding(
                            get: { events.contains(type.type) },
                            set: { on in if on { events.insert(type.type) } else { events.remove(type.type) } }
                        )) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(RQTeamsEventType.label(type.type))
                                if !type.description.isEmpty {
                                    Text(type.description).font(RQFont.meta).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle(isEditing ? "Edit Teams channel" : "Add Teams channel")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await save() } }
                        .disabled(!canSave)
                        .accessibilityIdentifier("admin.teams.save")
                }
            }
            .onAppear {
                name = channel?.name ?? ""
                events = Set(channel?.events ?? RQTeamsEventType.fallback.map(\.type))
            }
        }
    }

    private func save() async {
        isSaving = true
        defer { isSaving = false }
        let url = webhookUrl.trimmingCharacters(in: .whitespaces)
        let payload = TeamsChannelPayload(name: name.trimmingCharacters(in: .whitespaces),
                                          webhookUrl: url.isEmpty ? nil : url,
                                          events: eventTypes.map(\.type).filter(events.contains)
                                            + events.filter { type in !eventTypes.contains { $0.type == type } }.sorted(),
                                          enabled: isEditing ? nil : true)
        do {
            if let channel {
                try await service.update(id: channel.id, payload)
            } else {
                try await service.create(payload)
            }
            await onSaved()
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
