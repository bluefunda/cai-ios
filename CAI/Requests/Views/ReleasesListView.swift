import SwiftUI

// MARK: - Releases Destination
// The web's Releases v2: Ready (completed, merged requests as project cards), Scheduled and
// Released, plus a Help tab. Releasing picks a version per repo and Release now or a date
// and time. A request with a platform stays on the web, which deploys it as part of
// scheduling.

struct ReleasesListView: View {
    @ObservedObject var state: RequestsState
    var navigationControl: ShellNavigationControl = .none

    var body: some View {
        NavigationStack {
            Group {
                if let model = state.releases {
                    ReleasesListScreen(model: model, navigationControl: navigationControl)
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .shellNavigationControl(navigationControl)
                }
            }
            .navigationDestination(for: String.self) { id in
                ChangeRequestDetailView(changeRequestId: id, state: state, origin: .release)
            }
        }
    }
}

private enum ReleasesTab: String, CaseIterable, Identifiable {
    case releases = "Releases"
    case help = "Help"
    var id: String { rawValue }
}

private struct ReleasesListScreen: View {
    @ObservedObject var model: ReleasesListViewModel
    let navigationControl: ShellNavigationControl
    @Environment(\.scenePhase) private var scenePhase
    @State private var tab: ReleasesTab = .releases
    @State private var releasing: ReleaseTarget?
    @State private var showSettings = false
    @State private var confirmMarkAll: ReadyProjectGroup?

    var body: some View {
        VStack(spacing: 0) {
            Picker("Releases sections", selection: $tab) {
                ForEach(ReleasesTab.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, BFSpacing._4)
            .padding(.top, BFSpacing._2)
            .accessibilityIdentifier("requests.release.tabs")
            if tab == .releases {
                releasesTab
            } else {
                ScrollView { ReleasesHelpView().padding(BFSpacing._4) }
            }
        }
        // One readable column on a wide window, as the other Requests screens.
        .readableColumn()
        .background(BFColor.surfaceCanvas)
        .navigationTitle("Releases")
        .navigationBarTitleDisplayMode(.inline)
        .shellNavigationControl(navigationControl)
        .task { await model.loadIfNeeded() }
        // Every 10 seconds while a release deploys, only while the app is active.
        .task(id: scenePhase == .active) {
            guard scenePhase == .active else { return }
            await model.autoRefresh()
        }
        .sheet(item: $releasing) { target in
            ReleaseSheet(target: target, model: model)
        }
        .sheet(isPresented: $showSettings) {
            ReleaseSettingsSheet(model: model)
        }
        .confirmationDialog("Mark all released?", isPresented: Binding(
            get: { confirmMarkAll != nil }, set: { if !$0 { confirmMarkAll = nil } }
        ), titleVisibility: .visible, presenting: confirmMarkAll) { group in
            Button("Mark released") {
                Task { await model.markReleased(group.requests.compactMap { Int($0.id) }) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { group in
            let count = group.requests.count
            let noun = count == 1 ? "change request" : "change requests"
            Text("Mark \(count) \(noun) in \(group.name) as released without deploying?")
        }
        .overlay(alignment: .bottom) { toastView }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showSettings = true
                } label: {
                    Label("Release settings", systemImage: "gearshape")
                }
                .bfPointerHover()
                .accessibilityIdentifier("requests.release.settings")
            }
        }
    }

    private var releasesTab: some View {
        VStack(spacing: 0) {
            Picker("Release lists", selection: $model.view) {
                ForEach(ReleaseView.allCases) { view in
                    Text(model.count(for: view).map { "\(view.title) (\($0))" } ?? view.title).tag(view)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, BFSpacing._4)
            .padding(.top, BFSpacing._2)
            .accessibilityIdentifier("requests.release.views")
            ListScreenHeader(searchText: $model.searchText, searchPrompt: "Search releases") {
                if !model.projectOptions.isEmpty {
                    Picker("Project", selection: $model.project) {
                        Text("All projects").tag(ReleasesListViewModel.allProjects)
                        ForEach(model.projectOptions, id: \.key) { option in
                            Text(option.name).tag(option.key)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .font(RQFont.meta)
                }
            } secondaryRowTrailing: {
                EmptyView()
            }
            content
                .refreshable { await model.load() }
        }
    }

    @ViewBuilder
    private var content: some View {
        if model.view != .ready, model.releases == nil, let error = model.error {
            RequestsErrorCard(message: RequestsErrorCard.message(for: error, subject: "releases")) {
                Task { await model.load() }
            }
        } else if model.releases == nil, model.error == nil {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List {
                if let error = model.error {
                    InlineErrorBanner(message: error) { Task { await model.load() } }
                        .listRowSeparator(.hidden)
                }
                if let project = model.openProject {
                    openProjectSection(project)
                } else if model.isVisibleEmpty {
                    emptyRow
                } else {
                    switch model.view {
                    case .ready: readyCards
                    case .scheduled: scheduledSections
                    case .released: releasedSection
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }

    private var emptyRow: some View {
        let query = model.searchText.trimmingCharacters(in: .whitespaces)
        return Group {
            if model.isFiltered {
                ContentUnavailableView(query.isEmpty ? "No matches" : "No results for “\(query)”",
                                       systemImage: "magnifyingglass",
                                       description: Text("Check the spelling, or pick another project."))
            } else {
                ContentUnavailableView(model.view.emptyTitle, systemImage: "shippingbox",
                                       description: Text(model.view.emptyText))
            }
        }
        .listRowBackground(BFColor.surfaceCanvas)
        .listRowSeparator(.hidden)
    }

    // MARK: Ready

    @ViewBuilder
    private var readyCards: some View {
        let groups = model.readyGroups
        let searching = !model.searchText.trimmingCharacters(in: .whitespaces).isEmpty
        if searching {
            let matches = groups.reduce(0) { $0 + $1.requests.count }
            let matchWord = matches == 1 ? "match" : "matches"
            let projectWord = groups.count == 1 ? "project" : "projects"
            Text("\(matches) \(matchWord) in \(groups.count) \(projectWord)")
                .font(RQFont.meta)
                .foregroundStyle(.secondary)
                .listRowBackground(BFColor.surfaceCanvas)
                .listRowSeparator(.hidden)
        }
        ForEach(groups) { group in
            ReadyProjectCard(group: group, total: model.readyTotals[group.key] ?? group.requests.count,
                             searching: searching, isBusy: model.isScheduling,
                             onOpen: { model.project = group.key },
                             onMarkAll: { confirmMarkAll = group })
                .listRowBackground(BFColor.surfaceCanvas)
                .listRowSeparator(.hidden)
        }
    }

    @ViewBuilder
    private func openProjectSection(_ project: ReadyProjectGroup) -> some View {
        Section {
            ForEach(project.requests) { request in
                ReadyRequestRow(
                    request: request, isBusy: model.isScheduling,
                    onRelease: { releasing = .request(request) },
                    onMarkReleased: { Task { await model.markReleased([Int(request.id)].compactMap { $0 }) } },
                    onHide: { Task { await model.hide([Int(request.id)].compactMap { $0 }) } })
                .listRowBackground(BFColor.surfaceCanvas)
                .listRowSeparatorTint(BFColor.hairline)
            }
            if project.requests.isEmpty { emptyRow }
        } header: {
            HStack(spacing: BFSpacing._2) {
                Button {
                    model.project = ReleasesListViewModel.allProjects
                } label: {
                    Label("All projects", systemImage: "chevron.left")
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("requests.release.allProjects")
                Spacer(minLength: BFSpacing._2)
                Text("\(project.name) · \(project.requests.count)")
                    .font(RQFont.label)
                    .foregroundStyle(.secondary)
                if !project.requests.isEmpty {
                    Button("Mark all released") { confirmMarkAll = project }
                        .buttonStyle(.borderless)
                        .disabled(model.isScheduling)
                }
            }
            .textCase(nil)
        }
    }

    // MARK: Scheduled / Released

    @ViewBuilder
    private var scheduledSections: some View {
        ForEach(model.scheduledDays) { day in
            Section {
                ForEach(day.releases) { release in
                    releaseRow(release, released: false)
                }
            } header: {
                Text(day.date?.formatted(date: .abbreviated, time: .omitted) ?? "No planned date")
                    .font(RQFont.label)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .textCase(nil)
            }
        }
    }

    private var releasedSection: some View {
        ForEach(model.visibleReleases) { release in
            releaseRow(release, released: true)
        }
    }

    private func releaseRow(_ release: RQRelease, released: Bool) -> some View {
        // Not while it deploys: a new date would stop the deploy midway.
        let canReschedule = !released && release.status == .planned && !release.needsWebToSchedule
            && release.deployment?.state != .releasing
        let canRetry = !released && release.deployment?.state == .failed
        return ReleaseRow(release: release, released: released, starting: model.isStarting(release), now: model.now,
                          isBusy: model.isScheduling,
                          onRetry: canRetry ? { Task { await model.retry(release) } } : nil,
                          onReschedule: canReschedule ? { releasing = .release(release) } : nil)
            .listRowBackground(BFColor.surfaceCanvas)
            .listRowSeparatorTint(BFColor.hairline)
    }

    // MARK: Toast

    @ViewBuilder
    private var toastView: some View {
        if let toast = model.toast {
            HStack(spacing: BFSpacing._3) {
                Text(toast.message)
                    .font(RQFont.body)
                    .foregroundStyle(.primary)
                    .lineLimit(3)
                if let undo = toast.undoIds {
                    Button("Undo") { Task { await model.undoHide(undo) } }
                        .font(RQFont.body.weight(.semibold))
                        .accessibilityIdentifier("requests.release.undo")
                }
            }
            .padding(.horizontal, BFSpacing._4)
            .padding(.vertical, BFSpacing._3)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().stroke(BFColor.hairline))
            .padding(.bottom, BFSpacing._4)
            .padding(.horizontal, BFSpacing._4)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .task(id: toast.id) {
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                if model.toast?.id == toast.id { model.toast = nil }
            }
        }
    }
}

// MARK: - Chips

private struct ReleaseChip: View {
    let label: String
    let icon: String
    let family: RQStatusStyle.Family
    var help: String?

    var body: some View {
        let style = RQStatusStyle(family: family, label: label)
        Label(label, systemImage: icon)
            .font(RQFont.pill)
            .labelStyle(.titleAndIcon)
            .foregroundStyle(style.text)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(style.fill, in: Capsule())
            .fixedSize()
            .help(help ?? label)
            .accessibilityLabel("Status: \(label)")
    }
}

private struct MergedTag: View {
    var body: some View {
        let style = RQStatusStyle(family: .purple, label: "Merged")
        Text("Merged")
            .font(RQFont.pill)
            .foregroundStyle(style.text)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(style.fill, in: Capsule())
            .fixedSize()
    }
}

private extension ReleaseStatus {
    var family: RQStatusStyle.Family {
        switch self {
        case .planned: return .blue
        case .inProgress: return .orange
        case .released: return .green
        case .error: return .red
        case .skipped, .other: return .neutral
        }
    }
}

// MARK: - Ready

/// A project's card: name, how many are ready (or match the search), the newest request,
/// Open and Mark all released.
private struct ReadyProjectCard: View {
    let group: ReadyProjectGroup
    let total: Int
    let searching: Bool
    let isBusy: Bool
    let onOpen: () -> Void
    let onMarkAll: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: BFSpacing._2) {
            HStack(alignment: .firstTextBaseline) {
                Text(group.name)
                    .font(RQFont.rowTitle)
                    .lineLimit(1)
                Spacer(minLength: BFSpacing._2)
                Text(searching ? "\(group.requests.count) of \(total) match" : "\(group.requests.count) ready")
                    .font(RQFont.meta)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            if let latest = group.requests.first {
                (Text("Latest: ") + Text(latest.requestNumber).font(RQFont.number)
                    + Text(" " + (latest.title.isBlank ? "Untitled request" : latest.title)))
                    .font(RQFont.meta)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            HStack(spacing: BFSpacing._3) {
                Button("Open", action: onOpen)
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("requests.release.openProject")
                Button("Mark all released", action: onMarkAll)
                    .buttonStyle(.borderless)
                    .disabled(isBusy)
            }
        }
        .padding(BFSpacing._3)
        .background(BFColor.surfaceRaised, in: RoundedRectangle(cornerRadius: BFRadius.md))
        .overlay(RoundedRectangle(cornerRadius: BFRadius.md).stroke(BFColor.hairline))
        .contentShape(Rectangle())
        .onTapGesture(perform: onOpen)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(group.name)
    }
}

/// A completed, merged request waiting for its release.
private struct ReadyRequestRow: View {
    let request: ChangeRequest
    let isBusy: Bool
    let onRelease: () -> Void
    let onMarkReleased: () -> Void
    let onHide: () -> Void

    private var needsWeb: Bool { !request.platforms.isEmpty }

    var body: some View {
        HStack(spacing: BFSpacing._3) {
            RequestRowLink(id: request.id) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(request.requestNumber)
                        .font(RQFont.number)
                        .foregroundStyle(.secondary)
                    Text(request.title.isBlank ? "Untitled request" : request.title)
                        .font(RQFont.rowTitle)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    if needsWeb {
                        Text("Has a platform: schedule it in the web app, which deploys it.")
                            .font(RQFont.meta)
                            .foregroundStyle(.secondary)
                    }
                }
                // On a Mac the row link is a ZStack, which centres its content; keep the
                // number and title on the leading edge.
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            MergedTag()
            Button("Release", action: onRelease)
                .buttonStyle(.bordered)
                .disabled(needsWeb || isBusy)
                .accessibilityIdentifier("requests.release.schedule")
            Menu {
                Button("Mark as released", systemImage: "shippingbox.and.arrow.backward", action: onMarkReleased)
                Button("Hide from Releases", systemImage: "eye.slash", action: onHide)
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(isBusy)
            .accessibilityLabel("More for \(request.title)")
        }
        .padding(.vertical, 6)
    }
}

// MARK: - Scheduled / Released row

private struct ReleaseRow: View {
    let release: RQRelease
    let released: Bool
    let starting: Bool
    let now: Date
    let isBusy: Bool
    let onRetry: (() -> Void)?
    let onReschedule: (() -> Void)?

    var body: some View {
        HStack(alignment: .top, spacing: BFSpacing._3) {
            RequestRowLink(id: release.changeRequestId) {
                VStack(alignment: .leading, spacing: 4) {
                    if let requestId = release.requestId {
                        Text(requestId)
                            .font(RQFont.number)
                            .foregroundStyle(.secondary)
                    }
                    Text(release.title)
                        .font(RQFont.rowTitle)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    if let deployment = release.deployment {
                        ForEach(deployment.items) { item in
                            Text("\(item.repo) \(item.tag)" + (item.error.isEmpty ? "" : " (\(item.error))"))
                                .font(RQFont.meta)
                                .monospacedDigit()
                                .foregroundStyle(item.error.isEmpty ? Color.secondary : BFColor.statusOrangeText)
                        }
                        if deployment.state == .failed, !deployment.reason.isEmpty {
                            Text(deployment.reason)
                                .font(RQFont.meta)
                                .foregroundStyle(BFColor.statusRedText)
                        }
                    }
                    if released, let planned = release.plannedOn {
                        Text("Released \(planned.formatted(date: .abbreviated, time: .omitted))")
                            .font(RQFont.meta)
                            .foregroundStyle(.secondary)
                    } else if !released, let start = release.startsAt {
                        Text(ReleaseDates.formatWhen(start, hasTime: release.hasTime))
                            .font(RQFont.meta)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            VStack(alignment: .trailing, spacing: BFSpacing._2) {
                HStack(spacing: BFSpacing._2) {
                    if !released { MergedTag() }
                    chip
                }
                HStack(spacing: BFSpacing._2) {
                    if let onRetry {
                        Button("Retry", action: onRetry)
                            .buttonStyle(.bordered)
                            .disabled(isBusy)
                            .accessibilityIdentifier("requests.release.retry")
                    }
                    if let onReschedule {
                        Button("Reschedule", action: onReschedule)
                            .buttonStyle(.bordered)
                            .accessibilityIdentifier("requests.release.reschedule")
                    }
                }
            }
        }
        .padding(.vertical, 6)
        .contextMenu {
            if let onReschedule { Button("Reschedule…", systemImage: "calendar", action: onReschedule) }
            if let onRetry { Button("Retry", systemImage: "arrow.clockwise", action: onRetry) }
        }
    }

    @ViewBuilder
    private var chip: some View {
        if starting {
            ReleaseChip(label: DeployState.starting.label, icon: DeployState.starting.icon, family: .orange)
        } else if let deployment = release.deployment {
            ReleaseChip(label: deployment.state.label, icon: deployment.state.icon, family: deployment.state.family,
                        help: deployment.updatedTitle(now: now))
        } else {
            ReleaseChip(label: release.status.displayName, icon: release.status.icon, family: release.status.family)
        }
    }
}

// MARK: - Release sheet

/// A ready request, or a planned release to move: Release now or a date and time, and the
/// version per repo. When the versions can't be loaded, or the request has no repos, the
/// release only gets its date.
private struct ReleaseSheet: View {
    let target: ReleaseTarget
    @ObservedObject var model: ReleasesListViewModel
    @Environment(\.dismiss) private var dismiss

    private enum Mode: String, CaseIterable, Identifiable {
        case now = "Release now"
        case schedule = "Schedule"
        var id: String { rawValue }
    }

    private enum VersionsState {
        case loading
        case loaded([RQVersionRepo])
        case failed
    }

    @State private var mode: Mode = .now
    @State private var when = Date()
    @State private var versions: VersionsState = .loading
    @State private var picks: [String: String] = [:]
    @State private var allowDowngrade = false
    @State private var error: String?

    private var pickable: [RQVersionRepo] {
        guard case .loaded(let repos) = versions else { return [] }
        return repos.filter { !$0.releases.isEmpty && !(picks[$0.repoFullName] ?? "").isEmpty }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(target.title)
                        .font(RQFont.rowTitle)
                    if let current = target.currentDate {
                        LabeledContent("Planned for",
                                       value: ReleaseDates.formatWhen(current, hasTime: target.currentHasTime))
                    }
                }
                Section {
                    Picker("When", selection: $mode) {
                        ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("requests.release.mode")
                    if mode == .now {
                        Text(target.isReschedule ? "It starts again now, as soon as you confirm."
                                                 : "It is released now, as soon as you confirm.")
                            .font(RQFont.meta)
                            .foregroundStyle(.secondary)
                    } else {
                        DatePicker("Release date", selection: $when, in: Calendar.current.startOfDay(for: Date())...,
                                   displayedComponents: .date)
                        DatePicker("Time", selection: $when, displayedComponents: .hourAndMinute)
                    }
                }
                versionsSection
                if let error {
                    Section {
                        Text(error)
                            .foregroundStyle(BFColor.statusRedText)
                    }
                }
            }
            .navigationTitle(target.isReschedule ? "Reschedule release" : "Release")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await submit() }
                    } label: {
                        if model.isScheduling {
                            ProgressView()
                        } else {
                            Text(mode == .now ? "Release now" : "Schedule")
                        }
                    }
                    .disabled(model.isScheduling || isLoadingVersions)
                    .accessibilityIdentifier("requests.release.confirm")
                }
            }
            .task { await loadVersions() }
            .onAppear {
                mode = target.isReschedule ? .schedule : .now
                when = target.initialStart()
            }
        }
        .presentationDetents([.large])
    }

    private var isLoadingVersions: Bool {
        if case .loading = versions { return true }
        return false
    }

    @ViewBuilder
    private var versionsSection: some View {
        switch versions {
        case .loading:
            Section {
                HStack(spacing: BFSpacing._2) {
                    ProgressView()
                    Text("Loading versions…").font(RQFont.meta).foregroundStyle(.secondary)
                }
            }
        case .failed:
            Section {
                Text(target.storedItems.isEmpty
                     ? "Could not load the versions, so this release only gets its date and deploys nothing."
                     : "Could not load the versions. The release keeps the versions it had.")
                    .font(RQFont.meta)
                    .foregroundStyle(.secondary)
            }
        case .loaded(let repos) where !repos.isEmpty:
            Section("Versions to deploy") {
                ForEach(repos) { repo in
                    repoVersion(repo)
                }
            }
            if !pickable.isEmpty {
                Section {
                    Toggle("Older version", isOn: $allowDowngrade)
                        .accessibilityIdentifier("requests.release.allowDowngrade")
                } footer: {
                    Text("Tick to install a version older than what's live, for example to go back after a bad "
                        + "release.")
                }
            }
        case .loaded:
            EmptyView()
        }
    }

    @ViewBuilder
    private func repoVersion(_ repo: RQVersionRepo) -> some View {
        VStack(alignment: .leading, spacing: BFSpacing._2) {
            Text(repo.repo)
                .font(RQFont.rowTitle)
            if !repo.error.isEmpty {
                Text("Could not load the versions of \(repo.repo): \(repo.error)")
                    .font(RQFont.meta)
                    .foregroundStyle(BFColor.statusRedText)
            } else if repo.releases.isEmpty {
                Text("No releases yet, so nothing is deployed for this repo.")
                    .font(RQFont.meta)
                    .foregroundStyle(.secondary)
            } else {
                let tag = picks[repo.repoFullName] ?? ""
                Picker("Version", selection: Binding(
                    get: { picks[repo.repoFullName] ?? "" },
                    set: { picks[repo.repoFullName] = $0 }
                )) {
                    ForEach(repo.releases) { version in
                        Text(repo.label(for: version)).tag(version.tag)
                    }
                }
                .accessibilityLabel("Version for \(repo.repo)")
                if repo.isOlderThanFirstWithCR(tag) {
                    Text("Older than what's live. It doesn't include this change request. Tick Older version to "
                        + "install it anyway.")
                        .font(RQFont.meta)
                        .foregroundStyle(BFColor.statusOrangeText)
                }
                if repo.firstWithCR.isEmpty {
                    Text("No version includes this change request yet.")
                        .font(RQFont.meta)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func loadVersions() async {
        do {
            let repos = try await model.versions(for: target)
            var initial: [String: String] = [:]
            for repo in repos where !repo.releases.isEmpty {
                // A release being moved keeps the versions it had.
                if let stored = target.storedItems.first(where: { $0.repoFullName == repo.repoFullName }),
                   repo.releases.contains(where: { $0.tag == stored.tag }) {
                    initial[repo.repoFullName] = stored.tag
                } else {
                    initial[repo.repoFullName] = repo.defaultTag
                }
            }
            picks = initial
            versions = .loaded(repos)
        } catch {
            versions = .failed
        }
    }

    /// {items, allowDowngrade}, or nil for a date-only release. A release being moved whose
    /// versions can't be loaded keeps the versions it had.
    private var deployPayload: ReleaseDeployPayload? {
        var items = pickable.map {
            ReleaseDeployPayload.Item(repoFullName: $0.repoFullName, tag: picks[$0.repoFullName] ?? "")
        }
        if case .failed = versions {
            items = target.storedItems.map { ReleaseDeployPayload.Item(repoFullName: $0.repoFullName, tag: $0.tag) }
        }
        return items.isEmpty ? nil : ReleaseDeployPayload(items: items, allowDowngrade: allowDowngrade)
    }

    private func submit() async {
        let picked = mode == .now ? Date() : when
        if mode == .schedule, picked <= Date() {
            error = "Pick a time in the future, or use Release now"
            return
        }
        error = nil
        if let failure = await model.schedule(target, at: picked, deploy: deployPayload) {
            error = failure
        } else {
            dismiss()
        }
    }
}

// MARK: - Help

/// The Help tab: what Releases does and how to use it, in plain words.
private struct ReleasesHelpView: View {
    private let steps: [(String, String)] = [
        ("Click Release", "On a change request under Ready."),
        ("Pick versions", "Choose a version for each repository. Newer versions include this request too."),
        ("Release now or schedule", "A scheduled release starts at the time you pick."),
        ("Waits for the build", "BlueRequests waits until that version is built and ready."),
        ("Goes live in order",
         "One service at a time: the backend first, then the services in front of it, the website last."),
        ("Track the status", "The status shows on the change request's row.")
    ]

    // swiftlint:disable:next large_tuple
    private let versionKinds: [(String, RQStatusStyle.Family, String)] = [
        ("Latest", .blue, "the newest version."),
        ("Includes this CR", .green, "the first version with all of this request's changes. Picked for you."),
        ("Older", .neutral, "doesn't contain it. Use only to go back.")
    ]

    private let statuses: [(DeployState, String)] = [
        (.scheduled, "Waiting for its start time. You can still reschedule it, or release it now."),
        (.waitingForBuild, "The version is still being built. It starts on its own when the build is ready."),
        (.releasing, "Going live now, service by service. Nothing to do."),
        (.released, "Live. Done."),
        (.failed, "Something stopped it. The row shows the reason. Fix the cause, or ask your platform admin, "
            + "then Retry.")
    ]

    private let tips: [(String, String)] = [
        ("clock.arrow.circlepath", "To go back to an earlier version, tick Older version in the release dialog."),
        ("calendar.badge.clock",
         "You can reschedule a release until it starts releasing. Reschedule also has Release now, to start it "
             + "straight away."),
        ("trash", "Deleting a release stops it."),
        ("list.number", "One release runs at a time. Others wait their turn."),
        ("eye.slash",
         "Already live, or not meant for release? In Ready, use ··· to mark it as released without deploying, or "
             + "to hide it from Releases.")
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: BFSpacing._5) {
            VStack(alignment: .leading, spacing: BFSpacing._2) {
                heading("Overview")
                Text("Releases puts finished work live. A change request appears under “Ready” once all of its "
                    + "pull requests are merged and it is marked Complete. Releasing it puts that code live.")
                    .font(RQFont.body)
            }
            VStack(alignment: .leading, spacing: BFSpacing._3) {
                heading("How a release works")
                ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                    stepRow(index + 1, title: step.0, text: step.1)
                    if index == 1 {
                        VStack(alignment: .leading, spacing: BFSpacing._2) {
                            ForEach(versionKinds, id: \.0) { kind in
                                HStack(alignment: .firstTextBaseline, spacing: BFSpacing._2) {
                                    ReleaseChip(label: kind.0, icon: "tag", family: kind.1)
                                    Text(kind.2).font(RQFont.meta).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .padding(.leading, 32)
                    }
                }
            }
            VStack(alignment: .leading, spacing: BFSpacing._3) {
                heading("Statuses")
                ForEach(statuses, id: \.0) { status in
                    VStack(alignment: .leading, spacing: BFSpacing._1) {
                        ReleaseChip(label: status.0.label, icon: status.0.icon, family: status.0.family)
                        Text(status.1).font(RQFont.meta).foregroundStyle(.secondary)
                    }
                }
            }
            VStack(alignment: .leading, spacing: BFSpacing._3) {
                heading("Good to know")
                ForEach(tips, id: \.1) { tip in
                    Label {
                        Text(tip.1).font(RQFont.body)
                    } icon: {
                        Image(systemName: tip.0).foregroundStyle(.secondary)
                    }
                }
            }
            VStack(alignment: .leading, spacing: BFSpacing._3) {
                heading("Add a repository to Releases")
                stepRow(1, title: "Ask your platform admin to set it up for deploys",
                        text: "They add it to the deploy list (which service it is and which server it runs on) "
                            + "and turn off automatic updates for that service, so it only goes live through a "
                            + "release. Required.")
                stepRow(2, title: "Link the repository",
                        text: "In the project's settings, under repositories. The BlueRequests GitHub app must be "
                            + "installed on it.")
                stepRow(3, title: "Release it here",
                        text: "Change requests with merged pull requests in that repository can now be released. "
                            + "If a release says “<repository> is not set up for deploys”, step 1 isn't done "
                            + "yet.")
                Text("Step 1 is required: a repository that isn't set up for deploys can be linked, but its "
                    + "releases will fail.")
                    .font(RQFont.meta)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func heading(_ text: String) -> some View {
        Text(text).font(BFFont.sidebarHeader)
    }

    private func stepRow(_ number: Int, title: String, text: String) -> some View {
        HStack(alignment: .top, spacing: BFSpacing._3) {
            Text("\(number)")
                .font(RQFont.number)
                .frame(width: 22, height: 22)
                .background(BFColor.statusBlueFill, in: Circle())
                .foregroundStyle(BFColor.statusBlueText)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(RQFont.rowTitle)
                Text(text).font(RQFont.meta).foregroundStyle(.secondary)
            }
        }
    }
}

/// The web's release settings drawer: the regular cycle, and one-off release dates.
private struct ReleaseSettingsSheet: View {
    @ObservedObject var model: ReleasesListViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var cycle = RQReleaseCycle.default
    @State private var time = Date()
    @State private var customDay = Date()
    @State private var customTime = Date()
    @State private var error: String?
    @State private var notice: String?
    @State private var isLoaded = false

    var body: some View {
        NavigationStack {
            Form {
                if let error {
                    Text(error).foregroundStyle(BFColor.statusRedText).font(RQFont.meta)
                }
                Section("Release cycle") {
                    Picker("Frequency", selection: $cycle.frequency) {
                        ForEach(ReleaseFrequency.allCases) { Text($0.title).tag($0) }
                    }
                    if cycle.frequency.usesWeekday {
                        Picker("Day", selection: $cycle.day) {
                            ForEach(ReleaseWeekday.allCases) { Text($0.title).tag($0) }
                        }
                    } else {
                        Picker("Day of the month", selection: $cycle.dayOfMonth) {
                            Text("Select").tag(Int?.none)
                            ForEach(1...31, id: \.self) { Text("\($0)").tag(Int?.some($0)) }
                        }
                    }
                    DatePicker("Time", selection: $time, displayedComponents: .hourAndMinute)
                    Toggle("Retry automatically", isOn: $cycle.systemRetry)
                    if cycle.systemRetry {
                        Picker("Retries", selection: $cycle.attempts) {
                            Text("Once").tag(1)
                            Text("Twice").tag(2)
                        }
                    }
                    Toggle("Allow manual retry", isOn: $cycle.manualRetry)
                    Button("Save release cycle") {
                        Task { await saveCycle() }
                    }
                    .disabled(model.isScheduling || !isLoaded)
                    .accessibilityIdentifier("requests.release.saveCycle")
                }

                Section {
                    DatePicker("Date", selection: $customDay, in: Calendar.current.startOfDay(for: Date())...,
                               displayedComponents: .date)
                    DatePicker("Time", selection: $customTime, displayedComponents: .hourAndMinute)
                    Button("Add release date") {
                        Task { await addCustom() }
                    }
                    .disabled(model.isScheduling)
                    .accessibilityIdentifier("requests.release.addCustom")
                    ForEach(model.customReleases) { release in
                        if let date = release.date {
                            LabeledContent(date.formatted(date: .abbreviated, time: .omitted),
                                           value: release.time.map {
                                               String(format: "%02d:%02d", $0.hour, $0.minute)
                                           } ?? "")
                        }
                    }
                } header: {
                    Text("Custom releases")
                } footer: {
                    Text("A one-off release date, in addition to the regular cycle.")
                }
                if let notice {
                    Text(notice).font(RQFont.meta).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Release settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task {
                error = await model.loadSettings()
                if let loaded = model.releaseCycle {
                    cycle = loaded
                    if cycle.attempts < 1 { cycle.attempts = 1 }
                    time = (loaded.time ?? ReleaseTime(hour: 18, minute: 0)).date()
                }
                isLoaded = true
            }
        }
    }

    private func saveCycle() async {
        var updated = cycle
        updated.time = ReleaseTime(time)
        error = await model.saveReleaseCycle(updated)
        notice = error == nil ? "Release cycle saved." : nil
    }

    private func addCustom() async {
        error = await model.addCustomRelease(on: customDay, at: ReleaseTime(customTime))
        notice = error == nil ? "Release date added." : nil
    }
}
