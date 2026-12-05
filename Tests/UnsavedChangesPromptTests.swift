import XCTest
import AppKit
@testable import NibCore

/// The two prompts that stand between a user and lost work. The modal itself
/// cannot run in a test, but the wording, the button order and the response
/// mapping can — and a wrong mapping is how work gets discarded by accident.
final class UnsavedChangesPromptTests: XCTestCase {

    // MARK: - Closing a tab

    func testClosePromptNamesTheFile() {
        let content = UnsavedChangesPrompt.closeTab(named: "notes.md")
        XCTAssertTrue(content.message.contains("notes.md"), content.message)
    }

    func testClosePromptOffersSaveDiscardCancel() {
        let content = UnsavedChangesPrompt.closeTab(named: "notes.md")
        XCTAssertEqual(content.buttons.count, 3)
        XCTAssertEqual(Set(content.buttons).count, 3, "the three buttons must be distinct")
    }

    func testClosePromptHasNoUnsubstitutedPlaceholder() {
        // A `%@` or `%lld` leaking into the dialog is a user-visible bug.
        let content = UnsavedChangesPrompt.closeTab(named: "notes.md")
        for text in [content.title, content.message] + content.buttons {
            XCTAssertFalse(text.contains("%@"), text)
            XCTAssertFalse(text.contains("%lld"), text)
        }
    }

    // MARK: - Quitting

    func testQuitPromptListsEveryFileUpToFive() {
        let content = UnsavedChangesPrompt.quit(names: ["a.md", "b.md"])
        XCTAssertTrue(content.message.contains("a.md"))
        XCTAssertTrue(content.message.contains("b.md"))
    }

    func testQuitPromptSummarisesTheRest() {
        let names = (1...7).map { "file\($0).md" }
        let content = UnsavedChangesPrompt.quit(names: names)
        XCTAssertTrue(content.message.contains("file1.md"))
        XCTAssertFalse(content.message.contains("file6.md"), "only the first five are spelled out")
        XCTAssertTrue(content.message.contains("7"), "the total is still visible")
    }

    func testQuitPromptOffersSaveDiscardCancel() {
        let content = UnsavedChangesPrompt.quit(names: ["a.md"])
        XCTAssertEqual(content.buttons.count, 3)
        XCTAssertEqual(Set(content.buttons).count, 3)
    }

    // MARK: - Response mapping

    func testFirstButtonSaves() {
        XCTAssertEqual(UnsavedChangesPrompt.choice(for: .alertFirstButtonReturn), .save)
    }

    func testSecondButtonDiscards() {
        XCTAssertEqual(UnsavedChangesPrompt.choice(for: .alertSecondButtonReturn), .discard)
    }

    func testThirdButtonCancels() {
        XCTAssertEqual(UnsavedChangesPrompt.choice(for: .alertThirdButtonReturn), .cancel)
    }

    func testUnknownResponseCancelsRatherThanDiscarding() {
        // Escape, window close, anything unexpected: keep the work.
        XCTAssertEqual(UnsavedChangesPrompt.choice(for: .abort), .cancel)
        XCTAssertEqual(UnsavedChangesPrompt.choice(for: .OK), .cancel)
    }
}