import SwiftUI

// MARK: - Linkified Text
// Turns http(s) URLs in plain user text (a change request's description, comments) into tappable
// links. Everything else stays exactly as typed: no markdown, line breaks kept. Detection
// is NSDataDetector's, so "(https://x.com/a)." links only https://x.com/a.

enum LinkifiedText {
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    /// The http(s) links in `text`, each with its range in `text`.
    static func links(in text: String) -> [(range: Range<String.Index>, url: URL)] {
        guard let detector else { return [] }
        let matches = detector.matches(in: text, range: NSRange(text.startIndex..., in: text))
        return matches.compactMap { match in
            guard let url = match.url,
                  let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
                  let range = Range(match.range, in: text) else { return nil }
            return (range, url)
        }
    }

    /// `text` as an AttributedString whose http(s) URLs carry a `.link` and `linkColor`.
    static func attributed(_ text: String, linkColor: Color = BFColor.primary) -> AttributedString {
        var result = AttributedString(text)
        for link in links(in: text) {
            guard let lower = AttributedString.Index(link.range.lowerBound, within: result),
                  let upper = AttributedString.Index(link.range.upperBound, within: result) else { continue }
            result[lower..<upper].link = link.url
            result[lower..<upper].foregroundColor = linkColor
        }
        return result
    }
}
