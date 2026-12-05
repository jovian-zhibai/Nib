import XCTest
@testable import NibCore

final class UpdateCheckerTests: XCTestCase {

    func testNewerPatchWins() {
        XCTAssertTrue(UpdateChecker.isNewer("1.0.1", than: "1.0.0"))
    }

    func testOlderVersionLoses() {
        XCTAssertFalse(UpdateChecker.isNewer("1.0.0", than: "1.0.1"))
    }

    func testEqualVersionIsNotNewer() {
        XCTAssertFalse(UpdateChecker.isNewer("1.0.0", than: "1.0.0"))
    }

    func testMinorBeatsPatch() {
        XCTAssertTrue(UpdateChecker.isNewer("1.10.0", than: "1.9.9"))
    }

    func testMissingComponentsCountAsZero() {
        XCTAssertTrue(UpdateChecker.isNewer("1.1", than: "1.0.9"))
        XCTAssertFalse(UpdateChecker.isNewer("1.0", than: "1.0.0"))
    }

    func testSuffixDoesNotBreakComparison() {
        XCTAssertFalse(UpdateChecker.isNewer("1.0.0-beta", than: "1.0.0"))
        XCTAssertTrue(UpdateChecker.isNewer("1.1.0-beta", than: "1.0.0"))
    }

    func testGarbageDoesNotLookNewer() {
        XCTAssertFalse(UpdateChecker.isNewer("", than: "1.0.0"))
        XCTAssertFalse(UpdateChecker.isNewer("abc", than: "1.0.0"))
    }
}

/// Counting is linear, and it used to run inside `body` on every keystroke.
final class StatusCountsPerformanceTests: XCTestCase {

    func testCountingALargeDocumentIsBounded() {
        let line = "这是一段用来测试性能的中文文字，mixed with english words and `code`.\n"
        let text = String(repeating: line, count: 12_000) // ~1 MB
        XCTAssertGreaterThan(text.utf8.count, 900_000)

        let start = Date()
        let counts = TabStats.counts(of: text)
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertGreaterThan(counts.words, 0)
        // Each repetition ends with a newline, so the buffer has one trailing
        // empty line: 12 000 content lines plus that one.
        XCTAssertEqual(counts.lines, 12_001)
        // Generous bound: the point is to catch a pathological regression, and
        // the UI now debounces this off the keystroke path regardless.
        XCTAssertLessThan(elapsed, 1.0, "counting a 1 MB document took \(elapsed)s")
    }

    func testCountsMatchTheIndividualHelpers() {
        let text = "abc 中文\n第二行"
        let counts = TabStats.counts(of: text)
        XCTAssertEqual(counts.words, TabStats.displayWordCount(text))
        XCTAssertEqual(counts.chars, text.count)
        XCTAssertEqual(counts.lines, 2)
    }
}
