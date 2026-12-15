import XCTest
@testable import CAI

final class LinkifiedTextTests: XCTestCase {
    private func linkedRuns(_ text: String) -> [(text: String, url: URL)] {
        let attributed = LinkifiedText.attributed(text)
        return attributed.runs.compactMap { run in
            guard let url = run.link else { return nil }
            return (String(attributed[run.range].characters), url)
        }
    }

    func testURLInMiddleIsLinkedAndTextUnchanged() {
        let text = "See https://example.com/docs for details"
        let runs = linkedRuns(text)
        XCTAssertEqual(runs.count, 1)
        XCTAssertEqual(runs.first?.text, "https://example.com/docs")
        XCTAssertEqual(runs.first?.url, URL(string: "https://example.com/docs"))
        XCTAssertEqual(String(LinkifiedText.attributed(text).characters), text)
    }

    func testMultipleURLs() {
        let text = "Spec: http://a.com/x\nPR: https://github.com/org/repo/pull/12"
        let runs = linkedRuns(text)
        XCTAssertEqual(runs.map(\.text), ["http://a.com/x", "https://github.com/org/repo/pull/12"])
        XCTAssertEqual(String(LinkifiedText.attributed(text).characters), text)
    }

    func testTrailingPunctuationAndParenthesisNotLinked() {
        let text = "Details (https://x.com/a). Also https://y.com/b, done."
        let runs = linkedRuns(text)
        XCTAssertEqual(runs.map(\.text), ["https://x.com/a", "https://y.com/b"])
        XCTAssertEqual(runs.map(\.url), [URL(string: "https://x.com/a"), URL(string: "https://y.com/b")])
    }

    func testNoURLLeavesPlainTextWithoutMarkdown() {
        let text = "No links here, just *stars* and [brackets](x)\nsecond line"
        XCTAssertTrue(linkedRuns(text).isEmpty)
        XCTAssertEqual(String(LinkifiedText.attributed(text).characters), text)
    }

    func testNonHTTPLinksIgnored() {
        XCTAssertTrue(LinkifiedText.links(in: "Mail me at someone@example.com").isEmpty)
    }

    func testCommentLinkFromHTMLIsLinked() throws {
        let json = Data("""
        {"comments": [{"comment": "<p>Design: <a href=\\"https://x.com/d\\">https://x.com/d</a>.</p>",
                       "user": {"name": "Ann"}}]}
        """.utf8)
        struct Wrapper: Decodable { let comments: [RQComment] }
        let comment = try RequestsAPIClient.makeDecoder().decode(Wrapper.self, from: json).comments[0]

        let runs = linkedRuns(comment.plainTextBody)
        XCTAssertEqual(runs.map(\.text), ["https://x.com/d"])
        XCTAssertEqual(runs.first?.url, URL(string: "https://x.com/d"))
    }
}
