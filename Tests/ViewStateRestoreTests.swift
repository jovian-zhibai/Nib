import XCTest
@testable import NibCore

/// A restored session should come back looking like the window that was quit:
/// same previews open, same source panes folded. These pin the selection rule
/// so a stale or renamed tab cannot resurrect a pane it no longer has.
final class ViewStateRestoreTests: XCTestCase {
    private let markdownTab = UUID()
    private let plainTab = UUID()
    private let renamedTab = UUID()

    private var tabs: [(id: UUID, language: String?)] {
        [
            (id: markdownTab, language: "markdown"),
            (id: plainTab, language: "swift"),
            (id: renamedTab, language: nil)
        ]
    }

    func testNothingRestoredWhenNothingWasPersisted() {
        let panes = EditorCoordinator.restorablePanes(
            tabs: tabs,
            previewing: [],
            collapsed: []
        )
        XCTAssertTrue(panes.isEmpty)
    }

    func testMarkdownTabComesBackWithItsPreview() {
        let panes = EditorCoordinator.restorablePanes(
            tabs: tabs,
            previewing: [markdownTab.uuidString],
            collapsed: []
        )
        XCTAssertEqual(panes, [.init(tabID: markdownTab, collapsedSource: false)])
    }

    func testNonMarkdownTabDoesNotGetAPreview() {
        let panes = EditorCoordinator.restorablePanes(
            tabs: tabs,
            previewing: [plainTab.uuidString, renamedTab.uuidString],
            collapsed: []
        )
        XCTAssertTrue(panes.isEmpty)
    }

    func testFoldedSourcePaneIsRestoredAlongsideThePreview() {
        let panes = EditorCoordinator.restorablePanes(
            tabs: tabs,
            previewing: [markdownTab.uuidString],
            collapsed: [markdownTab.uuidString]
        )
        XCTAssertEqual(panes, [.init(tabID: markdownTab, collapsedSource: true)])
    }

    /// A tab closed since the last quit leaves an orphaned identifier behind.
    /// It must be skipped, and it must not drag in a preview for a live tab.
    func testIdentifierOfAClosedTabIsIgnored() {
        let closed = UUID().uuidString
        let panes = EditorCoordinator.restorablePanes(
            tabs: tabs,
            previewing: [closed],
            collapsed: [closed]
        )
        XCTAssertTrue(panes.isEmpty)
    }

    /// Fold state saved for a tab that is no longer Markdown is dropped with
    /// the preview — a folded source pane with no preview would hide the only
    /// pane the document has.
    func testFoldStateWithoutAPreviewIsDropped() {
        let panes = EditorCoordinator.restorablePanes(
            tabs: tabs,
            previewing: [],
            collapsed: [markdownTab.uuidString]
        )
        XCTAssertTrue(panes.isEmpty)
    }

    func testOrderFollowsTheTabList() {
        let second = UUID()
        let panes = EditorCoordinator.restorablePanes(
            tabs: tabs + [(id: second, language: "markdown")],
            previewing: [second.uuidString, markdownTab.uuidString],
            collapsed: []
        )
        XCTAssertEqual(panes.map(\.tabID), [markdownTab, second])
    }
}
