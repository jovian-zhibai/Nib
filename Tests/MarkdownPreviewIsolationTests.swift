import XCTest
import WebKit
@testable import NibCore

/// End-to-end check of the two layers that keep a hostile document inert, run
/// against the real WebKit the app uses.
///
/// The renderer test proves the CSP is emitted; this proves WebKit honours it
/// together with `allowsContentJavaScript = false`, and — just as important —
/// that the app's own injection still runs with page scripts switched off. The
/// control case is deliberate: without it a green run could just mean the
/// harness never executed anything.
@MainActor
final class MarkdownPreviewIsolationTests: XCTestCase {

    private final class LoadWatcher: NSObject, WKNavigationDelegate {
        var onFinish: (() -> Void)?
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            onFinish?()
        }
    }

    private struct Page {
        let webView: WKWebView
        let watcher: LoadWatcher
        let window: NSWindow
    }

    private static let probe = "window.__probeInjected = true;"

    private func load(_ html: String, contentJavaScript: Bool) -> Page {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = contentJavaScript
        config.userContentController.addUserScript(
            WKUserScript(source: Self.probe, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
        )

        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 600, height: 400), configuration: config)
        let watcher = LoadWatcher()
        webView.navigationDelegate = watcher

        // A web view that is not in a window is not guaranteed to load, so it
        // gets one that is off-screen rather than never shown.
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = webView

        let loaded = expectation(description: "page loaded")
        watcher.onFinish = { loaded.fulfill() }
        webView.loadHTMLString(html, baseURL: nil)
        wait(for: [loaded], timeout: 20)

        return Page(webView: webView, watcher: watcher, window: window)
    }

    private func evaluate(_ page: Page, _ script: String) -> Any? {
        let done = expectation(description: script)
        var value: Any?
        page.webView.evaluateJavaScript(script) { result, _ in
            value = result
            done.fulfill()
        }
        wait(for: [done], timeout: 20)
        return value
    }

    private func render(_ markdown: String) -> String {
        MarkdownRenderer.shared.render(markdown: markdown, theme: EditorTheme.current(for: "light"))
    }

    private func hostileDocument() -> String {
        render("""
        # 预览安全验证

        <script>document.body.innerHTML = 'SCRIPT-RAN';</script>

        <img src=x onerror="document.body.innerHTML='ONERROR-RAN'">

        - [ ] 待办一项
        """)
    }

    func testPageScriptsAndInlineHandlersDoNotRun() {
        let page = load(hostileDocument(), contentJavaScript: false)

        let body = evaluate(page, "document.body.innerHTML") as? String ?? ""
        XCTAssertFalse(body.contains("SCRIPT-RAN"), "the document's own <script> executed")
        XCTAssertFalse(body.contains("ONERROR-RAN"), "an inline handler executed")
        XCTAssertTrue(body.contains("待办一项"), "the document itself should still be there")
    }

    /// The app's helpers are app-provided, so they must survive page scripts
    /// being off — the preview's editing and scroll sync depend on it.
    func testAppInjectionStillRunsWithPageScriptsOff() {
        let page = load(hostileDocument(), contentJavaScript: false)

        XCTAssertEqual(evaluate(page, "window.__probeInjected") as? Bool, true)
        XCTAssertEqual(evaluate(page, "1 + 1") as? Int, 2)
    }

    func testTheContentSecurityPolicyReachesTheDOM() {
        let page = load(hostileDocument(), contentJavaScript: false)

        let policy = evaluate(
            page,
            "var m = document.querySelector('meta[http-equiv=\"Content-Security-Policy\"]'); m ? m.getAttribute('content') : ''"
        ) as? String ?? ""
        XCTAssertTrue(policy.contains("default-src 'none'"), policy)
        XCTAssertFalse(policy.contains("script-src"), policy)
    }

    /// Control: with page scripts left on, the very same document rewrites
    /// itself. If this ever stops failing this way, the test above proves nothing.
    func testTheHarnessReallyDetectsScriptExecution() {
        let page = load(hostileDocument(), contentJavaScript: true)

        let body = evaluate(page, "document.body.innerHTML") as? String ?? ""
        XCTAssertTrue(
            body.contains("SCRIPT-RAN") || body.contains("ONERROR-RAN"),
            "expected the control page to have been rewritten, got: \(body.prefix(120))"
        )
    }

    // MARK: - Preview features that must keep working

    /// Highlighting happens in the app's JSContext at render time and arrives as
    /// spans plus an inline stylesheet, so the page needs no script to show it.
    /// Checked in the DOM, and by computed colour: if the CSP blocked the inline
    /// style the spans would be there but colourless.
    func testSyntaxHighlightingSurvivesWithPageScriptsOff() {
        let page = load(render("""
        ```swift
        let answer = 42
        ```
        """), contentJavaScript: false)

        let spans = evaluate(page, "document.querySelectorAll('[class^=hljs-]').length") as? Int ?? 0
        XCTAssertGreaterThan(spans, 0, "no highlighted spans reached the page")

        let spanColor = evaluate(page, "getComputedStyle(document.querySelector('[class^=hljs-]')).color") as? String ?? ""
        let bodyColor = evaluate(page, "getComputedStyle(document.body).color") as? String ?? ""
        XCTAssertFalse(spanColor.isEmpty)
        XCTAssertNotEqual(spanColor, bodyColor, "highlighted text has no colour of its own; the inline theme CSS did not apply")
    }

    /// The outline panel jumps by resolving a heading id and calling
    /// `scrollIntoView` from the app — the same snippet the scroller injects.
    func testOutlineJumpStillScrollsThePreview() {
        let paragraphs = String(repeating: "段落，用于把页面撑到可以滚动。\n\n", count: 40)
        let page = load(render("# 顶部\n\n\(paragraphs)## 目标小节\n\n尾部。\n"), contentJavaScript: false)

        let headingIDs = evaluate(
            page,
            "Array.prototype.map.call(document.querySelectorAll('h1,h2'), function(e){return e.id}).join(',')"
        ) as? String ?? ""
        XCTAssertFalse(headingIDs.isEmpty, "headings should carry ids for the outline to target")

        let script = """
        (function(){
          var e = document.getElementById('h1');
          if (!e) return -1;
          e.scrollIntoView({ behavior: 'auto', block: 'start' });
          return window.scrollY;
        })();
        """
        let scrollY = evaluate(page, script) as? Int ?? -1
        XCTAssertGreaterThan(scrollY, 0, "scrollIntoView had no effect (ids: \(headingIDs))")
    }

    /// Checkboxes are rendered from the source and deliberately inert: marked
    /// emits them `disabled`, so a click in the preview cannot diverge from the
    /// document. Toggling lives in the editor. Pinned so a renderer change that
    /// makes them clickable is a decision, not a surprise.
    func testCheckboxesRenderFromTheSourceAndStayInert() {
        let page = load(render("""
        - [ ] 待办一项
        - [x] 已完成一项
        """), contentJavaScript: false)

        let count = evaluate(page, "document.querySelectorAll('input[type=checkbox]').length") as? Int ?? 0
        XCTAssertEqual(count, 2)

        let checkedStates = evaluate(
            page,
            "Array.prototype.map.call(document.querySelectorAll('input[type=checkbox]'), function(e){return e.checked}).join(',')"
        ) as? String ?? ""
        XCTAssertEqual(checkedStates, "false,true")

        let allDisabled = evaluate(
            page,
            "Array.prototype.every.call(document.querySelectorAll('input[type=checkbox]'), function(e){return e.disabled})"
        ) as? Bool ?? false
        XCTAssertTrue(allDisabled, "a clickable preview checkbox could diverge from the source")
    }
}