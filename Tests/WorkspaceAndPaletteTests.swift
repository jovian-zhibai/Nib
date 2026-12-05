import XCTest
@testable import NibCore

/// Covers the parts added in the workspace/palette rework: the pure pieces that
/// used to have no tests at all.
@MainActor
final class WorkspaceAndPaletteTests: XCTestCase {

    // MARK: - Restore pruning

    func testPruneDropsPaneThatOnlyHeldTheClipboard() {
        let onlyClipboard = PaneNodeData(tabIDs: [], selectedTabID: nil, hasClipboard: true)
        XCTAssertNil(SessionRestorer.pruneClipboardOnlyPanes(.pane(onlyClipboard)))
    }

    func testPruneKeepsPanesWithDocuments() {
        let tabID = UUID()
        let pane = PaneNodeData(tabIDs: [tabID], selectedTabID: tabID, hasClipboard: true)
        guard case .pane(let data)? = SessionRestorer.pruneClipboardOnlyPanes(.pane(pane)) else {
            return XCTFail("expected the pane to survive")
        }
        XCTAssertEqual(data.tabIDs, [tabID])
    }

    func testPruneCollapsesSplitOntoTheSurvivingSide() {
        let tabID = UUID()
        let documents = PaneNodeData(tabIDs: [tabID], selectedTabID: tabID, hasClipboard: false)
        let clipboard = PaneNodeData(tabIDs: [], selectedTabID: nil, hasClipboard: true)
        let split = LayoutNode.split(SplitNodeData(
            orientation: "horizontal",
            dividerPosition: 0.5,
            first: .pane(documents),
            second: .pane(clipboard)
        ))

        guard case .pane(let data)? = SessionRestorer.pruneClipboardOnlyPanes(split) else {
            return XCTFail("expected the split to collapse into a single pane")
        }
        XCTAssertEqual(data.tabIDs, [tabID])
    }

    func testPruneReturnsNilWhenNothingSurvives() {
        let clipboard = PaneNodeData(tabIDs: [], selectedTabID: nil, hasClipboard: true)
        let split = LayoutNode.split(SplitNodeData(
            orientation: "vertical",
            dividerPosition: 0.5,
            first: .pane(clipboard),
            second: .pane(clipboard)
        ))
        XCTAssertNil(SessionRestorer.pruneClipboardOnlyPanes(split))
    }

    // MARK: - Palette

    private func makeModel() -> CommandPaletteModel {
        let model = CommandPaletteModel()
        model.providers = [{
            [
                CommandPaletteGroup(id: "tabs", title: "标签页", items: [
                    CommandPaletteItem(id: "t1", title: "README.md", subtitle: "标签页",
                                       symbol: "doc.text", kind: .tab, run: {}),
                    CommandPaletteItem(id: "t2", title: "notes.md", subtitle: "标签页",
                                       symbol: "doc.text", kind: .tab, run: {})
                ]),
                CommandPaletteGroup(id: "commands", title: "命令", items: [
                    CommandPaletteItem(id: "c1", title: "打开设置", subtitle: "⌘,",
                                       symbol: "gearshape", kind: .command, run: {})
                ])
            ]
        }]
        model.refresh()
        return model
    }

    func testPaletteListsEverythingWithoutAQuery() {
        let model = makeModel()
        XCTAssertEqual(model.flatItems.count, 3)
        XCTAssertEqual(model.selection, 0)
    }

    func testPaletteFiltersOnTitle() {
        let model = makeModel()
        model.query = "readme"
        XCTAssertEqual(model.flatItems.map(\.id), ["t1"])
    }

    func testPaletteFiltersOnSubtitle() {
        let model = makeModel()
        model.query = "⌘,"
        XCTAssertEqual(model.flatItems.map(\.id), ["c1"])
    }

    func testPaletteDropsEmptyGroups() {
        let model = makeModel()
        model.query = "readme"
        XCTAssertEqual(model.groups.map(\.id), ["tabs"])
    }

    func testPaletteSelectionStaysInRange() {
        let model = makeModel()
        model.selection = 2
        model.query = "readme"          // only one item left
        XCTAssertEqual(model.flatItems.count, 1)
        XCTAssertEqual(model.selection, 0)
    }

    func testPaletteMoveSelectionClampsAtBothEnds() {
        let model = makeModel()
        model.moveSelection(by: -5)
        XCTAssertEqual(model.selection, 0)
        model.moveSelection(by: 99)
        XCTAssertEqual(model.selection, model.flatItems.count - 1)
    }
}
