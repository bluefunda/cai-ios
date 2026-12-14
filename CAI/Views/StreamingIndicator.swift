import SwiftUI

/// Shown while the assistant's response is streaming and no real signal
/// (steps/thinking captions) exists yet: the mascot, idling between thinking and
/// curious since no mood is known yet, beside a caption that cycles through a
/// small set of branded phrases, so longer waits (some agentic queries take
/// minutes) don't stare back with the same static line.
///
/// The caption is timed from when the indicator appeared.
struct StreamingIndicator: View {
    private static let words = [
        "Elevating your answer…",
        "Reaching the summit…",
        "Charting the way…",
        "Almost there…",
    ]
    private static let wordIntervalSeconds: Double = 2.5

    /// When this indicator appeared (the reply was sent). Phrases are timed from here, not from
    /// the wall clock, so every reply starts on the first phrase.
    @State private var startedAt = Date()

    /// The phrases play once, in order, then hold on the last ("Almost there…") — looping back
    /// to "Elevating your answer…" read as if the wait had started over.
    private func word(at sinceStart: Double) -> String {
        let index = min(Int(max(0, sinceStart) / Self.wordIntervalSeconds), Self.words.count - 1)
        return Self.words[index]
    }

    var body: some View {
        // The mascot runs its own clock; the caption only needs a tick between phrases.
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let currentWord = word(at: context.date.timeIntervalSince(startedAt))

            HStack(spacing: 10) {
                // No thinking step yet, so no mood: the mascot idles between thinking and curious.
                MascotView(mood: nil, height: LiveRow.mascotHeight)

                Text(currentWord)
                    .font(.caption)
                    .foregroundStyle(BFColor.primary.opacity(0.85))
                    .contentTransition(.opacity)
                    .animation(.easeInOut(duration: 0.4), value: currentWord)
            }
        }
        .padding(.horizontal, BFSpacing._4)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Generating response")
    }
}

/// Three dots pulsing in turn under an answer that is still streaming (see
/// AnswerWithInlineStepsView): the reply isn't finished while the model reads tool results or
/// thinks between parts of its answer. Holds still with Reduce Motion.
struct StillWorkingDots: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let periodSeconds: Double = 1.2

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 4) {
                ForEach(0..<3, id: \.self) { index in
                    Circle()
                        .fill(BFColor.primary)
                        .frame(width: 6, height: 6)
                        .opacity(reduceMotion ? 0.7 : Self.opacity(at: time, index: index))
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Still working")
    }

    /// 0.35 → 1 → 0.35 once per period, each dot a fifth of a period behind the one before.
    static func opacity(at time: Double, index: Int) -> Double {
        let phase = (time / periodSeconds - Double(index) * 0.2).truncatingRemainder(dividingBy: 1)
        let wave = (1 - cos(2 * .pi * (phase < 0 ? phase + 1 : phase))) / 2
        return 0.35 + 0.65 * wave
    }
}

/// Layout shared by the live rows (the thinking card's header, a mid-answer step group).
enum LiveRow {
    /// Between the dots, the text and the timer.
    static let spacing: CGFloat = 8
    /// The dots (3 × 6pt + 2 × 4pt) plus `spacing`: a box under a live row starts under its text.
    static let indent: CGFloat = 26 + spacing
    /// The mascot leading the thinking card's live row, and the indent of the box under it.
    static let mascotHeight: CGFloat = 32
    static let mascotIndent: CGFloat = MascotView.width(forHeight: mascotHeight) + spacing
    /// A step box stops here on a wide window (iPad, Mac) — about 90 characters of its text, so
    /// it reads as a note rather than a banner. Narrower columns use their full width.
    static let boxMaxWidth: CGFloat = 680

    /// "12s", "1m 5s".
    static func elapsedLabel(seconds: Int) -> String {
        let seconds = max(0, seconds)
        return seconds < 60 ? "\(seconds)s" : "\(seconds / 60)m \(seconds % 60)s"
    }
}

/// Seconds since `since`, ticking once a second: how long a live row has been working.
struct LiveTimer: View {
    let since: Date

    var body: some View {
        TimelineView(.periodic(from: since, by: 1)) { context in
            Text(LiveRow.elapsedLabel(seconds: Int(context.date.timeIntervalSince(since))))
                .font(BFFont.bodySmall.monospacedDigit())
                .foregroundStyle(.tertiary)
        }
    }
}
