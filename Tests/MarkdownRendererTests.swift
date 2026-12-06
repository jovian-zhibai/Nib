import XCTest
@testable import NibCore

final class MarkdownRendererTests: XCTestCase {
    private static let renderer = MarkdownRenderer()
    private let theme = EditorTheme.dark

    // MARK: - Basic markdown

    func testRenderHeading() {
        let html = Self.renderer.render(markdown: "# Hello", theme: theme)
        XCTAssertTrue(html.contains("<h1"), "Expected <h1> tag in output")
        XCTAssertTrue(html.contains("Hello</h1>"), "Expected heading content in output")
        XCTAssertTrue(html.contains("id=\"h0\""), "Expected sequential heading id in output")
    }

    func testRenderParagraph() {
        let html = Self.renderer.render(markdown: "Some text here.", theme: theme)
        // Top-level blocks carry a `data-src` anchor for scroll sync, so match
        // the opening tag loosely instead of expecting a bare "<p>".
        XCTAssertTrue(html.contains("<p data-src="), "Expected <p> tag in output")
        XCTAssertTrue(html.contains(">Some text here.</p>"), "Expected paragraph content in output")
    }

    func testRenderBold() {
        let html = Self.renderer.render(markdown: "**bold**", theme: theme)
        XCTAssertTrue(html.contains("<strong>bold</strong>"), "Expected <strong> tag in output")
    }

    func testRenderItalic() {
        let html = Self.renderer.render(markdown: "*italic*", theme: theme)
        XCTAssertTrue(html.contains("<em>italic</em>"), "Expected <em> tag in output")
    }

    // MARK: - Code blocks

    func testRenderFencedCodeBlock() {
        let markdown = """
        ```swift
        let x = 42
        ```
        """
        let html = Self.renderer.render(markdown: markdown, theme: theme)
        XCTAssertTrue(html.contains("hljs"), "Expected hljs class in code block output")
        XCTAssertTrue(html.contains("let"), "Expected code content in output")
    }

    func testRenderInlineCode() {
        let html = Self.renderer.render(markdown: "Use `print()` here", theme: theme)
        XCTAssertTrue(html.contains("<code>print()</code>"), "Expected <code> tag for inline code")
    }

    // MARK: - Links

    func testRenderLinks() {
        let html = Self.renderer.render(markdown: "[Example](https://example.com)", theme: theme)
        XCTAssertTrue(html.contains("<a"), "Expected <a> tag in output")
        XCTAssertTrue(html.contains("https://example.com"), "Expected URL in output")
        XCTAssertTrue(html.contains("Example"), "Expected link text in output")
    }

    // MARK: - Empty content

    func testRenderEmptyString() {
        let html = Self.renderer.render(markdown: "", theme: theme)
        XCTAssertTrue(html.contains("<!DOCTYPE html>"), "Expected valid HTML wrapper")
        XCTAssertTrue(html.contains("<body>"), "Expected body tag")
    }

    // MARK: - HTML structure

    func testRenderIncludesThemeColors() {
        let html = Self.renderer.render(markdown: "test", theme: theme)
        // Dark theme background is #25252c
        XCTAssertTrue(html.contains("#25252c"), "Expected dark theme background color")
    }

    func testRenderIncludesSyntaxCSS() {
        let html = Self.renderer.render(markdown: "```swift\nlet x = 1\n```", theme: theme)
        XCTAssertTrue(html.contains(".hljs"), "Expected syntax highlight CSS in output")
    }

    // MARK: - Lists

    func testRenderUnorderedList() {
        let markdown = "- Item one\n- Item two\n- Item three"
        let html = Self.renderer.render(markdown: markdown, theme: theme)
        XCTAssertTrue(html.contains("<ul data-src=") || html.contains("<ul>"), "Expected <ul> tag")
        XCTAssertTrue(html.contains("<li>"), "Expected <li> tags")
    }

    func testRenderOrderedList() {
        let markdown = "1. First\n2. Second\n3. Third"
        let html = Self.renderer.render(markdown: markdown, theme: theme)
        XCTAssertTrue(html.contains("<ol data-src=") || html.contains("<ol>"), "Expected <ol> tag")
    }

    // MARK: - Other elements

    func testRenderBlockquote() {
        let html = Self.renderer.render(markdown: "> A quote", theme: theme)
        XCTAssertTrue(html.contains("<blockquote data-src=") || html.contains("<blockquote>"), "Expected <blockquote> tag")
    }

    func testRenderHorizontalRule() {
        let html = Self.renderer.render(markdown: "---", theme: theme)
        XCTAssertTrue(html.contains("<hr"), "Expected <hr> tag")
    }

    // MARK: - Frontmatter stripping

    func testStripFrontmatter() {
        let result = Self.renderer.stripFrontmatter("---\ntitle: Test\n---\n# Hello")
        XCTAssertEqual(result, "# Hello")
    }

    func testStripFrontmatterPreservesContent() {
        let result = Self.renderer.stripFrontmatter("# No frontmatter here")
        XCTAssertEqual(result, "# No frontmatter here")
    }

    func testStripFrontmatterMultipleFields() {
        let markdown = "---\ntitle: Test\ndate: 2026-01-01\ntags: [swift]\n---\nContent"
        let result = Self.renderer.stripFrontmatter(markdown)
        XCTAssertEqual(result, "Content")
    }

    func testStripFrontmatterOnlyFrontmatter() {
        let result = Self.renderer.stripFrontmatter("---\ntitle: Test\n---")
        XCTAssertEqual(result, "")
    }

    func testStripFrontmatterNotAtStart() {
        let markdown = "Some text\n---\ntitle: Test\n---\n"
        let result = Self.renderer.stripFrontmatter(markdown)
        XCTAssertEqual(result, markdown, "Should not strip frontmatter that doesn't start at beginning")
    }

    // MARK: - Highlight markers

    func testRenderHighlightMarker() {
        let html = Self.renderer.render(markdown: "This is ==highlighted== text", theme: theme)
        XCTAssertTrue(html.contains("<mark>highlighted</mark>"), "Expected <mark> tag for ==highlighted== syntax")
    }

    func testRenderHighlightMarkerMultiple() {
        let html = Self.renderer.render(markdown: "==one== and ==two==", theme: theme)
        XCTAssertTrue(html.contains("<mark>one</mark>"), "Expected first <mark> tag")
        XCTAssertTrue(html.contains("<mark>two</mark>"), "Expected second <mark> tag")
    }

    func testRenderHighlightMarkerWithInlineFormatting() {
        let html = Self.renderer.render(markdown: "==**bold** inside==", theme: theme)
        XCTAssertTrue(html.contains("<mark>"), "Expected <mark> tag")
        XCTAssertTrue(html.contains("<strong>bold</strong>"), "Expected nested bold inside highlight")
    }

    func testRenderHighlightMarkerNotTriggeredBySingleEquals() {
        let html = Self.renderer.render(markdown: "a = b and c = d", theme: theme)
        XCTAssertFalse(html.contains("<mark>"), "Single equals should not trigger highlight")
    }

    func testRenderHighlightCSS() {
        let html = Self.renderer.render(markdown: "==test==", theme: theme)
        XCTAssertTrue(html.contains("mark {"), "Expected mark CSS in output")
    }

    func testRenderFrontmatterDocument() {
        let markdown = "---\ntitle: My Post\ndate: 2026-01-01\n---\n# Hello world"
        let html = Self.renderer.render(markdown: markdown, theme: theme)
        XCTAssertTrue(html.contains("Hello world</h1>"), "Expected content after frontmatter")
        XCTAssertFalse(html.contains("title: My Post"), "Frontmatter should be stripped from output")
    }

    // MARK: - Theme swapping

    private func head(_ html: String) -> String {
        guard let bodyStart = html.range(of: "<body>") else { return html }
        return String(html[html.startIndex..<bodyStart.lowerBound])
    }

    private func body(_ html: String) -> String {
        guard let bodyStart = html.range(of: "<body>"),
              let bodyEnd = html.range(of: "</body>", options: .backwards)
        else { return "" }
        return String(html[bodyStart.upperBound..<bodyEnd.lowerBound])
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A theme switch must not re-render the document: the body carries no
    /// colour, so swapping the head is enough. This is what keeps an appearance
    /// change off the main thread — a full render was 2.8 s on a 156 KB file.
    func testRethemeKeepsTheBodyAndSwapsTheHead() {
        let markdown = """
        # 标题

        - 一
        - [ ] 待办

        ```swift
        let a = 1
        ```
        """
        let light = Self.renderer.render(markdown: markdown, theme: .light)
        let dark = Self.renderer.render(markdown: markdown, theme: .dark)

        guard let rethemed = Self.renderer.retheme(light, theme: .dark) else {
            return XCTFail("expected a document to re-theme")
        }

        XCTAssertEqual(body(rethemed), body(dark), "the body must be identical to a fresh render")
        XCTAssertEqual(head(rethemed), head(dark), "the head must be the target theme's head")
        XCTAssertNotEqual(head(rethemed), head(light), "the head must actually change")
    }

    func testRethemeRejectsSomethingThatIsNotADocument() {
        XCTAssertNil(Self.renderer.retheme("<p>bare fragment</p>", theme: .dark))
        XCTAssertNil(Self.renderer.retheme("", theme: .dark))
    }

    /// One lex feeds both the HTML and the anchors now; this pins that the
    /// offsets the preview stamps and the offsets `sourceOffsets` reports still
    /// agree, including with front matter in front of the document.
    func testRenderedAnchorsAgreeWithSourceOffsets() {
        let markdown = "---\ntitle: T\n---\n# 一\n\n段落。\n\n- 项\n- 项\n\n## 二\n\n收尾。\n"
        let html = Self.renderer.render(markdown: markdown, theme: theme)
        let stamped = Self.offsets(in: html)
        XCTAssertFalse(stamped.isEmpty, "expected data-src offsets on blocks")
        XCTAssertEqual(Array(Self.renderer.sourceOffsets(markdown: markdown).prefix(stamped.count)), stamped)
    }

    private static func offsets(in html: String) -> [Int] {
        let regex = try! NSRegularExpression(pattern: "data-src=\"(-?[0-9]+)\"")
        let ns = html as NSString
        return regex.matches(in: html, range: NSRange(location: 0, length: ns.length))
            .compactMap { Int(ns.substring(with: $0.range(at: 1))) }
    }
}
