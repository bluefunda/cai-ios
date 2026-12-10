import SwiftUI

/// Ported from trm-ios. Status, Priority (severity), Type, Request Owner, and Assignee — trm's own "filter
/// drawer" facets (see ChangeRequestFilter's doc comments), edited as a local draft and only
/// committed to the view model on Apply so Owner/Assignee/Severity/Type batch into a single
/// refetch instead of one per field. Priority, Type and the people come from the same lists
/// the web's filter uses (severities, request types, users), and are sent as ids.
///
/// A project's list passes `people` (its team, without you): those are offered after Me,
/// as the web's project Filter does, instead of every user.
struct ChangeRequestFilterSheet: View {
    @ObservedObject var model: ChangeRequestListViewModel
    var people: [UserOption]? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.requestsServices) private var services

    @State private var status: ChangeRequestStatus?
    @State private var draft = ChangeRequestAdvancedFilters()
    @State private var severities: [SeverityOption] = []
    @State private var requestTypes: [RequestTypeOption] = []
    @State private var users: [UserOption] = []

    var body: some View {
        NavigationStack {
            Form {
                Section("Status") {
                    Picker("Status", selection: $status) {
                        Text("Any").tag(ChangeRequestStatus?.none)
                        ForEach(ChangeRequestStatus.filterCases, id: \.self) { status in
                            Text(status.style.label).tag(ChangeRequestStatus?.some(status))
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }

                Section("Classification") {
                    Picker("Priority", selection: $draft.severity) {
                        Text("Any").tag(String?.none)
                        ForEach(severities) { severity in
                            Text(severity.type).tag(String?.some(severity.id))
                        }
                    }
                    Picker("Type", selection: $draft.requestTypeId) {
                        Text("Any").tag(String?.none)
                        ForEach(requestTypes) { type in
                            Text(type.type).tag(String?.some(type.id))
                        }
                    }
                }

                Section("People") {
                    PersonPicker(title: "Request owner", isMe: $draft.ownerIsMe, userId: $draft.ownerId, users: users)
                    PersonPicker(title: "Assignee", isMe: $draft.assigneeIsMe, userId: $draft.assigneeId, users: users)
                }
            }
            .navigationTitle("Filter")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    // Clears every filter: any status, priority and type, anyone's requests.
                    Button("Reset") {
                        status = nil
                        draft = .anyone
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") {
                        model.setStatusFilter(status)
                        model.rememberFilterLabels(labels(for: draft))
                        model.advancedFilters = draft
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .task { await loadOptions() }
        }
        .onAppear {
            status = model.statusFilter
            draft = model.advancedFilters
        }
    }

    /// The picked ids' names, for the list's filter chips.
    private func labels(for filters: ChangeRequestAdvancedFilters) -> [String: String] {
        var labels: [String: String] = [:]
        for id in [filters.ownerId, filters.assigneeId].compactMap({ $0 }) {
            if let name = users.first(where: { $0.id == id })?.name { labels[id] = name }
        }
        if let id = filters.severity, let name = severities.first(where: { $0.id == id })?.type { labels[id] = name }
        if let id = filters.requestTypeId, let name = requestTypes.first(where: { $0.id == id })?.type { labels[id] = name }
        return labels
    }

    private func loadOptions() async {
        if let people { users = people }
        guard let reference = services?.referenceDataService, severities.isEmpty else { return }
        async let sv = try? reference.severities(forceRefresh: false)
        async let rt = try? reference.requestTypes(forceRefresh: false)
        let (loadedSeverities, loadedTypes) = await (sv, rt)
        severities = loadedSeverities ?? []
        requestTypes = loadedTypes ?? []
        guard people == nil else { return }
        let loadedUsers = try? await reference.users(forceRefresh: false)
        users = (loadedUsers ?? []).sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

/// Anyone, Me, or one person from the user list — the web lists every user for Request
/// Owner and Assignee. The people open as a searchable list, since there can be many.
private enum PersonChoice: Hashable { case anyone, me, user(String) }

private struct PersonPicker: View {
    let title: String
    @Binding var isMe: Bool
    @Binding var userId: String?
    let users: [UserOption]

    private var choice: Binding<PersonChoice> {
        Binding(
            get: { isMe ? .me : userId.map(PersonChoice.user) ?? .anyone },
            set: { newValue in
                switch newValue {
                case .anyone: isMe = false; userId = nil
                case .me: isMe = true; userId = nil
                case .user(let id): isMe = false; userId = id
                }
            }
        )
    }

    private var currentLabel: String {
        switch choice.wrappedValue {
        case .anyone: return "Anyone"
        case .me: return "Me"
        case .user(let id): return users.first { $0.id == id }?.name ?? "Someone"
        }
    }

    var body: some View {
        NavigationLink {
            PersonChoiceList(title: title, choice: choice, users: users)
        } label: {
            LabeledContent(title, value: currentLabel)
        }
    }
}

private struct PersonChoiceList: View {
    let title: String
    @Binding var choice: PersonChoice
    let users: [UserOption]
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    private var matches: [UserOption] {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return users }
        return users.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        List {
            if query.isEmpty {
                Section {
                    row("Anyone", .anyone)
                    row("Me", .me)
                }
            }
            Section("People") {
                ForEach(matches) { user in
                    row(user.name, .user(user.id))
                }
            }
        }
        .searchable(text: $query, prompt: "Search people")
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ label: String, _ value: PersonChoice) -> some View {
        Button {
            choice = value
            dismiss()
        } label: {
            HStack {
                Text(label).foregroundStyle(.primary)
                Spacer()
                if choice == value {
                    Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(choice == value ? .isSelected : [])
    }
}
