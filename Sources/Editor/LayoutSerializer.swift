import Cocoa
import Bonsplit

enum LayoutSerializer {

    @MainActor
    static func captureLayout(controller: BonsplitController, tabIDMap: [UUID: TabID]) -> LayoutNode? {
        let tree = controller.treeSnapshot()
        return convertNode(tree, mapping: buildExternalIDToStoreIDMap(tabIDMap: tabIDMap))
    }

    private static func buildExternalIDToStoreIDMap(tabIDMap: [UUID: TabID]) -> [String: UUID] {
        var map: [String: UUID] = [:]
        for (tabStoreID, bonsplitTabID) in tabIDMap {
            if let data = try? JSONEncoder().encode(bonsplitTabID),
               let dict = try? JSONSerialization.jsonObject(with: data) as? [String: String],
               let uuidString = dict["id"] {
                map[uuidString] = tabStoreID
            }
        }
        return map
    }

    private static func convertNode(_ node: ExternalTreeNode, mapping: [String: UUID]) -> LayoutNode? {
        switch node {
        case .pane(let paneNode):
            let tabIDs = paneNode.tabs.compactMap { mapping[$0.id] }
            guard !tabIDs.isEmpty else { return nil }
            let selectedID: UUID? = paneNode.selectedTabId.flatMap { mapping[$0] }
            // `hasClipboard` is kept in the stored type so sessions written by
            // older builds still decode; nothing writes true any more.
            return .pane(PaneNodeData(tabIDs: tabIDs, selectedTabID: selectedID, hasClipboard: false))

        case .split(let splitNode):
            guard let first = convertNode(splitNode.first, mapping: mapping),
                  let second = convertNode(splitNode.second, mapping: mapping) else {
                let first = convertNode(splitNode.first, mapping: mapping)
                let second = convertNode(splitNode.second, mapping: mapping)
                return first ?? second
            }
            return .split(SplitNodeData(
                orientation: splitNode.orientation,
                dividerPosition: splitNode.dividerPosition,
                first: first,
                second: second
            ))
        }
    }
}
