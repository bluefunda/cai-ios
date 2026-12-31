import SwiftUI

// MARK: - Project Detail
// Ported from trm-ios: the project's header (type, team, owner, description), then
// its change requests through the same building blocks as the Requests destination —
// ArchiveTogglePicker and ChangeRequestListBody — so they look and behave the same.
// Between them, the GitHub repositories bound to the project (trm's projectRepos).

struct ProjectDetailView: View {
    let projectId: String
    @ObservedObject var state: RequestsState

    @StateObject private var box = ViewModelBox()
    @EnvironmentObject private var workspace: WorkspaceStore

    var body: some View {
        Group {
            if let model = box.model {
                ProjectDetailBody(model: model, reposModel: box.reposModel, overviewModel: box.overviewModel, state: state)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(BFColor.surfaceCanvas)
        .task {
            guard let services = state.services, box.model == nil else { return }
            let model = ProjectDetailViewModel(
                projectId: projectId,
                projectService: services.projectService,
                changeRequestService: services.changeRequestService,
                workflowService: services.workflowService,
                currentUserId: state.currentUserId
            )
            box.reposModel = ProjectReposViewModel(
                projectId: projectId, service: services.githubService,
                userId: state.currentUserId, roles: workspace.requestsRoles)
            box.overviewModel = OverviewViewModel(
                changeRequestService: services.changeRequestService, projectService: services.projectService,
                releaseService: services.releaseService, githubService: services.githubService, projectId: projectId)
            box.model = model
            await model.load()
        }
    }

    private final class ViewModelBox: ObservableObject {
        @Published var model: ProjectDetailViewModel?
        @Published var reposModel: ProjectReposViewModel?
        @Published var overviewModel: OverviewViewModel?
    }
}

private struct ProjectDetailBody: View {
    @ObservedObject var model: ProjectDetailViewModel
    let reposModel: ProjectReposViewModel?
    let overviewModel: OverviewViewModel?
    @ObservedObject var state: RequestsState
    @State private var tab: ProjectTab = .requests

    private enum ProjectTab: String, CaseIterable, Identifiable {
        case requests = "Requests", overview = "Overview"
        var id: String { rawValue }
    }

    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var workspace: WorkspaceStore
    @Environment(\.requestChatLinks) private var requestChatLinks
    @State private var showFilterSheet = false
    @State private var showCreateSheet = false
    @State private var showEditSheet = false
    /// The default template's name; the project row carries only its id.
    @State private var templateName: String?
    @State private var confirmArchive = false
    /// A request just created here: pushed over the project, so its back returns here.
    @State private var createdRequestId: String?

    private var requests: ChangeRequestListViewModel { model.changeRequestListModel }

    var body: some View {
        VStack(spacing: 0) {
            if let project = model.project {
                header(project)
                if let reposModel {
                    ProjectReposSection(model: reposModel)
                        .padding(.horizontal, BFSpacing._4)
                        .padding(.bottom, BFSpacing._3)
                        .task { if reposModel.state == .loading { await reposModel.load() } }
                }
                BFHairline()
            } else if let error = model.error, !model.isLoading {
                InlineErrorBanner(message: error) {
                    model.error = nil
                    Task { await model.load(forceRefresh: true) }
                }
                .padding(.horizontal, BFSpacing._4)
            }

            if overviewModel != nil, model.project != nil {
                Picker("Project sections", selection: $tab) {
                    ForEach(ProjectTab.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, BFSpacing._4)
                .padding(.vertical, BFSpacing._2)
                .accessibilityIdentifier("projects.tabs")
            }
            if tab == .overview, let overviewModel, let project = model.project {
                ProjectOverviewSection(model: overviewModel, project: project)
            } else {
                ProjectRequestsSection(
                    model: requests,
                    viewMode: sizeClass == .compact ? .list : state.viewMode
                )
            }
        }
        .navigationTitle(model.project?.name ?? "Project")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                FilterToolbarButton(isActive: requests.isFiltered) {
                    showFilterSheet = true
                }
                if sizeClass != .compact {
                    ViewModeToolbarPicker(viewMode: $state.viewMode)
                }
                if let project = model.project,
                   model.canDelete(userId: state.currentUserId, roles: workspace.requestsRoles) {
                    // Archiving asks first, as a request's Archive does; unarchiving doesn't.
                    Button {
                        if project.archived { setArchived(false) } else { confirmArchive = true }
                    } label: {
                        Label(project.archived ? "Unarchive project" : "Archive project",
                              systemImage: project.archived ? "tray.and.arrow.up" : "archivebox")
                    }
                    .disabled(model.isArchiving)
                    .help(project.archived ? "Unarchive project" : "Archive project")
                    .bfPointerHover()
                    .accessibilityIdentifier("projects.archive")
                }
                if model.project != nil {
                    Button { showEditSheet = true } label: {
                        Label("Edit project", systemImage: "pencil")
                    }
                    .help("Edit project")
                    .bfPointerHover()
                    .accessibilityIdentifier("projects.edit")
                }
                // The project's one New request entry: the form opens with this project
                // chosen and locked, and the new request opens over the project.
                NewRequestToolbarButton { showCreateSheet = true }
            }
        }
        .sheet(isPresented: $showEditSheet) {
            if let project = model.project, let services = state.services, let userId = state.currentUserId {
                ProjectFormView(model: ProjectFormViewModel(
                    projectService: services.projectService,
                    projectTypes: { try await services.adminService.configList(.projectTypes) },
                    users: { try await services.referenceDataService.users(forceRefresh: false) },
                    templates: { try await services.adminService.templates() },
                    currentUserId: userId,
                    editing: project
                ), onCreated: {
                    await model.load(forceRefresh: true)
                    await state.projects?.load(forceRefresh: true)
                }, onDelete: model.canDelete(userId: userId, roles: workspace.requestsRoles) ? {
                    guard await model.delete() else { return model.deleteError ?? "The project wasn't deleted." }
                    // Gone: back to Projects, which no longer lists it.
                    await state.projects?.load(forceRefresh: true)
                    dismiss()
                    return nil
                } : nil)
            }
        }
        .confirmationDialog("Archive this project?", isPresented: $confirmArchive, titleVisibility: .visible) {
            Button("Archive") { setArchived(true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("It moves to Archived on the Projects page. You can unarchive it from there.")
        }
        .alert("Couldn't save", isPresented: Binding(
            get: { model.archiveError != nil }, set: { if !$0 { model.archiveError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.archiveError ?? "")
        }
        .refreshable {
            await model.load(forceRefresh: true)
            await reposModel?.load()
        }
        .task(id: model.project?.templateId) { await loadTemplateName() }
        .sheet(isPresented: $showFilterSheet) {
            // People: Me, then the project's team (web #322).
            ChangeRequestFilterSheet(model: requests, people: model.filterPeople)
        }
        .sheet(isPresented: $showCreateSheet) {
            if let newModel = state.makeNewRequestModel(lockedProjectId: model.projectId) {
                NewChangeRequestView(model: newModel) { created in
                    requestChatLinks?.linkCreated(created, conversationId: newModel.linkedConversationId)
                    Task { await requests.load() }
                    createdRequestId = created.id
                }
            }
        }
        .navigationDestination(item: $createdRequestId) { id in
            ChangeRequestDetailView(changeRequestId: id, state: state, origin: .project)
        }
        // A request saved or deleted elsewhere (its detail, pushed over this screen).
        .onChange(of: state.requestsChanged) { _, _ in
            Task { await requests.load() }
        }
        .overlay {
            if model.isLoading && model.project == nil {
                ProgressView()
            }
        }
    }

    private func loadTemplateName() async {
        templateName = nil
        guard let templateId = model.project?.templateId, let services = state.services,
              let templates = try? await services.adminService.templates() else { return }
        templateName = templates.first { $0.id == templateId }?.name
    }

    /// Saves the flag, then refreshes Projects so the project shows under the right tab.
    private func setArchived(_ archived: Bool) {
        Task {
            guard await model.setArchived(archived) else { return }
            await state.projects?.load(forceRefresh: true)
        }
    }

    // MARK: Header

    private func header(_ project: ProjectDetail) -> some View {
        VStack(alignment: .leading, spacing: BFSpacing._2) {
            HStack(spacing: BFSpacing._3) {
                if let type = project.projectTypeLabel, !type.isBlank {
                    Text(type)
                        .font(RQFont.label)
                        .foregroundStyle(BFColor.secondaryAdaptive)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(BFColor.statusBlueFill, in: Capsule())
                }
                if !project.team.isEmpty {
                    TeamStack(members: project.team)
                }
                if project.archived {
                    Text("Archived")
                        .font(RQFont.label)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("projects.archivedLabel")
                }
                Spacer(minLength: 0)
            }
            if let owner = project.ownerName, !owner.isBlank {
                Label("Owned by \(owner)", systemImage: "person")
                    .font(RQFont.meta)
                    .foregroundStyle(.secondary)
            }
            if project.templateId != nil {
                Label("Default template: \(templateName ?? "…")", systemImage: "doc.on.doc")
                    .font(RQFont.meta)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("projects.defaultTemplate")
            }
            if let description = project.description, !description.isBlank {
                Text(description)
                    .font(RQFont.body)
                    .foregroundStyle(.primary)
                    .lineLimit(3)
            }
        }
        .padding(.horizontal, BFSpacing._4)
        .padding(.vertical, BFSpacing._3)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Holds the embedded list's model as `@ObservedObject`, so its search field and archive
/// switch stay in sync (see ArchiveTogglePicker's doc comment).
private struct ProjectRequestsSection: View {
    @ObservedObject var model: ChangeRequestListViewModel
    let viewMode: ChangeRequestViewMode

    var body: some View {
        VStack(spacing: 0) {
            ListScreenHeader(
                searchText: $model.searchText,
                searchPrompt: "Search this project's requests",
                secondaryRowLeading: { ArchiveTogglePicker(model: model) },
                secondaryRowTrailing: { EmptyView() }
            )
            ActiveFilterChipRow(model: model)
            ChangeRequestListBody(model: model, viewMode: viewMode, showsProject: false)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}
