import SwiftUI
import AppKit

struct OutlineSidebarView: View {
    @Bindable var coordinator: OutlineCoordinator
    @State private var expandedNodeIDs: Set<OutlineItem.ID> = []
    @State private var fontSize: Double = NSFont.smallSystemFontSize + 1
    @State private var wrapsLines: Bool = false
    @State private var filterString: String = ""

    private var outlineNodes: [OutlineNode] {
        OutlineTreeBuilder.build(from: coordinator.outlineItems).roots
            .compactMap { $0.filteredNode(filter: filterString) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            headerView

            List(selection: $coordinator.selection) {
                OutlineTreeView(nodes: outlineNodes, expandedNodeIDs: $expandedNodeIDs)
                    .lineLimit(wrapsLines ? nil : 1)
                    .font(.system(size: fontSize))
                    .listRowSeparator(.hidden)
            }
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, fontSize + 8)
            .clipShape(.rect(cornerRadius: 8, style: .continuous))
            .onChange(of: coordinator.outlineItems.count) { _, _ in
                expandAllNodes()
            }
            .onChange(of: filterString) { _, newValue in
                if !newValue.isEmpty {
                    expandedNodeIDs = outlineNodes.expandableIDs
                } else {
                    expandAllNodes()
                }
            }
            .overlay {
                if !filterString.isEmpty, outlineNodes.isEmpty {
                    Text("无结果").foregroundStyle(.secondary).controlSize(.regular)
                }
            }

            FilterField(text: $filterString)
                .controlSize(.regular)
        }
        .controlSize(.small)
        .padding(EdgeInsets(top: 16, leading: 12, bottom: 12, trailing: 12))
    }

    private func expandAllNodes() {
        var allIDs = Set<OutlineItem.ID>()
        func collectIDs(_ nodes: [OutlineNode]) {
            for node in nodes {
                if !node.children.isEmpty {
                    allIDs.insert(node.id)
                }
                collectIDs(node.children)
            }
        }
        collectIDs(OutlineTreeBuilder.build(from: coordinator.outlineItems).roots)
        expandedNodeIDs = allIDs
    }

    @ViewBuilder
    private var headerView: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("大纲")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)

            Spacer()
            Menu("", systemImage: "ellipsis.circle") {
                Toggle("自动换行", isOn: $wrapsLines)
                Section("字号") {
                    Button("增大", systemImage: "textformat.size.larger") { fontSize += 1 }
                    Button("减小", systemImage: "textformat.size.smaller") { fontSize = max(fontSize - 1, NSFont.smallSystemFontSize) }
                    Button("恢复默认", systemImage: "textformat.size") { fontSize = NSFont.smallSystemFontSize + 1 }
                }
            }
            .menuStyle(.button)
            .buttonStyle(.borderless)
            .menuIndicator(.hidden)
            .labelStyle(.iconOnly)
        }
    }
}

private struct OutlineRowView: View {
    var item: OutlineItem

    var body: some View {
        if item.isSeparator {
            Rectangle()
                .fill(.separator)
                .frame(height: 1)
                .padding(.vertical, 2)
                .selectionDisabled()
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                if case .string(let indent) = item.indent {
                    Text(indent)
                }

                HStack(spacing: 4) {
                    if let kind = item.kind {
                        Image(systemName: kind.symbolName)
                            .imageScale(kind == .mark ? .medium : .large)
                            .foregroundStyle(Color(nsColor: kind.color))
                    }
                    Text(item.title)
                        .fontWeight(item.style.contains(.bold) ? .semibold : .regular)
                        .italic(item.style.contains(.italic))
                }
            }
        }
    }
}

private struct OutlineTreeView: View {
    var nodes: [OutlineNode]
    @Binding var expandedNodeIDs: Set<OutlineItem.ID>

    var body: some View {
        ForEach(nodes) { node in
            if node.item.isSeparator {
                Rectangle()
                    .fill(.separator)
                    .frame(height: 1)
                    .padding(.vertical, 2)
                    .selectionDisabled()
            } else if node.children.isEmpty {
                OutlineRowView(item: node.item)
                    .tag(node.id)
            } else {
                DisclosureGroup(isExpanded: Binding(
                    get: { expandedNodeIDs.contains(node.id) },
                    set: { if $0 { expandedNodeIDs.insert(node.id) } else { expandedNodeIDs.remove(node.id) } }
                )) {
                    OutlineTreeView(nodes: node.children, expandedNodeIDs: $expandedNodeIDs)
                } label: {
                    OutlineRowView(item: node.item)
                }
                .tag(node.id)
            }
        }
    }
}

private struct FilterField: NSViewRepresentable {
    typealias NSViewType = NSSearchField

    @Binding var text: String

    func makeNSView(context: Context) -> NSSearchField {
        let searchField = NSSearchField()
        searchField.target = context.coordinator
        searchField.action = #selector(Coordinator.didChangeSearchString)
        searchField.placeholderString = "筛选"
        searchField.sendsSearchStringImmediately = true
        return searchField
    }

    func updateNSView(_ nsView: NSSearchField, context: Context) {
        if nsView.stringValue != text {
            nsView.stringValue = text
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    final class Coordinator: NSObject {
        @Binding var text: String

        init(text: Binding<String>) {
            self._text = text
        }

        @MainActor @objc func didChangeSearchString(_ sender: NSSearchField) {
            text = sender.stringValue
        }
    }
}