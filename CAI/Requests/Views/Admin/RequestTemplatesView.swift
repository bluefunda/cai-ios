import SwiftUI

// MARK: - Request Templates
// The web's Request Templates (admin/RequestTemplates.js): a template is a name and its
// steps, each step just a name, in an order set by dragging. One step (any) can merge the
// request's linked GitHub pull requests when it's approved (trm-backend-go then treats the
// template as tech and works out its approvals). Open to every Requests user; deleting
// (archiving) is for the template's creator or an admin. An edit keeps what the form no
// longer shows: a step's department, role and earlier QA deploy flag.

struct RequestTemplatesView: View {
    @ObservedObject var state: RequestsState
    var navigationControl: ShellNavigationControl = .none

    var body: some View {
        AdminDestination(state: state, navigationControl: navigationControl) { context in
            RequestTemplatesScreen(context: context)
        }
    }
}

private struct RequestTemplatesScreen: View {
    let context: AdminContext
    @StateObject private var loader = AdminLoader<RQRequestTemplate>()
    @State private var searchText = ""
    @State private var editing: TemplateTarget?

    /// Deleted templates are archived (inactive), so they leave the list.
    private var active: [RQRequestTemplate] { loader.items.filter(\.isActive) }

    /// The web filters templates in the browser too — the API takes no search param.
    private var filtered: [RQRequestTemplate] {
        let query = searchText.trimmedValue.lowercased()
        guard !query.isEmpty else { return active }
        return active.filter { $0.name.lowercased().contains(query) }
    }

    var body: some View {
        VStack(spacing: 0) {
            AdminScreenHeader(
                title: "Request Templates",
                subtitle: adminCount(active.count, "template", loaded: loader.hasLoaded),
                actionTitle: "New template", actionIdentifier: "admin.templates.new",
                action: { editing = .new }, search: $searchText, searchPrompt: "Search templates"
            )
            AdminListContent(loader: loader, subject: "templates", emptyTitle: "No templates",
                             emptyIcon: "doc.on.doc", reload: reload) {
                if filtered.isEmpty {
                    if searchText.trimmedValue.isEmpty {
                        ContentUnavailableView("No templates", systemImage: "doc.on.doc")
                    } else {
                        ContentUnavailableView.search(text: searchText.trimmedValue)
                    }
                }
                ForEach(filtered) { template in
                    Button { editing = .edit(template.id) } label: { TemplateRow(template: template) }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("admin.templates.row")
                }
            }
        }
        .adminColumn()
        .navigationTitle("Request Templates")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editing) { target in
            TemplateFormSheet(context: context, target: target, onSaved: reload)
        }
        .task { if !loader.hasLoaded { await reload() } }
        .refreshable { await reload() }
    }

    private func reload() async {
        await loader.load { try await context.service.templates() }
    }
}

private struct TemplateRow: View {
    let template: RQRequestTemplate

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(template.name.isEmpty ? "Untitled template" : template.name)
                    .font(RQFont.rowTitle)
                    .foregroundStyle(.primary)
                HStack(spacing: 6) {
                    Text(template.stepCountLabel).font(RQFont.meta).foregroundStyle(.secondary)
                    if template.mergeStepIndex != nil {
                        GitHubPill(text: "GitHub merge", tone: .neutral)
                    }
                    if template.requireApproval {
                        Label("Approvals", systemImage: "checkmark.seal")
                            .font(RQFont.meta)
                            .foregroundStyle(BFColor.statusBlueText)
                    }
                }
            }
            Spacer()
            Text(template.isActive ? "Active" : "Inactive")
                .font(RQFont.meta)
                .foregroundStyle(template.isActive ? Color.green : Color.secondary)
        }
        .contentShape(Rectangle())
        .padding(.vertical, 4)
    }
}

enum TemplateTarget: Identifiable {
    case new
    case edit(String)

    var id: String {
        switch self {
        case .new: return "new"
        case .edit(let id): return id
        }
    }
}

private struct TemplateFormSheet: View {
    let context: AdminContext
    let target: TemplateTarget
    let onSaved: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var workspace: WorkspaceStore

    @State private var name = ""
    @State private var stages: [RQTemplateStage] = [RQTemplateStage()]
    @State private var createdBy = ""
    /// The form shows a loader until an edited template has loaded, not an empty form
    /// that fills in a moment later.
    @State private var isLoading = true
    @State private var isSaving = false
    @State private var error: String?
    @State private var confirmingDelete = false

    private var isNew: Bool { if case .new = target { return true } else { return false } }
    private var canSave: Bool { !isLoading && RQTemplateRules.canSave(name: name, stages: stages) }
    private var canDelete: Bool {
        !isNew && RQTemplateRules.canDelete(createdBy: createdBy, userId: context.userId, roles: workspace.requestsRoles)
    }

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityLabel("Loading template")
                } else {
                    form
                }
            }
            .navigationTitle(isNew ? "New template" : "Template details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                AdminFormToolbar(canSave: canSave, isSaving: isSaving,
                                 save: { Task { await save() } }, cancel: { dismiss() })
            }
            .interactiveDismissDisabled(isSaving)
            .task { await load() }
        }
    }

    private var form: some View {
        Form {
            if let error {
                Text(error).foregroundStyle(.red).font(RQFont.meta)
            }
            Section("Template") {
                TextField(required: "Template name", text: $name)
                    .accessibilityIdentifier("admin.template.name")
            }
            Section {
                ForEach($stages) { $stage in
                    stepRow($stage)
                }
                .onMove { stages.move(fromOffsets: $0, toOffset: $1) }
                Button { stages.append(RQTemplateStage()) } label: { Label("Add step", systemImage: "plus") }
                    .moveDisabled(true)
                    .accessibilityIdentifier("admin.template.addStep")
            } header: {
                Text("Steps")
            } footer: {
                Text("Drag a step to reorder it. One step can merge pull requests: when that step is approved, the request’s linked pull requests are merged to main.")
            }
            if canDelete {
                Section {
                    Button("Delete template", role: .destructive) { confirmingDelete = true }
                        .disabled(isSaving)
                        .accessibilityIdentifier("admin.template.delete")
                }
            }
        }
        // Always in edit mode, so each step shows its drag handle (onMove) while its
        // name stays editable.
        .environment(\.editMode, .constant(.active))
        .disabled(isSaving)
        .confirmationDialog(
            "Delete “\(name.trimmedValue.isEmpty ? "this template" : name.trimmedValue)”?",
            isPresented: $confirmingDelete,
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) { Task { await delete() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("It will no longer be offered for new requests or as a project’s default. Requests already made from it keep their steps.")
        }
    }

    private func stepRow(_ stage: Binding<RQTemplateStage>) -> some View {
        let number = (stages.firstIndex { $0.id == stage.wrappedValue.id } ?? 0) + 1
        let merges = stage.wrappedValue.mergesPullRequests
        return HStack(spacing: BFSpacing._2) {
            Text("\(number)")
                .font(RQFont.number)
                .foregroundStyle(.secondary)
                .frame(minWidth: 18)
            TextField("Step name", text: stage.description)
                .accessibilityLabel("Step \(number) name")
                .accessibilityIdentifier("admin.template.stepName")
            // One step at most: once a step merges, the others show no toggle until it's
            // turned off.
            if RQTemplateRules.showsMergeToggle(for: stage.wrappedValue, in: stages) {
                Button {
                    stages = RQTemplateRules.settingMerge(!merges, for: stage.wrappedValue.id, in: stages)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.triangle.merge")
                        if merges { Text("Merges PRs").font(RQFont.pill) }
                    }
                    .padding(.horizontal, merges ? 8 : 4)
                    .padding(.vertical, 3)
                    .foregroundStyle(merges ? BFColor.statusBlueText : Color.secondary)
                    .background(merges ? BFColor.statusBlueFill : Color.clear, in: Capsule())
                }
                .buttonStyle(.borderless)
                .help("\(RQTemplateRules.mergeLabel). \(RQTemplateRules.mergeHelp)")
                .accessibilityLabel("\(RQTemplateRules.mergeLabel), step \(number)")
                .accessibilityHint(RQTemplateRules.mergeHelp)
                .accessibilityAddTraits(merges ? .isSelected : [])
                .accessibilityIdentifier("admin.template.mergeToggle")
            }
            if stages.count > 1 {
                Button {
                    stages.removeAll { $0.id == stage.wrappedValue.id }
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Remove step \(number)")
                .accessibilityIdentifier("admin.template.removeStep")
            }
        }
    }

    private func load() async {
        defer { isLoading = false }
        guard case .edit(let id) = target else { return }
        do {
            guard let template = try await context.service.template(id: id) else {
                error = "This template wasn’t found."
                return
            }
            name = template.name
            createdBy = template.createdBy
            stages = template.workflow.isEmpty ? [RQTemplateStage()] : template.workflow
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func save() async {
        isSaving = true
        error = nil
        let payload = RQTemplatePayload(name: name.trimmedValue, stages: stages, createdBy: context.userId)
        do {
            switch target {
            case .new: try await context.service.createTemplate(payload)
            case .edit(let id): try await context.service.updateTemplate(id: id, payload)
            }
            await onSaved()
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
        isSaving = false
    }

    private func delete() async {
        guard case .edit(let id) = target else { return }
        isSaving = true
        error = nil
        do {
            try await context.service.deleteTemplate(id: id)
            await onSaved()
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
        isSaving = false
    }
}
