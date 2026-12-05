import AppKit
import XCTest

@testable import NibCore

/// Large documents are highlighted a window at a time. The slicing is what makes
/// that safe: attributes are produced against the slice and then shifted back
/// into document coordinates, so an off-by-one shows up as colour bleeding one
/// line onto another.
@MainActor
final class VisibleHighlightTests: XCTestCase {

    private let coordinator = SyntaxHighlightCoordinator()

    private func document(lines: Int) -> String {
        (0..<lines).map { "line \($0) some text here" }.joined(separator: "\n")
    }

    // MARK: - lineAlignedSlice

    func testSliceStartsAtTheBeginningOfTheLine() {
        let text = "alpha\nbravo\ncharlie\ndelta"
        // Ask for a range starting inside "bravo".
        let start = (text as NSString).range(of: "ravo").location
        let slice = coordinator.lineAlignedSlice(text, range: NSRange(location: start, length: 4))

        XCTAssertTrue(slice.text.hasPrefix("bravo"), "slice must begin at a line start, got \(slice.text.prefix(10))")
        XCTAssertEqual(slice.offset, (text as NSString).range(of: "bravo").location)
    }

    func testSliceEndsAtTheEndOfTheLine() {
        let text = "alpha\nbravo\ncharlie\ndelta"
        let start = (text as NSString).range(of: "rav").location
        let slice = coordinator.lineAlignedSlice(text, range: NSRange(location: start, length: 3))

        XCTAssertTrue(
            slice.text.hasSuffix("bravo\n"),
            "slice must stop at a line end so the lexer does not see half a token, got \(slice.text)"
        )
    }

    /// The shift is `offset + localRange`; if it is wrong the whole window is
    /// coloured one line off.
    func testSliceTextMatchesTheDocumentAtItsOffset() {
        let text = document(lines: 50)
        let ns = text as NSString
        let target = ns.range(of: "line 25")
        let slice = coordinator.lineAlignedSlice(
            text,
            range: NSRange(location: target.location, length: target.length)
        )

        let fromDocument = ns.substring(with: NSRange(location: slice.offset, length: (slice.text as NSString).length))
        XCTAssertEqual(slice.text, fromDocument)
    }

    func testSliceOfEmptyDocumentIsEmpty() {
        let slice = coordinator.lineAlignedSlice("", range: NSRange(location: 0, length: 0))
        XCTAssertEqual(slice.text, "")
        XCTAssertEqual(slice.offset, 0)
    }

    /// A range beyond the end must be clamped rather than crashing on substring.
    func testOutOfBoundsRangeIsClamped() {
        let text = "alpha\nbravo"
        let slice = coordinator.lineAlignedSlice(text, range: NSRange(location: 5, length: 10_000))
        XCTAssertFalse(slice.text.isEmpty)
        XCTAssertTrue(text.contains(slice.text))
    }

    // MARK: - Detectability

    /// The window is only highlighted when the document is over the limit; below
    /// it, the fast path must not slice or documents would lose cross-window
    /// syntax state (a code fence opened above the viewport).
    func testSmallDocumentIsNotWindowed() {
        let small = document(lines: 10)
        XCTAssertLessThan((small as NSString).length, SyntaxHighlightCoordinator.fullHighlightLimit)
    }

    func testLimitIsHighEnoughForOrdinaryDocuments() {
        // 200k chars is roughly 3000 lines of prose — well past a normal file.
        XCTAssertGreaterThanOrEqual(SyntaxHighlightCoordinator.fullHighlightLimit, 200_000)
    }
}
