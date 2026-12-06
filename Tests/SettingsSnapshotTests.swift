import XCTest
@testable import NibCore

/// `.settingsChanged` is one broadcast for every preference, and the editor used
/// to restyle every open tab — fonts, gutter, syntax highlight, markdown previews
/// — for all of them. Switching the appearance therefore paid for the same work
/// as toggling the dock icon, which is what made it feel heavy in a window with
/// tabs to spare.
///
/// The snapshot does not decide whether the editor pass runs — several settings
/// (list markers, link colouring, letter spacing) reach the text view through
/// the highlight pass, so skipping it would drop them. It decides which of the
/// one-off costs are due: window chrome, markdown previews, the clipboard grid.
@MainActor
final class SettingsSnapshotTests: XCTestCase {
    private var store: SettingsStore!
    private var suiteName: String!

    override func setUp() {
        super.setUp()
        suiteName = TestDefaults.makeSuiteName()
        store = SettingsStore(defaults: UserDefaults(suiteName: suiteName)!)
    }

    override func tearDown() {
        TestDefaults.destroy(suiteName: suiteName)
        store = nil
        super.tearDown()
    }

    func testFirstApplyDoesEverything() {
        let snapshot = SettingsSnapshot(store)

        XCTAssertTrue(snapshot.requiresThemeRefresh(from: nil))
        XCTAssertTrue(snapshot.requiresClipboardReload(from: nil))
    }

    func testUnchangedSettingsNeedNoRepaint() {
        let first = SettingsSnapshot(store)
        let second = SettingsSnapshot(store)

        XCTAssertEqual(first, second)
        XCTAssertFalse(second.requiresThemeRefresh(from: first))
        XCTAssertFalse(second.requiresClipboardReload(from: first))
    }

    func testAppearanceChangeRequiresARepaint() {
        let before = SettingsSnapshot(store)
        store.appearanceOverride = before.appearance == "dark" ? "light" : "dark"
        let after = SettingsSnapshot(store)

        XCTAssertTrue(after.requiresThemeRefresh(from: before))
        XCTAssertTrue(after.requiresClipboardReload(from: before))
    }

    func testSyntaxThemeChangeRequiresARepaint() {
        let before = SettingsSnapshot(store)
        store.syntaxTheme = "\(before.syntaxTheme)-other"
        let after = SettingsSnapshot(store)

        XCTAssertTrue(after.requiresThemeRefresh(from: before))
    }

    /// Font size is applied to every open tab on every pass; it does not decide
    /// whether the chrome or the previews are repainted.
    func testFontSizeChangeIsNotAThemeChange() {
        let before = SettingsSnapshot(store)
        store.editorFontSize = store.editorFontSize + 4
        let after = SettingsSnapshot(store)

        XCTAssertFalse(after.requiresThemeRefresh(from: before))
    }

    /// Grid ↔ panels and the preview/font sizes rebuild the layout, so the
    /// collection view has to reload even though no colour moved.
    func testClipboardLayoutChangesRequireAReload() {
        let before = SettingsSnapshot(store)
        store.clipboardViewMode = before.clipboardViewMode == "grid" ? "list" : "grid"
        let after = SettingsSnapshot(store)

        XCTAssertFalse(after.requiresThemeRefresh(from: before))
        XCTAssertTrue(after.requiresClipboardReload(from: before))
    }

    func testClipboardFontSizeRequiresAReload() {
        let before = SettingsSnapshot(store)
        store.clipboardFontSize = before.clipboardFontSize + 2
        let after = SettingsSnapshot(store)

        XCTAssertTrue(after.requiresClipboardReload(from: before))
    }

    /// The toggles that cannot change a rendered colour must not escalate into a
    /// repaint of the chrome, the previews or the clipboard grid.
    func testUnrelatedTogglesNeedNoRepaint() {
        let before = SettingsSnapshot(store)

        store.wordWrap.toggle()
        store.showLineNumbers.toggle()
        store.spellChecking.toggle()
        store.bulletListsEnabled.toggle()
        store.clipboardEnabled.toggle()

        let after = SettingsSnapshot(store)

        XCTAssertFalse(after.requiresThemeRefresh(from: before))
        XCTAssertFalse(after.requiresClipboardReload(from: before))
    }

    func testSnapshotIgnoresTheClipboardManagerToggle() {
        let before = SettingsSnapshot(store)
        store.clipboardEnabled.toggle()
        let after = SettingsSnapshot(store)

        // The manager toggle has its own path in the coordinator (stop
        // monitoring, leave the workspace); it is not a repaint decision.
        XCTAssertEqual(before, after)
    }

    /// A theme switch must not re-measure the editor: font, wrap and gutter are
    /// untouched, and re-measuring every paragraph was the expensive half of a
    /// pass on a long document.
    func testThemeChangeIsNotALayoutChange() {
        let before = SettingsSnapshot(store)
        store.appearanceOverride = before.appearance == "dark" ? "light" : "dark"
        let after = SettingsSnapshot(store)

        XCTAssertTrue(after.requiresThemeRefresh(from: before))
        XCTAssertFalse(after.requiresLayoutRefresh(from: before))
    }

    func testFontAndWrapChangesAreLayoutChanges() {
        let before = SettingsSnapshot(store)
        store.editorFontSize = before.fontSize + 2
        XCTAssertTrue(SettingsSnapshot(store).requiresLayoutRefresh(from: before))

        let beforeWrap = SettingsSnapshot(store)
        store.wordWrap.toggle()
        let afterWrap = SettingsSnapshot(store)
        XCTAssertTrue(afterWrap.requiresLayoutRefresh(from: beforeWrap))
        XCTAssertFalse(afterWrap.requiresThemeRefresh(from: beforeWrap))
    }

    func testFirstApplyIsALayoutChange() {
        XCTAssertTrue(SettingsSnapshot(store).requiresLayoutRefresh(from: nil))
    }
}
