import SwiftUI

// MARK: - Plan and members
// The organization admin's seats and members (web /org-plan). Billing, prices and seat
// purchases stay on the web.

struct OrgPlanView: View {
    @StateObject private var model: OrgPlanViewModel
    @State private var adding = false
    @State private var removing: String?

    init(service: OrgPlanServicing) {
        _model = StateObject(wrappedValue: OrgPlanViewModel(service: service))
    }

    var body: some View {
        List {
            if let error = model.error {
                Section {
                    HStack {
                        Text(error).foregroundStyle(BFColor.statusRedText)
                        Spacer()
                        Button("Retry") { Task { await model.load() } }
                    }
                    .font(BFFont.sidebarMeta)
                }
            }
            if model.isForbidden {
                Section {
                    Text("Only the organization admin can manage members.")
                        .foregroundStyle(.secondary)
                }
            }
            if model.isSettingUp {
                Section {
                    HStack(spacing: BFSpacing._2) {
                        ProgressView()
                        Text("Setting up…")
                    }
                }
            }
            if model.setupTimedOut {
                Section {
                    Text("This is taking longer than usual. Try again in a minute.")
                        .foregroundStyle(BFColor.statusRedText)
                }
            }
            if let plan = model.plan {
                membersSection(plan)
                planSection(plan)
            } else if model.isLoading && !model.isSettingUp {
                Section { ProgressView().frame(maxWidth: .infinity) }
            }
        }
        .navigationTitle("Plan and members")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $model.query, prompt: "Search members")
        .task { await model.load(waitForSetup: true) }
        .refreshable { await model.load() }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    adding = true
                } label: {
                    Label("Add member", systemImage: "plus")
                }
                .disabled(model.plan?.isFull ?? true || model.isBusy)
                .help(model.plan?.isFull == true ? "All seats are used" : "Add member")
                .accessibilityIdentifier("orgPlan.addMember")
            }
        }
        .sheet(isPresented: $adding) {
            AddOrgMemberSheet(model: model)
        }
        .confirmationDialog("Remove member", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), titleVisibility: .visible, presenting: removing) { email in
            Button("Remove", role: .destructive) { Task { await model.remove(email) } }
            Button("Cancel", role: .cancel) {}
        } message: { email in
            Text("\(email) will lose the organization plan and go back to their own plan. "
                 + "A removal counts against the seat swap limit.")
        }
    }

    private func membersSection(_ plan: OrgPlan) -> some View {
        Section {
            Picker("Role", selection: $model.role) {
                ForEach(OrgPlanViewModel.Role.allCases) { Text($0.rawValue).tag($0) }
            }
            ForEach(model.shownMembers, id: \.self) { email in
                HStack(spacing: BFSpacing._2) {
                    Text(email)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if plan.isAdmin(email) {
                        Text("Admin")
                            .font(BFFont.micro.weight(.semibold))
                            .foregroundStyle(BFColor.statusBlueText)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(BFColor.statusBlueFill, in: Capsule())
                    }
                    Spacer()
                    if !plan.isAdmin(email) {
                        Menu {
                            Button("Remove", role: .destructive) { removing = email }
                        } label: {
                            Image(systemName: "ellipsis")
                                .frame(width: 28, height: 28)
                                .contentShape(Rectangle())
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .accessibilityLabel("Actions for \(email)")
                    }
                }
                .swipeActions {
                    if !plan.isAdmin(email) {
                        Button("Remove", role: .destructive) { removing = email }
                    }
                }
            }
            if model.shownMembers.isEmpty {
                Text(plan.memberEmails.isEmpty ? "No members yet" : "No members match")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Members")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text(plan.seatsUsedText).monospacedDigit()
                if let swaps = plan.swapsLeft {
                    Text("\(swaps) seat \(swaps == 1 ? "swap" : "swaps") left in the last 30 days.")
                }
            }
        }
    }

    private func planSection(_ plan: OrgPlan) -> some View {
        Section("Plan") {
            LabeledContent("Your plan", value: plan.planTitle)
            if let name = plan.name, !name.isEmpty {
                LabeledContent("Organization", value: name)
            }
            LabeledContent("Seats", value: plan.seatsLabel)
            LabeledContent("Status", value: plan.status?.capitalized ?? "-")
            LabeledContent("Start", value: OrgPlan.formatDate(plan.startDate))
            LabeledContent("Expiry", value: plan.expiryDate == nil ? "No expiry" : OrgPlan.formatDate(plan.expiryDate))
        }
    }
}

private struct AddOrgMemberSheet: View {
    @ObservedObject var model: OrgPlanViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var email = ""
    @State private var touched = false
    @State private var error: String?

    private var problem: String? { OrgMemberEmail.problem(email, existing: model.plan?.memberEmails ?? []) }

    var body: some View {
        NavigationStack {
            Form {
                if let error {
                    Text(error).foregroundStyle(BFColor.statusRedText)
                }
                Section {
                    TextField("name@company.com", text: $email)
                        .textContentType(.emailAddress)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit { Task { await submit() } }
                    if touched, let problem {
                        Text(problem).font(BFFont.sidebarMeta).foregroundStyle(BFColor.statusRedText)
                    }
                } header: {
                    Text("Email")
                }
            }
            .navigationTitle("Add member")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(model.isBusy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") { Task { await submit() } }
                        .disabled(model.isBusy)
                        .accessibilityIdentifier("orgPlan.confirmAdd")
                }
            }
        }
        .presentationDetents([.medium])
    }

    private func submit() async {
        touched = true
        guard problem == nil else { return }
        error = nil
        if let failure = await model.add(email) {
            error = failure
        } else {
            dismiss()
        }
    }
}
