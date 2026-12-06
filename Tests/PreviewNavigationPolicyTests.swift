import XCTest
@testable import NibCore

/// The preview renders untrusted Markdown, so every navigation it can produce
/// has to be classified before it reaches the system. These are the rules the
/// web view consults; they are pure so the whole table can be checked without
/// launching a browser.
final class PreviewNavigationPolicyTests: XCTestCase {

    private func action(_ url: String?, _ kind: PreviewNavigationKind) -> PreviewNavigationAction {
        PreviewNavigationPolicy.action(for: url.map { URL(string: $0)! }, kind: kind)
    }

    // MARK: - The document itself

    func testInitialLoadWithoutURLIsAllowed() {
        XCTAssertEqual(PreviewNavigationPolicy.action(for: nil, kind: .initialLoad), .allowInPage)
    }

    func testAboutBlankIsAllowed() {
        XCTAssertEqual(action("about:blank", .initialLoad), .allowInPage)
    }

    /// A fragment resolves against about:blank in a page loaded with no base
    /// URL; clicking a table-of-contents entry has to scroll, not open a window.
    func testInPageAnchorIsAllowed() {
        XCTAssertEqual(action("about:blank#h3", .linkClick), .allowInPage)
        XCTAssertEqual(action("#h3", .linkClick), .allowInPage)
    }

    // MARK: - Links that may reach the system

    func testWebAndMailLinksOpenExternally() {
        for raw in ["https://example.com/page", "http://example.com", "mailto:someone@example.com"] {
            guard case .openExternally(let url) = action(raw, .linkClick) else {
                return XCTFail("\(raw) should open externally")
            }
            XCTAssertEqual(url.absoluteString, raw)
        }
    }

    // MARK: - Everything else is cancelled

    func testFileURLIsBlocked() {
        XCTAssertEqual(action("file:///Applications/Calculator.app", .linkClick), .block)
    }

    func testJavaScriptURLIsBlocked() {
        XCTAssertEqual(action("javascript:alert(1)", .linkClick), .block)
    }

    func testCustomSchemesAreBlocked() {
        for raw in ["nibtest://leak", "slack://open", "ssh://host", "tel:+10000000000", "data:text/html,<script>"] {
            XCTAssertEqual(action(raw, .linkClick), .block, "\(raw) must not leave the app")
        }
    }

    /// A meta refresh or a scripted navigation is not a click the reader made,
    /// so it may not open anything even with an otherwise-fine scheme.
    func testProgrammaticNavigationIsBlocked() {
        XCTAssertEqual(action("https://example.com", .other), .block)
        XCTAssertEqual(action("https://example.com", .initialLoad), .block)
        XCTAssertEqual(action("mailto:someone@example.com", .other), .block)
    }

    func testClickWithNoURLIsBlocked() {
        XCTAssertEqual(PreviewNavigationPolicy.action(for: nil, kind: .linkClick), .block)
    }

    func testExternalSchemeAllowListIsExactlyWhatsAdvertised() {
        XCTAssertEqual(PreviewNavigationPolicy.externalSchemes, ["http", "https", "mailto"])
    }
}
