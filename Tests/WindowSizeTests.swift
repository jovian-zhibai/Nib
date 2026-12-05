import AppKit
import XCTest

@testable import NibCore

/// The editor window used to open at a fixed 500×600, sized for the era when it
/// was a single text view in the menu bar. These lock the replacement in so it
/// cannot quietly regress to something the outline cannot fit inside.
@MainActor
final class WindowSizeTests: XCTestCase {

    func testSizeGrowsWithTheDisplay() {
        let small = AppDelegate.sizeForVisibleFrame(NSSize(width: 1280, height: 800))
        let large = AppDelegate.sizeForVisibleFrame(NSSize(width: 1920, height: 1080))
        XCTAssertLessThan(small.width, large.width)
        XCTAssertLessThan(small.height, large.height)
    }

    func testSizeIsClampedOnHugeDisplays() {
        let huge = AppDelegate.sizeForVisibleFrame(NSSize(width: 6016, height: 3384))
        XCTAssertLessThanOrEqual(huge.width, 1320)
        XCTAssertLessThanOrEqual(huge.height, 940)
    }

    func testSizeKeepsUsableFloor() {
        let tiny = AppDelegate.sizeForVisibleFrame(NSSize(width: 800, height: 600))
        XCTAssertGreaterThanOrEqual(tiny.width, 880)
        XCTAssertGreaterThanOrEqual(tiny.height, 600)
    }

    /// The default has to clear the minimum, or the window would be born
    /// below its own floor and get resized by AppKit on first layout.
    func testDefaultNeverSitsBelowTheMinimum() {
        let sizes: [NSSize?] = [
            NSSize(width: 1280, height: 800),
            NSSize(width: 2560, height: 1440),
            NSSize(width: 800, height: 600),
            nil,
        ]
        let floor = AppDelegate.minimumEditorSize()
        for size in sizes {
            let resolved = AppDelegate.sizeForVisibleFrame(size)
            XCTAssertGreaterThanOrEqual(resolved.width, floor.width)
            XCTAssertGreaterThanOrEqual(resolved.height, floor.height)
        }
    }

    /// A missing display still has to produce a sane window rather than a zero
    /// rect, which is what the old code would have done with a screenshot-less
    /// headless launch.
    func testMissingDisplayFallsBackToARealSize() {
        let resolved = AppDelegate.sizeForVisibleFrame(nil)
        XCTAssertEqual(resolved.width, 1080)
        XCTAssertEqual(resolved.height, 720)
    }

    /// The old floor of 320pt cannot fit a sidebar and an outline beside the
    /// editor, so it is the narrowest the window is allowed to get.
    func testMinimumIsWideEnoughForThreeColumns() {
        XCTAssertGreaterThanOrEqual(AppDelegate.minimumEditorSize().width, 560)
    }
}
