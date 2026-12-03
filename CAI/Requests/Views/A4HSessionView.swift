import SwiftUI

// MARK: - SAP Trial Destination
// Ported from trm web's SAP ABAP Trial page (a4hSession.js). Start a temporary SAP trial
// system, watch it come up, warm it, extend it, and end it (which deletes the system).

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
    @State private var now = Date()
    private let clock = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Start your own temporary SAP ABAP trial system. It takes about four minutes to be ready. "
                     + "The session ends after three hours (you can extend it by one hour at a time) or after "
                     + "an hour of inactivity, and the system is deleted when it ends.")
                    .font(RQFont.body)
                    .foregroundStyle(BFColor.secondaryAdaptive)

                if let error = model.error {
                    Text(error)
                        .font(RQFont.body)
                        .foregroundStyle(BFColor.statusRedText)
                        .accessibilityIdentifier("a4h.error")
                }

                if let session = model.session {
                    card(session)
                } else if model.error == nil {
                    ProgressView().frame(maxWidth: .infinity)
                }
            }
            .padding(16)
            .frame(maxWidth: 640, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(BFColor.surfaceCanvas)
        .navigationTitle("SAP Trial")
        .navigationBarTitleDisplayMode(.inline)
        .shellNavigationControl(navigationControl)
        // One poll loop. Starting, warming or ending changes how soon to ask again, so a
        // change of state or warm-up restarts it (cancelling any sleep) at the new pace.
        .task(id: model.session.map { "\($0.state)/\($0.warm ?? "")" }) { await model.run() }
        .onReceive(clock) { now = $0 }
        .refreshable { await model.refresh() }
        .confirmationDialog("End your SAP trial system?", isPresented: $confirmEnd, titleVisibility: .visible) {
            Button("End session", role: .destructive) { Task { await model.end() } }
            Button("Keep it", role: .cancel) {}
        } message: {
            Text("The system and anything saved on it will be deleted. This cannot be undone.")
        }
    }

    // MARK: Card

    private func card(_ session: A4HSession) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            row("Status", session.stateLabel)
                .accessibilityIdentifier("a4h.status")

            if session.isStarting {
                startingProgress(session)
            } else if let step = session.activeStep {
                steps(active: step, spinning: false)
            }

            if let label = model.busyLabel {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(label).font(RQFont.body)
                }
                .accessibilityIdentifier("a4h.busy")
            }

            if session.isReady, let remaining = session.remainingText(now: now) {
                row("Time remaining", remaining)
            }

            if session.isReady, session.warmValue != .unavailable {
                row("SAP warm-up", warmText(session.warmValue))
            }

            if let host = session.publicIp, session.isActive {
                if !session.isReady {
                    Text("The address is known, but SAP is still starting. Connect once the status shows Ready.")
                        .font(RQFont.meta)
                        .foregroundStyle(BFColor.secondaryAdaptive)
                }
                HStack(alignment: .firstTextBaseline) {
                    row("Host", host)
                    Button("Copy") { UIPasteboard.general.string = host }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Copy host")
                }
                row("SAP GUI", "Instance 00 (port 3200)")
                row("ABAP Development Tools", "http://\(host):50000 · https://\(host):50001")
            }

            actions(session)
        }
        .padding(16)
        .background(BFColor.surfaceRaised, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(BFColor.hairline))
    }

    /// The wait: an animated bar, elapsed time against the usual four minutes, the current
    /// step spelled out, and when the screen last heard back.
    private func startingProgress(_ session: A4HSession) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ProgressView().progressViewStyle(.linear).tint(BFColor.primary)
            HStack {
                if let since = model.startingSince {
                    Text("Elapsed \(Self.clock(now.timeIntervalSince(since))) · usually about 4 min")
                }
                Spacer()
                if let updated = model.lastUpdated {
                    Text("Updated \(Self.ago(now.timeIntervalSince(updated)))")
                }
            }
            .font(RQFont.meta.monospacedDigit())
            .foregroundStyle(BFColor.secondaryAdaptive)
            .accessibilityIdentifier("a4h.elapsed")

            steps(active: session.activeStep ?? 0, spinning: true)

            if let detail = session.stepDetail {
                Text(detail).font(RQFont.meta).foregroundStyle(BFColor.secondaryAdaptive)
            }
        }
    }

    /// Vertical so each step has room: a check when done, a spinner on the one in progress.
    private func steps(active: Int, spinning: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(A4HSession.steps.enumerated()), id: \.offset) { index, label in
                HStack(spacing: 10) {
                    ZStack {
                        if index < active {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(BFColor.primary)
                        } else if index == active && spinning {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "circle").foregroundStyle(BFColor.secondaryAdaptive)
                        }
                    }
                    .frame(width: 20, height: 20)
                    Text(label)
                        .font(index == active && spinning ? RQFont.rowTitle : RQFont.body)
                        .foregroundStyle(index <= active ? Color.primary : BFColor.secondaryAdaptive)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private static func clock(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    private static func ago(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        return total < 5 ? "just now" : "\(total)s ago"
    }

    private func warmText(_ warm: A4HWarm?) -> String {
        switch warm {
        case .warming: return "Warming up, about a minute…"
        case .warm: return "Warm. Your first connection will be fast."
        case .failed: return "The warm-up did not work. You can try again."
        case .unavailable: return ""
        case nil: return "SAP is slow on the very first login (up to a minute). Warm it up before you connect your tools."
        }
    }

    private func actions(_ session: A4HSession) -> some View {
        HStack(spacing: 10) {
            if session.canStart {
                Button("Start session") { Task { await model.start() } }
                    .buttonStyle(.borderedProminent)
                    .tint(BFColor.primary)
            }
            if session.canWarm {
                Button("Warm up SAP") { Task { await model.warm() } }.buttonStyle(.bordered)
            }
            if session.isReady {
                Button("Extend by 1 hour") { Task { await model.extend() } }.buttonStyle(.bordered)
            }
            if session.isActive {
                Button(session.isStarting ? "Cancel" : "End session") { confirmEnd = true }
                    .buttonStyle(.bordered)
            }
        }
        .disabled(model.isBusy)
    }

    private func row(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(RQFont.meta).foregroundStyle(BFColor.secondaryAdaptive)
            Text(value).font(RQFont.body).textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
