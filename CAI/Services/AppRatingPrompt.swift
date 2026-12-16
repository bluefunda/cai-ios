import StoreKit
import SwiftUI

// MARK: - App Rating Prompt
// Asks for an App Store rating with the system's own prompt, at a good moment: right after an
// answer finished (not stopped, no error), once someone has had a few, has used the app for a few
// days, and hasn't been asked for this version or recently. Apple decides whether the prompt shows
// (at most three times a year), so this only picks when to offer it. Settings → About also has a
// "Rate BlueFunda AI" row that opens the App Store's review page directly.

@MainActor
final class AppRatingPrompt {
    static let shared = AppRatingPrompt()

    /// Finished answers before the first ask.
    static let answersBeforeAsking = 5
    /// Days since the first launch before the first ask.
    static let daysBeforeAsking = 3
    /// Days between asks, across versions.
    static let daysBetweenAsks = 120

    /// The App Store's write-a-review page for BlueFunda AI.
    static let writeReviewURL = URL(string: "https://apps.apple.com/app/id6772776579?action=write-review")!

    private enum Key {
        static let firstLaunch = "app_rating_first_launch"
        static let answers = "app_rating_answers"
        static let askedVersion = "app_rating_asked_version"
        static let askedAt = "app_rating_asked_at"
    }

    private let defaults: UserDefaults
    private let appVersion: String
    private let now: () -> Date

    init(defaults: UserDefaults = .standard,
         appVersion: String = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "",
         now: @escaping () -> Date = Date.init) {
        self.defaults = defaults
        self.appVersion = appVersion
        self.now = now
        if defaults.object(forKey: Key.firstLaunch) == nil {
            defaults.set(now(), forKey: Key.firstLaunch)
        }
    }

    /// An answer finished; true when this is the moment to ask (then it counts as asked).
    func answerFinished() -> Bool {
        let answers = defaults.integer(forKey: Key.answers) + 1
        defaults.set(answers, forKey: Key.answers)
        guard answers >= Self.answersBeforeAsking,
              days(since: Key.firstLaunch) >= Self.daysBeforeAsking,
              defaults.string(forKey: Key.askedVersion) != appVersion,
              defaults.object(forKey: Key.askedAt) == nil || days(since: Key.askedAt) >= Self.daysBetweenAsks
        else { return false }
        defaults.set(appVersion, forKey: Key.askedVersion)
        defaults.set(now(), forKey: Key.askedAt)
        return true
    }

    private func days(since key: String) -> Int {
        guard let date = defaults.object(forKey: key) as? Date else { return 0 }
        return Calendar.current.dateComponents([.day], from: date, to: now()).day ?? 0
    }
}

/// Offers the rating prompt when a streamed answer ends well.
private struct AppRatingPromptModifier: ViewModifier {
    let isStreaming: Bool
    /// The answer that just ended was stopped or failed: not a moment to ask.
    let endedBadly: Bool
    @Environment(\.requestReview) private var requestReview

    func body(content: Content) -> some View {
        content.onChange(of: isStreaming) { wasStreaming, streaming in
            guard wasStreaming, !streaming, !endedBadly, AppRatingPrompt.shared.answerFinished() else { return }
            // A moment to read the answer first.
            Task {
                try? await Task.sleep(for: .seconds(2))
                requestReview()
            }
        }
    }
}

/// Settings' "Rate BlueFunda AI" row: opens the App Store's review page any time (the automatic
/// prompt is AppRatingPrompt). Styled like the category rows above it — accent-coloured icon,
/// primary title, the same chevron — since a Link's label is otherwise drawn all in one colour.
struct RateAppSettingsRow: View {
    var body: some View {
        Link(destination: AppRatingPrompt.writeReviewURL) {
            HStack {
                Label {
                    Text("Rate BlueFunda AI")
                        .foregroundStyle(.primary)
                } icon: {
                    Image(systemName: "star")
                        .foregroundStyle(Color.accentColor)
                }
                #if targetEnvironment(macCatalyst)
                .font(MacSettingsFont.row)
                #endif
                Spacer()
                Image(systemName: "chevron.right")
                    #if targetEnvironment(macCatalyst)
                    .font(MacSettingsFont.caption.weight(.semibold))
                    #else
                    .font(.caption.weight(.semibold))
                    #endif
                    .foregroundColor(.secondary)
            }
            #if targetEnvironment(macCatalyst)
            .padding(.vertical, 4)
            #endif
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .bfPointerHover()
        .accessibilityIdentifier("settings.rateApp")
    }
}

extension View {
    func appRatingPrompt(isStreaming: Bool, endedBadly: Bool) -> some View {
        modifier(AppRatingPromptModifier(isStreaming: isStreaming, endedBadly: endedBadly))
    }
}
