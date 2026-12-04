import SwiftUI

// MARK: - SAP Trial Destination
// Ported from trm web's SAP ABAP Trial page (a4hSession.js). Start a temporary SAP trial
// system, watch it come up, warm it, extend it, and end it (which deletes the system).
// Laid out as a standard grouped list: sections for status, connection, warm-up and
// actions, with the destructive action on its own at the bottom.

struct A4HSessionView: View {
    @ObservedObject var state: RequestsState
    var navigationControl: ShellNavigationControl = .none

    var body: some View {
        NavigationStack {
            if let model = state.a4h {
                A4HSessionScreen(model: model, navigationControl: navigationControl)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .shellNavigationControl(navigationControl)
            }
        }
    }
}

private struct A4HSessionScreen: View {
    @ObservedObject var model: A4HSessionViewModel
    let navigationControl: ShellNavigationControl

    @State private var confirmEnd = false
    @State private var copied = false
    @State private var now = Date()
    private let clock = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        Group {
            if let session = model.session {
                if session.canStart {
                    emptyState(session)
                } else {
                    sessionList(session)
                }
            } else if let error = model.error {
                RequestsErrorCard(message: error) { Task { await model.refresh() } }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        // A readable column on a wide Mac window (labels and values stay close together),
        // centered; iPhone is narrower than this, so it is unaffected.
        .frame(maxWidth: 680)
        .frame(maxWidth: .infinity)
        .background(BFColor.surfaceCanvas)
        .navigationTitle("SAP Trial")
        .navigationBarTitleDisplayMode(.inline)
        .shellNavigationControl(navigationControl)
        // One poll loop. Starting, warming or ending changes how soon to ask again, so a
        // change of state or warm-up restarts it (cancelling any sleep) at the new pace.
        .task(id: model.session.map { "\($0.state)/\($0.warm ?? "")" }) { await model.run() }
        .onReceive(clock) { now = $0 }
        .confirmationDialog(endTitle, isPresented: $confirmEnd, titleVisibility: .visible) {
            Button(endButton, role: .destructive) { Task { await model.end() } }
            Button("Keep It", role: .cancel) {}
        } message: {
            Text("The system and anything saved on it will be deleted. This cannot be undone.")
        }
    }

    private var isStartingNow: Bool { model.session?.isStarting == true }
    private var endTitle: String { isStartingNow ? "Cancel Starting Your System?" : "End Your SAP Trial System?" }
    private var endButton: String { isStartingNow ? "Cancel Start" : "End Session" }

    // MARK: Nothing running

    private func emptyState(_ session: A4HSession) -> some View {
        ContentUnavailableView {
            Label(session.stateValue == .terminated ? "Session Ended" : "No Active Session",
                  systemImage: "server.rack")
        } description: {
            Text("Start your own temporary SAP ABAP trial system. It takes about four minutes to be ready, "
                 + "and is deleted when the session ends.")
        } actions: {
            if let error = model.error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(BFColor.statusRedText)
                    .accessibilityIdentifier("a4h.error")
            }
            Button {
                Task { await model.start() }
            } label: {
                if model.isBusy {
                    HStack(spacing: 8) { ProgressView().controlSize(.small); Text(model.busyLabel ?? "Starting…") }
                } else {
                    Text("Start Session")
                }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .tint(BFColor.primary)
            .disabled(model.isBusy)
            .bfPointerHover()
        }
    }

    // MARK: A session

    private func sessionList(_ session: A4HSession) -> some View {
        List {
            if let error = model.error {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(BFColor.statusRedText)
                        .accessibilityIdentifier("a4h.error")
                }
            }

            statusSection(session)

            if session.isActive, let host = session.publicIp { connectionSection(session, host: host) }
            if session.isReady, session.warmValue != .unavailable { warmSection(session) }
            actionsSection(session)
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .refreshable { await model.refresh() }
        .animation(.default, value: session)
    }

    // MARK: Status

    private func statusSection(_ session: A4HSession) -> some View {
        Section {
            LabeledContent("Status") {
                Text(session.stateLabel)
                    .foregroundStyle(session.isReady ? BFColor.primary : Color.primary)
                    .accessibilityIdentifier("a4h.status")
            }

            if let label = model.busyLabel {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(label).foregroundStyle(.secondary)
                }
                .accessibilityIdentifier("a4h.busy")
            }

            if session.isStarting {
                startingProgress(session)
            }

            if session.isReady, let remaining = session.remainingText(now: now) {
                LabeledContent("Time Remaining", value: remaining)
            }
        } header: {
            Text("Status")
        } footer: {
            if session.isReady {
                Text("The session ends after three hours, or after an hour of inactivity. "
                     + "You can extend it by one hour at a time.")
            }
        }
    }

    /// The wait: a bar that fills against the usual four minutes (indeterminate once it runs
    /// over), the steps with a check or spinner, and when the screen last heard back.
    private func startingProgress(_ session: A4HSession) -> some View {
        let elapsed = model.startingSince.map { now.timeIntervalSince($0) } ?? 0
        return VStack(alignment: .leading, spacing: 12) {
            progressBar(elapsed: elapsed, expected: A4HProgress.startingSeconds,
                        caption: "Usually about 4 minutes")
                .accessibilityIdentifier("a4h.progress")

            ForEach(Array(A4HSession.steps.enumerated()), id: \.offset) { index, label in
                stepRow(label, index: index, active: session.activeStep ?? 0)
            }

            HStack {
                if let detail = session.stepDetail { Text(detail) }
                Spacer()
                if let updated = model.lastUpdated { Text("Updated \(Self.ago(now.timeIntervalSince(updated)))") }
            }
            .font(.footnote.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }

    private func stepRow(_ label: String, index: Int, active: Int) -> some View {
        HStack(spacing: 10) {
            ZStack {
                if index < active {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(BFColor.primary)
                } else if index == active {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "circle").foregroundStyle(.tertiary)
                }
            }
            .frame(width: 22, height: 22)
            Text(label)
                .fontWeight(index == active ? .semibold : .regular)
                .foregroundStyle(index <= active ? Color.primary : Color.secondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(index < active ? "Done" : index == active ? "In progress" : "Waiting")
    }

    /// Determinate while within the usual time, then indeterminate with "taking longer".
    @ViewBuilder
    private func progressBar(elapsed: TimeInterval, expected: TimeInterval, caption: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let fraction = A4HProgress.fraction(elapsed: elapsed, expected: expected) {
                ProgressView(value: fraction).tint(BFColor.primary)
            } else {
                ProgressView().progressViewStyle(.linear).tint(BFColor.primary)
            }
            HStack {
                Text("Elapsed \(A4HProgress.clock(elapsed))")
                Spacer()
                Text(elapsed >= expected ? "Taking longer than usual" : caption)
            }
            .font(.footnote.monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }

    // MARK: Connection

    private func connectionSection(_ session: A4HSession, host: String) -> some View {
        Section {
            LabeledContent("Host") {
                HStack(spacing: 10) {
                    Text(host).textSelection(.enabled)
                    Button {
                        UIPasteboard.general.string = host
                        copied = true
                    } label: {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Copy Host")
                    .bfPointerHover()
                    .task(id: copied) {
                        guard copied else { return }
                        try? await Task.sleep(for: .seconds(1.5))
                        copied = false
                    }
                }
            }
            LabeledContent("SAP GUI", value: "Instance 00 (port 3200)")
            LabeledContent("ADT") {
                VStack(alignment: .trailing, spacing: 2) {
                    Text(verbatim: "http://\(host):50000")
                    Text(verbatim: "https://\(host):50001")
                }
                .textSelection(.enabled)
            }
        } header: {
            Text("Connection")
        } footer: {
            if !session.isReady {
                Text("The address is known, but SAP is still starting. Connect once the status shows Ready.")
            }
        }
    }

    // MARK: Warm-up

    private func warmSection(_ session: A4HSession) -> some View {
        Section {
            switch session.warmValue {
            case .warming:
                let elapsed = model.warmingSince.map { now.timeIntervalSince($0) } ?? 0
                progressBar(elapsed: elapsed, expected: A4HProgress.warmingSeconds,
                            caption: "About a minute")
                    .accessibilityIdentifier("a4h.warmProgress")
            case .warm:
                Label("Warm. Your first connection will be fast.", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(BFColor.primary)
            case .failed:
                Label("The warm-up did not work. You can try again.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(BFColor.statusRedText)
            default:
                EmptyView()
            }
            if session.canWarm {
                Button("Warm Up SAP") { Task { await model.warm() } }
                    .disabled(model.isBusy)
                    .bfPointerHover()
            }
        } header: {
            Text("SAP Warm-Up")
        } footer: {
            if session.warmValue == nil {
                Text("SAP is slow on the very first login, up to a minute. Warm it up before you connect your tools.")
            }
        }
    }

    // MARK: Actions

    @ViewBuilder
    private func actionsSection(_ session: A4HSession) -> some View {
        if session.isReady {
            Section {
                Button("Extend by 1 Hour") { Task { await model.extend() } }
                    .disabled(model.isBusy)
                    .bfPointerHover()
            }
        }
        if session.isActive {
            Section {
                Button(session.isStarting ? "Cancel Start" : "End Session", role: .destructive) { confirmEnd = true }
                    .disabled(model.isBusy)
                    .bfPointerHover()
            }
        }
    }

    private static func ago(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        return total < 5 ? "just now" : "\(total)s ago"
    }
}

// MARK: - Preview
// A simulated session (about 25 s to ready, a 10 s warm-up), so the whole screen can be
// exercised in the Xcode canvas with no backend.

#Preview("SAP Trial") {
    NavigationStack {
        A4HSessionScreen(model: A4HSessionViewModel(service: FixtureA4HService()), navigationControl: .none)
    }
}
