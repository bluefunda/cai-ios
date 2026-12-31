import Charts
import SwiftUI

// MARK: - Overview
// The Requests dashboard (web requests/overview): range 7 / 30 / 90 days, four KPI cards,
// then Needs my attention, Projects, Upcoming releases, Completed per week, Stale requests
// and Recently completed. A project's Overview tab reuses the cards and panels.

struct OverviewView: View {
    @ObservedObject var state: RequestsState
    var navigationControl: ShellNavigationControl = .none
    @EnvironmentObject private var workspace: WorkspaceStore

    var body: some View {
        NavigationStack {
            Group {
                if let model = state.overview {
                    OverviewScreen(model: model, state: state, onNewRequest: newRequest)
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .shellNavigationControl(navigationControl)
            .navigationDestination(for: String.self) { id in
                ChangeRequestDetailView(changeRequestId: id, state: state, origin: .requests)
            }
        }
    }

    private func newRequest() {
        workspace.navigate(to: .requests(.requests))
        state.requestsPath = []
        state.isCreatingRequest = true
    }
}

private struct OverviewScreen: View {
    @ObservedObject var model: OverviewViewModel
    @ObservedObject var state: RequestsState
    let onNewRequest: () -> Void
    @EnvironmentObject private var workspace: WorkspaceStore

    private let columns = [GridItem(.adaptive(minimum: 300), spacing: BFSpacing._3, alignment: .top)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: BFSpacing._4) {
                HStack {
                    Picker("Time range", selection: $model.days) {
                        ForEach(OverviewMetrics.ranges, id: \.self) { Text("\($0) days").tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 320)
                    .accessibilityIdentifier("overview.range")
                    Spacer()
                    if let loadedAt = model.loadedAt {
                        Text("updated \(OverviewMetrics.updatedLabel(loadedAt, now: model.now))")
                            .font(RQFont.meta)
                            .foregroundStyle(.secondary)
                    }
                }
                content
            }
            .padding(BFSpacing._4)
        }
        .background(BFColor.surfaceCanvas)
        .navigationTitle("Overview")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                NewRequestToolbarButton(action: onNewRequest)
            }
        }
        .task { await model.loadIfNeeded() }
        .refreshable { await model.load() }
        // Keeps "updated 5 min ago" and the day labels current.
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                model.now = Date()
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if let error = model.error, model.rows.isEmpty {
            RequestsErrorCard(message: RequestsErrorCard.message(for: error, subject: "the overview")) {
                Task { await model.load() }
            }
        } else if !model.hasLoaded {
            ProgressView().frame(maxWidth: .infinity, minHeight: 200)
        } else {
            if model.capped {
                Text("Showing the latest \(model.rows.count) requests; older ones are not included.")
                    .font(RQFont.meta)
                    .foregroundStyle(.secondary)
            }
            OverviewKpiRow(model: model)
            LazyVGrid(columns: columns, alignment: .leading, spacing: BFSpacing._3) {
                attentionPanel
                projectsPanel
                releasesPanel
                OverviewChartPanel(rows: model.rows, days: model.days, now: model.now)
                stalePanel
                recentPanel
            }
        }
    }

    private var attentionPanel: some View {
        let mine = OverviewMetrics.assignedToUser(model.rows, userId: state.currentUserId)
        return OverviewPanel(title: "Needs my attention", action: "All requests", onAction: openRequests) {
            if mine.isEmpty {
                OverviewEmpty("Nothing is assigned to you right now.")
            } else {
                ForEach(mine) { request in
                    let label = OverviewMetrics.dayLabel(request.updatedAt, now: model.now)
                    OverviewRequestRow(request: request, note: label.isEmpty ? "" : "updated \(label)")
                }
            }
        }
    }

    private var projectsPanel: some View {
        let loads = OverviewMetrics.projectBreakdown(model.rows, projectNames: model.projectNames)
        return OverviewPanel(title: "Projects", action: "All projects",
                             onAction: { workspace.navigate(to: .requests(.projects)) }) {
            if loads.isEmpty {
                OverviewEmpty("No projects with requests yet.")
            } else {
                ForEach(loads) { OverviewProjectRow(project: $0) }
            }
        }
    }

    private var releasesPanel: some View {
        OverviewReleasesPanel(releases: model.releases, rows: model.rows, now: model.now, limit: OverviewMetrics.releaseLimit,
                              emptyText: "No upcoming releases with a planned date.",
                              onAction: { workspace.navigate(to: .requests(.releases)) })
    }

    private var stalePanel: some View {
        let stuck = OverviewMetrics.staleRequests(model.rows, now: model.now)
        return OverviewPanel(title: "Stale requests", action: "All requests", onAction: openRequests) {
            if stuck.isEmpty {
                OverviewEmpty("No open request has been inactive for \(OverviewMetrics.stuckDays) days or more.")
            } else {
                ForEach(stuck) { OverviewRequestRow(request: $0.request, note: "\($0.idleDays) days inactive") }
            }
        }
    }

    private var recentPanel: some View {
        let recent = OverviewMetrics.recentCompleted(model.rows, days: model.days, now: model.now)
        return OverviewPanel(title: "Recently completed change requests", action: "View all", onAction: openRequests) {
            if recent.isEmpty {
                OverviewEmpty("No requests were completed in the last \(model.days) days.")
            } else {
                ForEach(recent) { request in
                    OverviewRequestRow(request: request,
                                       note: OverviewMetrics.dayLabel(OverviewMetrics.completionDate(request), now: model.now),
                                       completed: true)
                }
            }
        }
    }

    private func openRequests() { workspace.navigate(to: .requests(.requests)) }
}

// MARK: - KPI cards

private func plural(_ count: Int, _ word: String) -> String { "\(count) \(word)\(count == 1 ? "" : "s")" }

private struct OverviewKpiRow: View {
    @ObservedObject var model: OverviewViewModel

    var body: some View {
        let summary = OverviewMetrics.rangeSummary(model.rows, days: model.days, now: model.now)
        let active = OverviewMetrics.activeProjectIds(model.rows, projects: model.projects)
        let liveProjects = model.projects.filter { !$0.isArchived }.count
        let due = OverviewMetrics.projectsWithReleasesDue(model.releases, rows: model.rows, now: model.now)
        let openWork = model.rows.filter {
            !$0.isArchived && $0.projectId.map(active.contains) == true && !OverviewMetrics.isCompleted($0)
        }
        let projectNote = due.map { "\($0.intersection(active).count) with releases due this month" }
            ?? plural(openWork.count, "open request")
        OverviewKpiGrid {
            OverviewKpiCard(label: "Completed (\(model.days)d)", value: "\(summary.completed)",
                            note: completedNote(summary), highlighted: true)
            OverviewKpiCard(label: "Active projects", value: "\(liveProjects)", note: projectNote)
            OverviewKpiCard(label: "In progress CRs", value: "\(OverviewMetrics.inProgress(model.rows).count)", note: "")
            OverviewKpiCard(label: "Avg. cycle time", value: summary.cycle.map { String(format: "%.1f", $0) } ?? "–",
                            unit: summary.cycle == nil ? "" : " days", note: cycleNote(summary))
        }
    }

    private func completedNote(_ summary: OverviewRangeSummary) -> String {
        let suffix = " vs previous \(model.days) days"
        guard let change = summary.change else { return summary.completed > 0 ? "New\(suffix)" : "No completions yet" }
        if change == 0 { return "No change\(suffix)" }
        return "\(change > 0 ? "▲" : "▼") \(abs(change))%\(suffix) (\(summary.previousCompleted) → \(summary.completed))"
    }

    private func cycleNote(_ summary: OverviewRangeSummary) -> String {
        let based = summary.completed > 0
            ? "\(plural(summary.completed, "request")) vs \(summary.previousCompleted) before" : "No completions in this range"
        guard let delta = summary.cycleDelta else { return based }
        if delta == 0 { return "Same as previous \(model.days) days · \(based)" }
        let faster = delta < 0
        return "\(faster ? "▼" : "▲") \(String(format: "%.1f", abs(delta)))d \(faster ? "faster" : "slower") "
            + "than previous \(model.days) days · \(based)"
    }
}

struct OverviewKpiGrid<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: BFSpacing._3, alignment: .top)],
                  alignment: .leading, spacing: BFSpacing._3, content: content)
    }
}

struct OverviewKpiCard: View {
    let label: String
    let value: String
    var unit = ""
    let note: String
    var highlighted = false

    var body: some View {
        VStack(alignment: .leading, spacing: BFSpacing._1) {
            Text(label)
                .font(RQFont.label)
                .foregroundStyle(highlighted ? BFColor.textInverse.opacity(0.8) : .secondary)
            (Text(value).font(.system(size: 26, weight: .semibold)).monospacedDigit()
                + Text(unit).font(RQFont.meta))
                .foregroundStyle(highlighted ? BFColor.textInverse : .primary)
            Text(note)
                .font(RQFont.meta)
                .foregroundStyle(highlighted ? BFColor.textInverse.opacity(0.8) : .secondary)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, minHeight: 96, alignment: .topLeading)
        .padding(BFSpacing._3)
        .background(highlighted ? BFColor.secondaryAdaptive : BFColor.surfaceRaised,
                    in: RoundedRectangle(cornerRadius: BFRadius.lg))
        .overlay(RoundedRectangle(cornerRadius: BFRadius.lg).stroke(BFColor.hairline))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Panels

struct OverviewPanel<Content: View>: View {
    let title: String
    var action: String?
    var onAction: (() -> Void)?
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: BFSpacing._2) {
            HStack {
                Text(title).font(RQFont.rowTitle)
                Spacer()
                if let action, let onAction {
                    Button(action: onAction) {
                        Label(action, systemImage: "arrow.right").labelStyle(.titleAndIcon)
                    }
                    .font(RQFont.meta)
                    .buttonStyle(.borderless)
                    .bfPointerHover()
                }
            }
            content()
        }
        .padding(BFSpacing._3)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(BFColor.surfaceRaised, in: RoundedRectangle(cornerRadius: BFRadius.lg))
        .overlay(RoundedRectangle(cornerRadius: BFRadius.lg).stroke(BFColor.hairline))
    }
}

struct OverviewEmpty: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(RQFont.meta)
            .foregroundStyle(.secondary)
            .padding(.vertical, BFSpacing._2)
    }
}

/// A request that opens its detail: title, number, priority, and a note on the right.
struct OverviewRequestRow: View {
    let request: ChangeRequest
    let note: String
    var completed = false

    var body: some View {
        NavigationLink(value: request.id) {
            HStack(alignment: .top, spacing: BFSpacing._2) {
                if completed {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(BFColor.statusGreenText)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(request.title.isBlank ? "Untitled request" : request.title)
                        .font(RQFont.body)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    HStack(spacing: BFSpacing._2) {
                        Text(request.requestNumber).font(RQFont.number).foregroundStyle(.secondary)
                        if let project = request.projectName, completed {
                            Text(project).font(RQFont.meta).foregroundStyle(.secondary).lineLimit(1)
                        }
                        if let severity = request.severity, !severity.isBlank {
                            PriorityPill(text: severity)
                        }
                    }
                }
                Spacer(minLength: BFSpacing._2)
                Text(note).font(RQFont.meta).foregroundStyle(.secondary).monospacedDigit()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.vertical, 2)
    }
}

private struct OverviewProjectRow: View {
    let project: OverviewProjectLoad
    @EnvironmentObject private var workspace: WorkspaceStore

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(project.name).font(RQFont.body).lineLimit(1)
                Spacer()
                Text(plural(project.total, "request")).font(RQFont.meta).foregroundStyle(.secondary)
            }
            GeometryReader { proxy in
                HStack(spacing: 0) {
                    segment(project.done, BFColor.success, proxy.size.width)
                    segment(project.active, BFColor.happyOrange, proxy.size.width)
                    segment(project.open, BFColor.neutral400, proxy.size.width)
                }
                .clipShape(Capsule())
            }
            .frame(height: 6)
            .accessibilityLabel("\(project.done) done, \(project.active) active, \(project.open) open")
            Text("\(project.done) done · \(project.active) active · \(project.open) open")
                .font(RQFont.meta)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    private func segment(_ count: Int, _ color: Color, _ width: CGFloat) -> some View {
        color.frame(width: project.total > 0 ? width * CGFloat(count) / CGFloat(project.total) : 0)
    }
}

struct OverviewReleasesPanel: View {
    let releases: [RQRelease]
    let rows: [ChangeRequest]
    let now: Date
    let limit: Int
    let emptyText: String
    let onAction: () -> Void

    var body: some View {
        let upcoming = OverviewMetrics.upcomingReleases(releases, rows: rows, now: now, limit: limit)
        OverviewPanel(title: "Upcoming releases", action: "All releases", onAction: onAction) {
            if upcoming.isEmpty {
                OverviewEmpty(emptyText)
            } else {
                ForEach(upcoming) { item in
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.release.title).font(RQFont.body).lineLimit(2)
                            HStack(spacing: BFSpacing._2) {
                                if let project = item.projectName {
                                    Text(project).font(RQFont.meta).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Text(item.release.status.displayName).font(RQFont.meta).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Text((item.overdue ? "Overdue · " : "") + OverviewMetrics.dayLabel(item.release.plannedOn, now: now))
                            .font(RQFont.meta)
                            .foregroundStyle(item.overdue ? BFColor.statusRedText : .secondary)
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }
}

private struct OverviewChartPanel: View {
    let rows: [ChangeRequest]
    let days: Int
    let now: Date

    var body: some View {
        let buckets = OverviewMetrics.completedPerBucket(rows, days: days, now: now)
        let unit = days <= 7 ? "day" : "week"
        let step = days <= 7 ? 1 : 7
        OverviewPanel(title: "Completed per \(unit)") {
            Chart(Array(buckets.enumerated()), id: \.offset) { _, bucket in
                AreaMark(x: .value("Start", bucket.start), y: .value("Completed", bucket.count))
                    .foregroundStyle(LinearGradient(colors: [BFColor.primary.opacity(0.22), BFColor.primary.opacity(0)],
                                                    startPoint: .top, endPoint: .bottom))
                LineMark(x: .value("Start", bucket.start), y: .value("Completed", bucket.count))
                    .foregroundStyle(BFColor.primary)
                    .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
            }
            .chartYAxis(.hidden)
            .frame(height: 150)
            .accessibilityLabel("Completed per \(unit): \(buckets.reduce(0) { $0 + $1.count }) in total")
            if let first = buckets.first, first.days < step {
                Text("The first \(unit) covers \(plural(first.days, "day")) of the range.")
                    .font(RQFont.meta)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Project Overview

/// A project's Overview tab: KPI cards, repositories, recently completed, requests by status,
/// open by priority, team and upcoming releases.
struct ProjectOverviewSection: View {
    @ObservedObject var model: OverviewViewModel
    let project: ProjectDetail
    @EnvironmentObject private var workspace: WorkspaceStore
    @State private var showAllRepos = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: BFSpacing._3) {
                Picker("Time range", selection: $model.days) {
                    ForEach(OverviewMetrics.projectRanges, id: \.self) { Text($0 > 0 ? "\($0) days" : "All time").tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 320)
                if let error = model.error, model.rows.isEmpty {
                    RequestsErrorCard(message: RequestsErrorCard.message(for: error, subject: "the project overview")) {
                        Task { await model.load() }
                    }
                } else if !model.hasLoaded {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 160)
                } else {
                    if model.capped {
                        Text("Showing the latest \(model.rows.count) requests.").font(RQFont.meta).foregroundStyle(.secondary)
                    }
                    kpis
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: BFSpacing._3, alignment: .top)],
                              alignment: .leading, spacing: BFSpacing._3) {
                        reposPanel
                        recentPanel
                        statusPanel
                        priorityPanel
                        teamPanel
                        OverviewReleasesPanel(releases: model.releases, rows: model.rows, now: model.now, limit: 4,
                                              emptyText: "No upcoming releases for this project.",
                                              onAction: { workspace.navigate(to: .requests(.releases)) })
                    }
                }
            }
            .padding(BFSpacing._4)
        }
        .task { await model.loadIfNeeded() }
        .refreshable { await model.load() }
    }

    private var kpis: some View {
        let kpis = OverviewMetrics.projectKpis(model.rows, days: model.days, now: model.now)
        let based = kpis.completed > 0 ? "from \(plural(kpis.completed, "request"))" : "No completions in this range"
        let cycleNote = kpis.cycleDelta.map {
            "\($0 <= 0 ? "▼" : "▲") \(String(format: "%.1f", abs($0)))d vs previous period · \(based)"
        } ?? based
        return OverviewKpiGrid {
            OverviewKpiCard(label: "Repositories", value: model.repos.map { "\($0.count)" } ?? "–",
                            note: model.repos == nil ? "Not available" : "linked to this project")
            OverviewKpiCard(label: "Total requests", value: "\(kpis.total)", note: "+\(kpis.createdThisMonth) this month")
            OverviewKpiCard(label: "Open", value: "\(kpis.open)", note: "\(kpis.backlog) backlog · \(kpis.active) active")
            OverviewKpiCard(label: model.days > 0 ? "Completed (\(model.days)d)" : "Completed", value: "\(kpis.completed)",
                            note: "\(kpis.completedPercent)% of all requests", highlighted: true)
            OverviewKpiCard(label: "Avg. cycle time", value: kpis.cycle.map { String(format: "%.1f", $0) } ?? "–",
                            unit: kpis.cycle == nil ? "" : " days", note: cycleNote)
        }
    }

    private var reposPanel: some View {
        OverviewPanel(title: "Repositories") {
            if let repos = model.repos, !repos.isEmpty {
                ForEach(showAllRepos ? repos : Array(repos.prefix(4))) { repo in
                    HStack {
                        if let url = URL(string: "https://github.com/\(repo.fullName)") {
                            Link(repo.fullName, destination: url).font(RQFont.body).lineLimit(1)
                        }
                        Spacer()
                        Text(repo.defaultBranch).font(RQFont.meta).foregroundStyle(.secondary)
                    }
                }
                if repos.count > 4 {
                    Button(showAllRepos ? "Show fewer" : "Show \(repos.count - 4) more") { showAllRepos.toggle() }
                        .font(RQFont.meta)
                        .buttonStyle(.borderless)
                }
            } else {
                OverviewEmpty(model.repos == nil ? "Repositories could not be loaded." : "No repositories linked yet.")
            }
        }
    }

    private var recentPanel: some View {
        let recent = OverviewMetrics.recentCompletedRows(model.rows, days: model.days, now: model.now)
        return OverviewPanel(title: "Recently completed") {
            if recent.isEmpty {
                OverviewEmpty("No requests completed \(model.days > 0 ? "in the last \(model.days) days" : "yet").")
            } else {
                ForEach(recent) { request in
                    OverviewRequestRow(request: request,
                                       note: OverviewMetrics.dayLabel(OverviewMetrics.completionDate(request), now: model.now),
                                       completed: true)
                }
            }
        }
    }

    private var statusPanel: some View {
        OverviewPanel(title: "Requests by status") {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: BFSpacing._2) {
                ForEach(OverviewMetrics.statusCounts(model.rows)) { tile in
                    let highlighted = tile.label == "Completed"
                    VStack(alignment: .leading, spacing: 2) {
                        Text(tile.label).font(RQFont.meta)
                        Text("\(tile.count)").font(.system(size: 20, weight: .semibold)).monospacedDigit()
                    }
                    .foregroundStyle(highlighted ? BFColor.textInverse : .primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(BFSpacing._2)
                    .background(highlighted ? BFColor.secondaryAdaptive : BFColor.surfaceCard,
                                in: RoundedRectangle(cornerRadius: BFRadius.md))
                }
            }
        }
    }

    private var priorityPanel: some View {
        let counts = OverviewMetrics.priorityCounts(model.rows)
        let maxCount = max(1, counts.map(\.count).max() ?? 1)
        return OverviewPanel(title: "Open by priority") {
            if counts.isEmpty {
                OverviewEmpty("No open requests.")
            } else {
                ForEach(counts) { count in
                    HStack(spacing: BFSpacing._2) {
                        Text(count.label).font(RQFont.meta).frame(width: 64, alignment: .leading)
                        GeometryReader { proxy in
                            Capsule().fill(BFColor.primary.opacity(0.7))
                                .frame(width: proxy.size.width * CGFloat(count.count) / CGFloat(maxCount))
                        }
                        .frame(height: 6)
                        Text("\(count.count)").font(RQFont.meta).monospacedDigit()
                    }
                }
            }
        }
    }

    private var teamPanel: some View {
        let members = OverviewMetrics.teamLoad(project.team, rows: model.rows, ownerId: project.ownerId)
        return OverviewPanel(title: "Team") {
            if members.isEmpty {
                OverviewEmpty("No members yet.")
            } else {
                ForEach(members) { item in
                    HStack(spacing: BFSpacing._2) {
                        RQAvatar(urlString: item.member.profileImageURL, size: 24)
                        Text(item.member.name).font(RQFont.body).lineLimit(1)
                        Spacer()
                        Text((item.isOwner ? "Owner · " : "") + plural(item.open, "open request"))
                            .font(RQFont.meta)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}
