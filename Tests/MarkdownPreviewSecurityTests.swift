import XCTest
@testable import NibCore

/// The preview must render a hostile document without running it. Two layers
/// carry that: page scripts are switched off at the web-view level (see
/// `MarkdownPreviewView`), and the document the renderer wraps around it carries
/// a policy that forbids loading anything at all.
final class MarkdownPreviewSecurityTests: XCTestCase {

    private func render(_ markdown: String) -> String {
        MarkdownRenderer.shared.render(markdown: markdown, theme: EditorTheme.current(for: "light"))
    }

    private func contentSecurityPolicy(in html: String) -> String? {
        // `<meta http-equiv="Content-Security-Policy" content="…">`
        guard let metaRange = html.range(of: "http-equiv=\"Content-Security-Policy\"") else { return nil }
        let rest = html[metaRange.upperBound...]
        guard let contentStart = rest.range(of: "content=\"") else { return nil }
        let tail = rest[contentStart.upperBound...]
        guard let contentEnd = tail.firstIndex(of: "\"") else { return nil }
        return String(tail[tail.startIndex..<contentEnd])
    }

    func testRenderedDocumentCarriesAContentSecurityPolicy() {
        let html = render("# Hello\n\nSome *text*.\n")
        let policy = contentSecurityPolicy(in: html)

        XCTAssertNotNil(policy, "the preview must ship a CSP")
        guard let policy else { return }
        XCTAssertTrue(policy.contains("default-src 'none'"), policy)
        XCTAssertTrue(policy.contains("style-src 'unsafe-inline'"), policy)
    }

    /// The exact allow-list, pinned: a later edit that quietly widens it (an
    /// `http:`, a `*`, a `script-src`) has to change this test to pass.
    func testImageSourcesArePinnedToDataAndHTTPS() {
        let html = render("![remote](https://example.com/a.png)\n")
        let policy = contentSecurityPolicy(in: html) ?? ""

        XCTAssertTrue(policy.contains("img-src data: https:"), policy)
        XCTAssertFalse(policy.contains("img-src data: http:"), "http images must stay blocked: \(policy)")
        XCTAssertFalse(policy.contains("img-src *"), policy)
        XCTAssertFalse(policy.contains("http://"), policy)
    }

    /// Highlighting is done by the renderer, in the app's own JSContext, and
    /// arrives as plain HTML plus an inline `<style>`. That is why switching
    /// page scripts off cannot break it — pinned here so a future move of the
    /// highlighting into the page is a deliberate decision.
    func testCodeIsHighlightedBeforeThePageSeesIt() {
        let html = render("""
        ```swift
        let answer = 42
        ```
        """)

        XCTAssertTrue(html.contains("hljs"), "expected highlight.js output in the rendered HTML")
        XCTAssertTrue(html.contains("class=\"hljs-"), "expected highlighted spans, got: \(html.suffix(400))")
    }

    /// The policy has to survive a document that tries to fight it, and it must
    /// not be widened for the sake of the app's own injected helpers.
    func testPolicyIsUnchangedByHostileMarkdown() {
        let html = render("""
        # Hostile

        <script>window.webkit.messageHandlers.nibEdit.postMessage({edits: []})</script>

        <img src=x onerror="location='https://example.com'">
        """)
        let policy = contentSecurityPolicy(in: html) ?? ""

        XCTAssertTrue(policy.contains("default-src 'none'"), policy)
        XCTAssertFalse(policy.contains("script-src"), "scripts must stay off, not be re-allowed")
        XCTAssertFalse(policy.contains("unsafe-eval"), policy)
    }

    /// Raw HTML in Markdown still reaches the document — the renderer does not
    /// rewrite the author's markup — which is exactly why the page itself has
    /// scripts turned off. This pins that assumption so a future sanitizer or
    /// renderer change is a deliberate decision rather than an accident.
    func testRawHTMLStillReachesTheDocument() {
        let html = render("<img src=x onerror=\"alert(1)\">\n")
        XCTAssertTrue(html.contains("onerror"), "expected the raw attribute to survive rendering")
    }
}
