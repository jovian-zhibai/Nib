import AppKit
import XCTest

@testable import NibCore

/// A theme switch has to recolour the *whole* document, not the part on screen.
///
/// The highlight pass is windowed on large files, so an earlier version repainted
/// only the visible window here and let everything else keep the previous
/// theme's token colours. Scrolling then revealed blocks of two different
/// palettes in the same file. These tests pin the invariant that makes that
/// impossible: after `updateTheme`, no character still carries a colour
/// belonging to the theme that just went away.
@MainActor
final class ThemeSwitchRepaintTests: XCTestCase {

    private var previousAppearance: String!
    private var textView: EditorTextView!
    private var coordinator: SyntaxHighlightCoordinator!
    private var window: NSWindow!

    override func setUp() {
        super.setUp()
        previousAppearance = SettingsStore.shared.appearanceOverride
        SettingsStore.shared.appearanceOverride = "light"
    }

    override func tearDown() {
        SettingsStore.shared.appearanceOverride = previousAppearance
        window?.orderOut(nil)
        window = nil
        textView = nil
        coordinator = nil
        super.tearDown()
    }

    /// A real editor: text view in a scroll view in a window, so the text view
    /// has a visible rect much smaller than the document. Without that, the
    /// windowed code path this test exists to catch never runs.
    private func makeEditor(with text: String) {
        let state = EditorStateFactory.create(for: TabData(content: text, language: "plain"))
        textView = state.textView
        coordinator = state.highlightCoordinator

        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = state.scrollView
        window.layoutIfNeeded()
        if let container = textView.textContainer {
            textView.layoutManager?.ensureLayout(for: container)
        }
        textView.layoutSubtreeIfNeeded()
    }

    /// Long enough that the highlighter treats it as a large document, so the
    /// windowed path is the one under test.
    private func document() -> String {
        String(repeating: "let answer = 42 // comment here\n", count: 12_000)
    }

    /// A colour no theme produces, standing in for the tokens a highlight pass
    /// would have left behind.
    private let staleColour = NSColor(srgbRed: 0.91, green: 0.31, blue: 0.22, alpha: 1)

    private func paintEverythingStale() {
        let length = (textView.string as NSString).length
        textView.textStorage?.addAttribute(
            .foregroundColor,
            value: staleColour,
            range: NSRange(location: 0, length: length)
        )
    }

    private func countStaleCharacters() -> Int {
        guard let storage = textView.textStorage else { return 0 }
        var stale = 0
        storage.enumerateAttribute(
            .foregroundColor,
            in: NSRange(location: 0, length: storage.length)
        ) { value, range, _ in
            if let colour = value as? NSColor, colour == staleColour {
                stale += range.length
            }
        }
        return stale
    }

    func testThemeSwitchRepaintsEveryCharacterNotJustTheVisibleWindow() throws {
        makeEditor(with: document())
        try XCTSkipIf(
            textView.visibleRect.height >= textView.bounds.height,
            "the editor is not scrollable in this environment, so the windowed path is not exercised"
        )
        paintEverythingStale()

        SettingsStore.shared.appearanceOverride = "dark"
        // No highlight pass: this isolates the synchronous repaint, which is what
        // the user sees while the highlighter is still queued.
        coordinator.updateTheme(immediatePaint: true, rehighlightNow: false)

        XCTAssertEqual(
            countStaleCharacters(),
            0,
            "the previous theme's colour survived on characters outside the visible window"
        )
    }

    /// Documents under the highlight limit go through the same path, so the
    /// invariant should hold there too.
    func testThemeSwitchRepaintsAShortDocument() {
        makeEditor(with: "# short\n\nlet x = 1\n")
        paintEverythingStale()

        SettingsStore.shared.appearanceOverride = "dark"
        coordinator.updateTheme(immediatePaint: true, rehighlightNow: false)

        XCTAssertEqual(countStaleCharacters(), 0)
    }

    /// The model can be right while the pixels are stale: the theme pass no
    /// longer re-indents the document, and that pass used to be what forced the
    /// text view to redraw. A tab that was not on screen therefore kept painting
    /// the previous palette — two themes in one window.
    func testThemeSwitchMarksTheEditorForRedraw() {
        makeEditor(with: "let x = 1\n")
        textView.needsDisplay = false

        SettingsStore.shared.appearanceOverride = "dark"
        coordinator.updateTheme(immediatePaint: true, rehighlightNow: false)

        XCTAssertTrue(textView.needsDisplay, "a theme change must repaint the editor, not just its storage")
    }

    /// Same for the deferred path used by tabs that are not on screen.
    func testThemeSwitchMarksAHiddenEditorForRedraw() {
        makeEditor(with: "let x = 1\n")
        textView.needsDisplay = false

        SettingsStore.shared.appearanceOverride = "dark"
        coordinator.updateTheme(immediatePaint: false, rehighlightNow: false)

        XCTAssertTrue(textView.needsDisplay, "a hidden tab still has to repaint on the next display")
    }

    /// A hidden tab does not pay for the switch; it is brought up to date when it
    /// is about to be shown. That keeps the cost of a switch independent of how
    /// many files are open — a dozen tabs used to mean a dozen full passes.
    func testHiddenTabIsRepaintedWhenItIsPreparedForDisplay() {
        makeEditor(with: document())
        paintEverythingStale()

        SettingsStore.shared.appearanceOverride = "dark"
        coordinator.updateTheme(immediatePaint: false, rehighlightNow: false)

        XCTAssertGreaterThan(countStaleCharacters(), 0, "a hidden tab should not pay for the switch")

        coordinator.prepareForDisplay()
        XCTAssertEqual(countStaleCharacters(), 0, "showing the tab must clear the old palette")
    }

    /// Switching to a tab that is already up to date must not strip its colours.
    /// It used to: `prepareForDisplay` repainted the base colour unconditionally,
    /// and the highlight pass then found nothing to do and returned, so the
    /// document came back plain after every tab switch.
    func testPreparingAnUpToDateTabLeavesItsColoursAlone() {
        makeEditor(with: "let answer = 42\n")
        coordinator.updateTheme(immediatePaint: true, rehighlightNow: true)

        let tokenColour = NSColor(srgbRed: 0.75, green: 0.31, blue: 0.06, alpha: 1)
        let range = (textView.string as NSString).range(of: "42")
        textView.textStorage?.addAttribute(.foregroundColor, value: tokenColour, range: range)

        coordinator.prepareForDisplay()

        let after = textView.textStorage?.attribute(.foregroundColor, at: range.location, effectiveRange: nil) as? NSColor
        XCTAssertEqual(after, tokenColour, "an up-to-date tab must keep its token colours")
    }
}
