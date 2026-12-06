import XCTest
import Bonsplit
@testable import NibCore

final class MarkdownPreviewManagerTests: XCTestCase {
    private var manager: MarkdownPreviewManager!
    private var theme: EditorTheme!

    override func setUp() {
        super.setUp()
        manager = MarkdownPreviewManager()
        theme = EditorTheme.current(for: "system")
    }

    override func tearDown() {
        manager = nil
        super.tearDown()
    }

    // MARK: - Initial state

    func testInitiallyNoPreviewsActive() {
        let tabID = TabID()
        XCTAssertFalse(manager.isActive(for: tabID))
        XCTAssertNil(manager.html(for: tabID))
    }

    // MARK: - toggle

    func testToggleOnForMarkdownActivatesPreview() {
        let tabID = TabID()
        let result = manager.toggle(
            for: tabID,
            language: "markdown",
            content: "# Hello",
            fileURL: nil,
            theme: theme
        )
        XCTAssertTrue(result)
        XCTAssertTrue(manager.isActive(for: tabID))
        XCTAssertNotNil(manager.html(for: tabID))
    }

    func testToggleOffDeactivatesPreview() {
        let tabID = TabID()
        manager.toggle(for: tabID, language: "markdown", content: "# Hello", fileURL: nil, theme: theme)
        let result = manager.toggle(for: tabID, language: "markdown", content: "# Hello", fileURL: nil, theme: theme)
        XCTAssertFalse(result)
        XCTAssertFalse(manager.isActive(for: tabID))
        XCTAssertNil(manager.html(for: tabID))
    }

    func testToggleOnForNonMarkdownDoesNotActivate() {
        let tabID = TabID()
        let result = manager.toggle(
            for: tabID,
            language: "swift",
            content: "let x = 1",
            fileURL: nil,
            theme: theme
        )
        XCTAssertFalse(result)
        XCTAssertFalse(manager.isActive(for: tabID))
    }

    func testToggleInlinesImageRelativeToDocumentFolder() throws {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("nib-preview-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // 1×1 transparent PNG
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!
        try png.write(to: folder.appendingPathComponent("shot.png"))

        let tabID = TabID()
        manager.toggle(
            for: tabID,
            language: "markdown",
            content: "![shot](./shot.png)",
            fileURL: folder.appendingPathComponent("readme.md"),
            theme: theme
        )

        let html = manager.html(for: tabID) ?? ""
        XCTAssertTrue(html.contains("src=\"data:image/png;base64,"), "local image should be inlined")
        XCTAssertFalse(html.contains("./shot.png"), "relative path should be gone")
    }

    func testToggleLeavesRemoteImageUntouched() {
        let tabID = TabID()
        manager.toggle(
            for: tabID,
            language: "markdown",
            content: "![remote](https://example.com/a.png)",
            fileURL: URL(fileURLWithPath: "/tmp/docs/readme.md"),
            theme: theme
        )
        let html = manager.html(for: tabID) ?? ""
        XCTAssertTrue(html.contains("https://example.com/a.png"))
    }

    // MARK: - removeTab

    func testRemoveTabCleansUpPreviewState() {
        let tabID = TabID()
        manager.toggle(for: tabID, language: "markdown", content: "# Hello", fileURL: nil, theme: theme)
        XCTAssertTrue(manager.isActive(for: tabID))

        manager.removeTab(tabID)
        XCTAssertFalse(manager.isActive(for: tabID))
        XCTAssertNil(manager.html(for: tabID))
    }

    func testRemoveTabForNonPreviewingTabIsNoOp() {
        let tabID = TabID()
        manager.removeTab(tabID)
        XCTAssertFalse(manager.isActive(for: tabID))
    }

    // MARK: - exitIfNotMarkdown

    func testExitIfNotMarkdownRemovesPreview() {
        let tabID = TabID()
        manager.toggle(for: tabID, language: "markdown", content: "# Hello", fileURL: nil, theme: theme)
        let removed = manager.exitIfNotMarkdown(for: tabID, language: "swift")
        XCTAssertTrue(removed)
        XCTAssertFalse(manager.isActive(for: tabID))
        XCTAssertNil(manager.html(for: tabID))
    }

    func testExitIfNotMarkdownKeepsMarkdownPreview() {
        let tabID = TabID()
        manager.toggle(for: tabID, language: "markdown", content: "# Hello", fileURL: nil, theme: theme)
        let removed = manager.exitIfNotMarkdown(for: tabID, language: "markdown")
        XCTAssertFalse(removed)
        XCTAssertTrue(manager.isActive(for: tabID))
    }

    func testExitIfNotMarkdownNoOpForNonPreviewingTab() {
        let tabID = TabID()
        let removed = manager.exitIfNotMarkdown(for: tabID, language: "swift")
        XCTAssertFalse(removed)
    }

    // MARK: - renderAll

    func testRenderAllUpdatesOnlyActivePreviews() {
        let tab1 = TabID()
        let tab2 = TabID()
        manager.toggle(for: tab1, language: "markdown", content: "# Original", fileURL: nil, theme: theme)
        // tab2 is not previewing

        let oldHTML = manager.html(for: tab1)
        manager.renderAll(tabs: [
            (id: tab1, content: "# Updated", fileURL: nil),
            (id: tab2, content: "# Also updated", fileURL: nil),
        ], theme: theme)

        XCTAssertNotEqual(manager.html(for: tab1), oldHTML)
        XCTAssertNil(manager.html(for: tab2))
    }

    // MARK: - Theme changes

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

    /// Switching theme on an unchanged document re-colours the head and keeps
    /// the body, instead of re-rendering the document for a colour change.
    func testRenderAllRethemesUnchangedContent() {
        let tabID = TabID()
        let markdown = "# 一\n\n段落。\n\n- 项\n"
        _ = manager.toggle(for: tabID, language: "markdown", content: markdown, fileURL: nil, theme: .light)
        guard let light = manager.html(for: tabID) else { return XCTFail("no html cached") }

        manager.renderAll(tabs: [(id: tabID, content: markdown, fileURL: nil)], theme: .dark)
        guard let dark = manager.html(for: tabID) else { return XCTFail("no html after retheme") }

        XCTAssertNotEqual(head(light), head(dark), "the palette should have changed")

        let fresh = MarkdownRenderer().render(markdown: markdown, theme: .dark)
        XCTAssertEqual(body(dark), body(fresh), "expected the same document, only re-coloured")
    }

    /// Content that moved since the last render still gets a full render, so the
    /// re-theme shortcut can never serve a stale body.
    func testRenderAllRendersWhenContentChanged() {
        let tabID = TabID()
        _ = manager.toggle(for: tabID, language: "markdown", content: "# 旧\n", fileURL: nil, theme: .light)

        manager.renderAll(tabs: [(id: tabID, content: "# 新内容\n", fileURL: nil)], theme: .dark)
        let html = manager.html(for: tabID) ?? ""
        XCTAssertTrue(html.contains("新内容"), "expected the updated document, got a stale body")
    }
}
