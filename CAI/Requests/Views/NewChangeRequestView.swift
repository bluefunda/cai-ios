import SwiftUI

/// Ported from trm-ios, with the web create form's fields (createUpdateChangeRequestForm):
/// the required set, an optional assignee, then the optional request number and a template
/// whose stages each get an owner. As on the web, the name, request number and template are
/// hidden for now: Create names the request from its description (see `nameForCreate`).
///
/// Owns its view model (`@StateObject`): the presenting sheet's content closure can run
/// again while the sheet is up, and a re-created model would wipe what was typed.
struct NewChangeRequestView: View {
    @StateObject private var model: NewChangeRequestViewModel
    let onCreated: (ChangeRequest) -> Void

    init(model: NewChangeRequestViewModel, onCreated: @escaping (ChangeRequest) -> Void) {
        _model = StateObject(wrappedValue: model)
        self.onCreated = onCreated
    }

    @Environment(\.dismiss) private var dismiss
    @State private var confirmCancel = false

    var body: some View {
        NavigationStack {
            Form {
                // A form left half filled comes back as it was (NewRequestDraft).
                if model.isDraftRestored {
                    Section {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Label("Draft restored. Continue where you left off.", systemImage: "doc.badge.clock")
                                .font(RQFont.meta)
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 8)
                            Button("Discard draft") { model.discardDraft() }
                                .font(RQFont.meta.weight(.semibold))
                                .buttonStyle(.borderless)
                                .bfPointerHover()
                                .accessibilityIdentifier("requests.new.discardDraft")
                        }
                    }
                }

                // No headings, as on the web: Description and Project, then the classification.
                Section {
                    // Hidden for now (NewChangeRequestViewModel.requestNameEnabled): Create
                    // makes the name from the description.
                    if model.offersRequestName {
                        TextField(required: "Request name", text: $model.requestName)
                    }
                    TextField(required: "Describe this change request", text: $model.description, axis: .vertical)
                        .lineLimit(3...8)
                        .formMultilineField()
                        .accessibilityIdentifier("requests.new.description")
                    // Hidden for now (NewChangeRequestViewModel.requestNumberEnabled).
                    if model.offersRequestNumber {
                        TextField("Request number (optional)", text: $model.requestNumber)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("requests.new.requestNumber")
                    }
                    if model.lockedProjectId != nil {
                        LabeledContent("Project",
                                       value: model.projects.first { $0.id == model.lockedProjectId }?.name ?? "—")
                    } else {
                        Picker(required: "Project", selection: $model.selectedProjectId) {
                            Text("Select…").tag(String?.none)
                            ForEach(model.projects) { project in
                                Text(project.name).tag(String?.some(project.id))
                            }
                        }
                    }
                }

                Section {
                    Picker(required: "Type", selection: $model.selectedRequestTypeId) {
                        Text("Select…").tag(String?.none)
                        ForEach(model.requestTypes) { option in
                            Text(option.type).tag(String?.some(option.id))
                        }
                    }
                    Picker(required: "Priority", selection: $model.selectedSeverityId) {
                        Text("Select…").tag(String?.none)
                        ForEach(model.severities) { option in
                            Text(option.type).tag(String?.some(option.id))
                        }
                    }
                    Picker(required: "Request owner", selection: $model.selectedOwnerId) {
                        Text("Select…").tag(String?.none)
                        ForEach(model.users) { user in
                            Text(user.name).tag(String?.some(user.id))
                        }
                    }
                    AssigneePicker(selection: $model.selectedAssigneeId, users: model.users)
                }

                // Hidden for now (NewChangeRequestViewModel.templatesEnabled).
                if model.offersTemplates {
                    StagesSection(model: model)
                }
            }
            .navigationTitle("New request")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    // Cancel asks whether to save the draft or discard it when there's something to lose.
                    Button("Cancel") {
                        if model.currentDraft.hasContent {
                            confirmCancel = true
                        } else {
                            model.finishDraft()
                            dismiss()
                        }
                    }
                    .bfPointerHover()
                    .accessibilityIdentifier("requests.new.cancel")
                }
                // The form's one Create action: disabled until the required fields are set.
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task {
                            if let created = await model.submit() {
                                onCreated(created)
                                dismiss()
                            }
                        }
                    } label: {
                        if model.isSubmitting {
                            ProgressView()
                        } else {
                            Text("Create request")
                        }
                    }
                    .disabled(!model.isValid || model.isSubmitting)
                    .bfPointerHover()
                    .accessibilityIdentifier("requests.new.create")
                }
            }
            .task { await model.loadOptions() }
            .onChange(of: model.currentDraft) { _, _ in model.saveDraft() }
            .confirmationDialog("Save this request as a draft?", isPresented: $confirmCancel, titleVisibility: .visible) {
                Button("Save as draft") {
                    model.keepDraft()
                    dismiss()
                }
                Button("Discard", role: .destructive) {
                    model.finishDraft()
                    dismiss()
                }
                Button("Keep editing", role: .cancel) {}
            } message: {
                Text("A saved draft comes back the next time you start a new request. Discarding it can't be undone.")
            }
            .overlay {
                if model.isLoadingOptions && model.projects.isEmpty {
                    ProgressView()
                }
            }
            .alert("Couldn't create the request", isPresented: .constant(model.error != nil)) {
                // Reference-data (project/type/priority/owner) failures are recoverable —
                // most commonly seen as a transient backend blip after several retries
                // already ran out — so a full page reload of the sheet shouldn't be required
                // just to try again.
                if model.projects.isEmpty {
                    Button("Retry") {
                        model.error = nil
                        Task { await model.loadOptions() }
                    }
                }
                Button("OK") { model.error = nil }
            } message: {
                Text(model.error ?? "")
            }
        }
    }
}

/// The template, then each of its stages with an owner. A team narrows the owners offered.
private struct StagesSection: View {
    @ObservedObject var model: NewChangeRequestViewModel

    var body: some View {
        Section {
            Picker(selection: $model.selectedTemplateId) {
                Text(model.templateRequired ? "Select…" : "None").tag(String?.none)
                ForEach(model.activeTemplates) { template in
                    Text(template.name).tag(String?.some(template.id))
                }
            } label: {
                model.templateRequired ? Text.required("Template") : Text("Template")
            }
            .accessibilityIdentifier("requests.new.template")
            CreateGitHubIssueRows(model: model)
            if !model.stages.isEmpty {
                if !model.teams.isEmpty {
                    Picker("Team", selection: $model.selectedTeamId) {
                        Text("All users").tag(String?.none)
                        ForEach(model.teams) { team in
                            Text(team.name).tag(String?.some(team.id))
                        }
                    }
                }
                ForEach(model.stages) { stage in
                    StageOwnerRow(model: model, stage: stage)
                }
            }
        } header: {
            Text("Stages")
        } footer: {
            if model.templateRequired {
                Label(model.activeTemplates.isEmpty
                      ? "Your organization requires approvals for every request, and there are no templates yet. Ask an admin to add one in Request Templates."
                      : "Your organization requires approvals for every request: choose a template.",
                      systemImage: "checkmark.seal")
            } else if model.activeTemplates.isEmpty {
                Text("No request templates yet. A request without a template has no stages.")
            } else if model.selectedTemplate?.requireApproval == true {
                Label("This template requires approvals: each stage moves on once its department and role approve.",
                      systemImage: "checkmark.seal")
            }
        }
    }
}

private struct StageOwnerRow: View {
    @ObservedObject var model: NewChangeRequestViewModel
    let stage: DraftStage

    /// The owner choices, keeping one already picked from another team so it still shows.
    private var choices: [StageOwnerChoice] {
        let choices = model.ownerChoices
        guard let id = stage.ownerId, !choices.contains(where: { $0.id == id }),
              let name = model.ownerName(for: stage) else { return choices }
        return [StageOwnerChoice(id: id, name: name)] + choices
    }

    // The stage on the left and a plain menu picker on the right, which shows the chosen
    // owner everywhere: a Menu with a custom label shows only its first line on a Mac.
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(stage.order). \(stage.description)")
                    .foregroundStyle(.primary)
            }
            Spacer(minLength: 8)
            Picker("Owner of \(stage.description)", selection: Binding(
                get: { stage.ownerId },
                set: { model.setOwner($0, for: stage.order) }
            )) {
                Text("Unassigned").tag(String?.none)
                ForEach(choices) { choice in
                    Text(choice.name).tag(String?.some(choice.id))
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .fixedSize()
        }
        .accessibilityIdentifier("requests.new.stageOwner")
    }
}

/// "Create GitHub issue" (trm's createCrGitHubIssueOption): a tech template whose project
/// has bound repos. While the repos are read, a loader says so, so the option doesn't pop
/// in unannounced.
private struct CreateGitHubIssueRows: View {
    @ObservedObject var model: NewChangeRequestViewModel

    var body: some View {
        if model.isLoadingGitHubRepos {
            GitHubLoadingRow(label: "Loading GitHub repositories…")
        } else if model.showsGitHubIssueOption {
            Toggle("Create GitHub issue", isOn: $model.createGitHubIssue)
                .accessibilityIdentifier("requests.new.createGitHubIssue")
            if model.createGitHubIssue && model.githubRepos.count > 1 {
                Picker("GitHub repository", selection: $model.githubIssueRepoId) {
                    ForEach(model.githubRepos) { repo in
                        Text(repo.fullName).tag(String?.some(repo.id))
                    }
                }
                .accessibilityIdentifier("requests.new.githubRepository")
            }
        }
    }
}
