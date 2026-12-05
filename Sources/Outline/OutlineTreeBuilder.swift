import Foundation

struct OutlineNode: Equatable, Identifiable {
    var item: OutlineItem
    var children: [OutlineNode] = []

    var id: OutlineItem.ID { item.id }
}

struct OutlineTreeBuilder {
    static func build(from items: [OutlineItem]) -> (roots: [OutlineNode], allIDs: [OutlineItem.ID]) {
        let rootNodes = OutlineBuildNode.build(from: items)
        return (rootNodes.roots.map { $0.toNode() }, rootNodes.allIDs)
    }
}

private final class OutlineBuildNode {
    var item: OutlineItem
    var children: [OutlineBuildNode] = []

    init(item: OutlineItem) {
        self.item = item
    }

    static func build(from items: [OutlineItem]) -> (roots: [OutlineBuildNode], allIDs: [OutlineItem.ID]) {
        var roots: [OutlineBuildNode] = []
        var stack: [(level: Int, node: OutlineBuildNode)] = []
        var allIDs: [OutlineItem.ID] = []
        allIDs.reserveCapacity(items.count)

        for item in items {
            guard case .level(let level) = item.indent else {
                let node = OutlineBuildNode(item: item)
                roots.append(node)
                stack.removeAll()
                allIDs.append(item.id)
                continue
            }

            let node = OutlineBuildNode(item: item)
            while let last = stack.last, last.level >= level {
                stack.removeLast()
            }

            if let parent = stack.last {
                parent.node.children.append(node)
            } else {
                roots.append(node)
            }

            if !item.isSeparator {
                stack.append((level: level, node: node))
            }
            allIDs.append(item.id)
        }

        return (roots, allIDs)
    }

    func toNode() -> OutlineNode {
        OutlineNode(item: item, children: children.map { $0.toNode() })
    }
}

extension OutlineNode {
    func filteredNode(filter: String) -> OutlineNode? {
        let filteredChildren = children.compactMap { $0.filteredNode(filter: filter) }
        let matches = filter.isEmpty || item.title.localizedCaseInsensitiveContains(filter)

        if !matches, filteredChildren.isEmpty {
            return nil
        }

        return OutlineNode(item: item, children: filteredChildren)
    }
}

extension [OutlineNode] {
    var expandableIDs: Set<OutlineItem.ID> {
        self.filter { !$0.children.isEmpty }
            .reduce(into: Set()) { ids, node in
                ids.insert(node.id)
                ids.formUnion(node.children.expandableIDs)
            }
    }
}