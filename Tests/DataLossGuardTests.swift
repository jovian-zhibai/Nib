import XCTest
@testable import NibCore

/// The decisions that stand between a user and lost work. The alerts themselves
/// are modal and cannot be driven from a test, but the predicate behind each one
/// can — and that is where the bug would live.
final class DataLossGuardTests: XCTestCase {

    private func tab(name: String = "doc.md",
                     content: String = "text",
                     fileURL: URL? = URL(fileURLWithPath: "/tmp/doc.md"),
                     isDirty: Bool = true) -> TabData {
        TabData(name: name, content: content, fileURL: fileURL, isDirty: isDirty)
    }

    // MARK: - Closing a tab

    func testCleanTabClosesWithoutAsking() {
        XCTAssertFalse(EditorCoordinator.needsCloseConfirmation(tab(isDirty: false)))
    }

    func testDirtyFileTabAsksBeforeClosing() {
        XCTAssertTrue(EditorCoordinator.needsCloseConfirmation(tab(isDirty: true)))
    }

    func testEmptyScratchTabClosesWithoutAsking() {
        // An untouched new tab is technically dirty but has nothing in it.
        let scratch = tab(content: "", fileURL: nil, isDirty: true)
        XCTAssertFalse(EditorCoordinator.needsCloseConfirmation(scratch))
    }

    func testScratchTabWithTextAsksBeforeClosing() {
        let scratch = tab(content: "something typed", fileURL: nil, isDirty: true)
        XCTAssertTrue(EditorCoordinator.needsCloseConfirmation(scratch))
    }

    // MARK: - Quitting

    func testQuitIgnoresCleanTabs() {
        let tabs = [tab(name: "a.md", isDirty: false), tab(name: "b.md", isDirty: false)]
        XCTAssertTrue(AppDelegate.tabsNeedingSaveAtQuit(tabs).isEmpty)
    }

    func testQuitAsksAboutDirtyFiles() {
        let tabs = [tab(name: "a.md", isDirty: true), tab(name: "b.md", isDirty: false)]
        XCTAssertEqual(AppDelegate.tabsNeedingSaveAtQuit(tabs).map(\.name), ["a.md"])
    }

    func testQuitIgnoresScratchTabsBecauseThereIsNowhereToWriteThem() {
        let scratch = tab(name: "Untitled", content: "typed", fileURL: nil, isDirty: true)
        XCTAssertTrue(AppDelegate.tabsNeedingSaveAtQuit([scratch]).isEmpty)
    }

    func testQuitReportsEveryDirtyFile() {
        let tabs = [
            tab(name: "a.md", isDirty: true),
            tab(name: "b.md", isDirty: true),
            tab(name: "c.md", isDirty: false)
        ]
        XCTAssertEqual(AppDelegate.tabsNeedingSaveAtQuit(tabs).map(\.name), ["a.md", "b.md"])
    }
}
