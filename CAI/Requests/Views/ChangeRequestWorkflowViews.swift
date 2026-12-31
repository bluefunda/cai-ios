import SwiftUI

// MARK: - Approval Workflow

/// The web's WorkflowSection: only where the request is shows, the current step and the
/// next one under "Step N of M", each with its state, approver, gate and decisions, and
/// Approve/Reject on the current approval step. A "GitHub merge" step (any position)
/// merges the linked pull requests once approved. The step awaiting a decision says who
/// the request is assigned to, with ✎ / Assign for someone who may edit it (`onAssign`).
struct WorkflowSection: View {
    let workflow: RQWorkflow
    @ObservedObject var model: ChangeRequestDetailViewModel
    /// Opens the Assign sheet; nil for someone who may not edit the request.
    var onAssign: (() -> Void)?

    @State private var pending: PendingDecision?
    @State private var decisionError: String?

    struct PendingDecision: Identifiable {
        let step: RQWorkflowStep
        let decision: WorkflowDecision
        var id: String { "\(step.order)-\(decision.rawValue)" }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: BFSpacing._2) {
            RQFieldLabel("Approval workflow")
            Text(workflow.progressLabel)
                .font(RQFont.meta.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("requests.workflow.progress")
            // Compact, as the web's CR 131: a dot per step, the current step with Approve /
            // Reject, and the next step as one grey line.
            HStack(spacing: 6) {
                ForEach(workflow.steps) { step in
                    Circle()
                        .fill(dotColor(step, isCurrent: step == workflow.currentStep))
                        .frame(width: 8, height: 8)
                        .accessibilityLabel("\(step.title): \(step.stateLabel)")
                }
            }
            .accessibilityElement(children: .combine)
            let steps = workflow.visibleSteps
            if let current = steps.first {
                VStack(alignment: .leading, spacing: 0) {
                    stepRow(current)
                    if steps.count > 1 {
                        BFHairline()
                        Text("Next: \(steps[1].title)")
                            .font(RQFont.meta)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .padding(.horizontal, BFSpacing._3)
                            .padding(.vertical, BFSpacing._2)
                            .accessibilityIdentifier("requests.workflow.next")
                    }
                }
                .background(BFColor.surfaceRaised, in: RoundedRectangle(cornerRadius: BFRadius.xl2, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: BFRadius.xl2, style: .continuous)
                        .strokeBorder(BFColor.hairline, lineWidth: 0.5)
                )
            }
            if let decisionError {
                InlineErrorBanner(message: decisionError) { self.decisionError = nil }
            }
        }
        .sheet(item: $pending) { pending in
            let handOff = pending.decision == .approve ? workflow.handOffStep(after: pending.step) : nil
            WorkflowDecisionSheet(step: pending.step, decision: pending.decision, handOffStep: handOff,
                                  model: model) { error in
                decisionError = error
            }
        }
    }

    private func stepRow(_ step: RQWorkflowStep) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("\(step.order)").font(RQFont.number).foregroundStyle(.secondary)
                Text(step.title).font(RQFont.rowTitle)
                badge(step.stateLabel, color: stateColor(step.state))
                if step.isGate { badge("GitHub gate", color: BFColor.neutral400) }
                // Approving it merges the linked pull requests (any position).
                if step.isMergeStep {
                    badge("GitHub merge", color: BFColor.neutral400)
                        .accessibilityIdentifier("requests.workflow.mergeChip")
                }
                Spacer(minLength: 0)
            }
            let approver = [step.department, step.role].filter { !$0.isEmpty }.joined(separator: " · ")
            if !step.isGate, !approver.isEmpty {
                Text(approver).font(RQFont.meta).foregroundStyle(.secondary)
            }
            if step.isGate {
                Text([step.gateLabel, step.gate?.prs.map { $0 == 1 ? "1 pull request" : "\($0) pull requests" },
                      step.state == "satisfied" ? nil : "Waiting for GitHub"]
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(RQFont.meta).foregroundStyle(.secondary)
            }
            ForEach(step.decisions) { decision in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(decision.actorName).font(RQFont.meta.weight(.semibold))
                        badge(decision.isRejection ? "Rejected" : "Approved",
                              color: decision.isRejection ? .red : .green)
                        if let date = decision.createdAt {
                            Text(date.formatted(date: .abbreviated, time: .shortened))
                                .font(RQFont.meta).foregroundStyle(.tertiary)
                        }
                    }
                    if let comment = decision.comment, !comment.isBlank {
                        Text(comment).font(RQFont.meta).foregroundStyle(.secondary)
                    }
                }
            }
            // Shown on the step awaiting a decision, whether or not the caller can decide it.
            if step.isAwaitingDecision, let cr = model.changeRequest,
               cr.assignedToUserId != nil || onAssign != nil {
                HStack(spacing: 4) {
                    if cr.assignedToUserId != nil {
                        Text("Assigned to").font(RQFont.meta).foregroundStyle(.secondary)
                    }
                    AssigneeLine(changeRequest: cr, onAssign: onAssign)
                }
            }
            if step.canDecide {
                HStack(spacing: BFSpacing._2) {
                    Button("Reject") { pending = PendingDecision(step: step, decision: .reject) }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("requests.workflow.reject")
                    Button("Approve") { pending = PendingDecision(step: step, decision: .approve) }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("requests.workflow.approve")
                }
                .controlSize(.small)
                .tint(BFColor.primary)
                .disabled(model.isDeciding)
            } else if step.state == "merging" {
                Text("Merging… The linked pull requests are being merged to main.")
                    .font(RQFont.meta)
                    .foregroundStyle(.secondary)
            } else if step.isAwaitingDecision {
                Text("Waiting for \(approverDescription(step)) to approve")
                    .font(RQFont.meta)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("requests.workflow.waiting")
            }
        }
        .padding(BFSpacing._3)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func dotColor(_ step: RQWorkflowStep, isCurrent: Bool) -> Color {
        switch step.state {
        case "approved", "satisfied", "merged", "skipped": return BFColor.success
        case "rejected", "failed": return BFColor.happyRed
        default: return isCurrent ? BFColor.secondaryAdaptive : BFColor.neutral400.opacity(0.5)
        }
    }

    /// Who can decide a step, for someone who can't: its stage owner alone when it has
    /// one (trm-backend-go#279), otherwise anyone with its department · role.
    private func approverDescription(_ step: RQWorkflowStep) -> String {
        if let ownerId = step.owner, !ownerId.isBlank {
            // The waiting step is the current one, whose owner's name the request carries.
            guard let cr = model.changeRequest, cr.currentStage?.ownerId == ownerId,
                  let name = cr.currentStageOwnerName, !name.isBlank else { return "the stage owner" }
            return name
        }
        let group = [step.department, step.role].filter { !$0.isBlank }.joined(separator: " · ")
        return group.isEmpty ? "an approver" : group
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(RQFont.pill)
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.12), in: Capsule())
    }

    private func stateColor(_ state: String) -> Color {
        switch state {
        case "current", "merging": return BFColor.primary
        case "approved", "satisfied": return .green
        case "rejected", "failed": return .red
        case "blocked": return .orange
        default: return BFColor.neutral400
        }
    }
}

/// Approve or reject a step, with an optional comment. Approving a step that has a next
/// one (and doesn't merge) also picks who the request is assigned to for that next step,
/// starting from the current assignee (Approve & hand off); only a different person is
/// assigned, after the approval.
private struct WorkflowDecisionSheet: View {
    let step: RQWorkflowStep
    let decision: WorkflowDecision
    let handOffStep: RQWorkflowStep?
    @ObservedObject var model: ChangeRequestDetailViewModel
    let onFailure: (String) -> Void

    @State private var comment = ""
    @State private var assigneeId: String?
    /// nil while the people load.
    @State private var users: [UserOption]?
    @Environment(\.dismiss) private var dismiss

    private var verb: String { decision == .approve ? "Approve" : "Reject" }

    var body: some View {
        NavigationStack {
            Form {
                Section("Comment") {
                    TextField(decision == .approve ? "Optional comment" : "Why is this being rejected?",
                              text: $comment, axis: .vertical)
                        .lineLimit(3...8)
                        .accessibilityIdentifier("requests.workflow.comment")
                        .formMultilineField()
                        // A hardware keyboard's Return approves or rejects; Shift+Return adds a line.
                        .onKeyPress(.return, phases: .down) { press in
                            guard !press.modifiers.contains(.shift) else { return .ignored }
                            confirmDecision()
                            return .handled
                        }
                }
                if let handOffStep {
                    Section("Next step (\(handOffStep.title)) assigned to:") {
                        if let users {
                            AssigneePicker(selection: $assigneeId, users: users,
                                           currentName: model.changeRequest?.assignedToName)
                                .accessibilityIdentifier("requests.workflow.handOff")
                        } else {
                            HStack(spacing: BFSpacing._2) {
                                ProgressView().controlSize(.small)
                                Text("Loading people…").font(RQFont.meta).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle("\(verb) \(step.title)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(model.isDeciding)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if model.isDeciding {
                        ProgressView()
                    } else {
                        Button(verb, action: confirmDecision)
                        .accessibilityIdentifier("requests.workflow.confirm")
                    }
                }
            }
            .interactiveDismissDisabled(model.isDeciding)
        }
        .presentationDetents([.medium, .large])
        .task {
            assigneeId = model.changeRequest?.assignedToUserId
            guard handOffStep != nil else { return }
            users = (try? await model.assignableUsers()) ?? []
        }
    }

    /// The hand-off choice with its name, only when the step has a next one.
    private var handTo: ChangeRequestDetailViewModel.HandOff? {
        guard handOffStep != nil else { return nil }
        let name = users?.first { $0.id == assigneeId }?.name
            ?? (assigneeId == model.changeRequest?.assignedToUserId ? model.changeRequest?.assignedToName : nil)
        return ChangeRequestDetailViewModel.HandOff(assigneeId: assigneeId, name: name)
    }

    private func confirmDecision() {
        guard !model.isDeciding else { return }
        Task {
            // As on the web, the sheet closes either way; a refusal shows under the workflow.
            if let error = await model.decide(decision, on: step, comment: comment, handTo: handTo) {
                onFailure(error)
            }
            dismiss()
        }
    }
}

// MARK: - Assign

/// Who the request is assigned to (avatar and name), with ✎ to change it for someone who
/// may edit the request (`onAssign`), or an Assign link when unassigned; read-only
/// otherwise, "Unassigned" (`unassignedText`) when nobody is.
struct AssigneeLine: View {
    let changeRequest: ChangeRequest
    let onAssign: (() -> Void)?
    var unassignedText: String?

    var body: some View {
        HStack(spacing: 4) {
            if changeRequest.assignedToUserId != nil {
                RQAvatar(urlString: changeRequest.assignedToAvatarURL, size: 18)
                Text(changeRequest.assignedToName.flatMap { $0.isBlank ? nil : $0 } ?? "Unknown")
                    .font(RQFont.body)
                    .foregroundStyle(.primary)
                if let onAssign {
                    Button(action: onAssign) {
                        Image(systemName: "pencil").font(.system(size: 12, weight: .semibold))
                    }
                    .buttonStyle(.borderless)
                    .help("Change assignee")
                    .accessibilityLabel("Change assignee")
                    .bfPointerHover()
                    .accessibilityIdentifier("requests.detail.changeAssignee")
                }
            } else if let onAssign {
                Button("Assign", action: onAssign)
                    .font(RQFont.body.weight(.semibold))
                    .buttonStyle(.borderless)
                    .bfPointerHover()
                    .accessibilityIdentifier("requests.detail.assign")
            } else if let unassignedText {
                Text(unassignedText).font(RQFont.body).foregroundStyle(.secondary)
            }
        }
    }
}

/// Assign without opening Edit (the web's AssignDialog): the workspace's people, then
/// Assign (once someone other than the assignee is picked) or Unassign. Saves only the
/// assignee; the sheet closes once saved, or says why not.
struct AssignSheet: View {
    @ObservedObject var model: ChangeRequestDetailViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var choice: String?
    /// nil while the people load.
    @State private var users: [UserOption]?
    @State private var loadError: String?
    @State private var saveError: String?
    @State private var isSaving = false

    private var current: String? { model.changeRequest?.assignedToUserId }

    var body: some View {
        NavigationStack {
            Form {
                Section("Assigned to") {
                    if let users {
                        AssigneePicker(selection: $choice, users: users,
                                       currentName: model.changeRequest?.assignedToName)
                            .disabled(isSaving)
                    } else {
                        HStack(spacing: BFSpacing._2) {
                            ProgressView().controlSize(.small)
                            Text("Loading people…").font(RQFont.meta).foregroundStyle(.secondary)
                        }
                    }
                }
                Section {
                    Button("Assign") { save(choice) }
                        .disabled(isSaving || users == nil || choice == nil || choice == current)
                        .accessibilityIdentifier("requests.assign.assign")
                    Button("Unassign", role: .destructive) { save(nil) }
                        .disabled(isSaving || current == nil)
                        .accessibilityIdentifier("requests.assign.unassign")
                }
                if let error = saveError ?? loadError {
                    Section {
                        Text(error).foregroundStyle(.red).font(RQFont.meta)
                    }
                }
            }
            .navigationTitle("Assign request")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(isSaving)
                }
                if isSaving {
                    ToolbarItem(placement: .confirmationAction) { ProgressView() }
                }
            }
            .interactiveDismissDisabled(isSaving)
        }
        .presentationDetents([.medium, .large])
        // Only as it opens: a quiet refresh mustn't reset the choice.
        .task {
            choice = current
            do {
                users = try await model.assignableUsers()
            } catch {
                users = []
                loadError = "Couldn’t load the people."
            }
        }
    }

    private func save(_ assigneeId: String?) {
        guard !isSaving else { return }
        isSaving = true
        saveError = nil
        Task {
            let error = await model.assign(assigneeId)
            isSaving = false
            if let error { saveError = error } else { dismiss() }
        }
    }
}
