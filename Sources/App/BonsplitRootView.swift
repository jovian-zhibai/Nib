import SwiftUI
import Bonsplit

struct BonsplitRootView: View {
    let coordinator: EditorCoordinator

    var body: some View {
        BonsplitView(controller: coordinator.controller) { tab, paneId in
            let isSelected = coordinator.controller.selectedTab(inPane: paneId)?.id == tab.id

            Group {
                if let state = coordinator.editorState(for: tab.id) {
                    if coordinator.isPreviewActive(for: tab.id),
                       let html = coordinator.previewHTML(for: tab.id) {
                        if coordinator.isSourceCollapsed(for: tab.id) {
                            // Source folded away: the rendered document gets the
                            // whole pane, with a slim strip on the left edge that
                            // pulls the source back. A floating button was tried
                            // first, but it sat on top of the document's own
                            // first line — the strip never overlaps anything.
                            HStack(spacing: 0) {
                                CollapsedSourceStrip {
                                    coordinator.setSourceCollapsed(false, for: tab.id)
                                }
                                MarkdownPreviewView(
                                    html: html,
                                    theme: coordinator.cssTheme,
                                    editorState: state,
                                    isEditable: coordinator.isPreviewEditing(for: tab.id)
                                )
                            }
                        } else {
                            HSplitView {
                                EditorContentView(editorState: state, isSelected: isSelected)
                                    .frame(minWidth: 200)
                                MarkdownPreviewView(
                                    html: html,
                                    theme: coordinator.cssTheme,
                                    editorState: state,
                                    isEditable: coordinator.isPreviewEditing(for: tab.id)
                                )
                                .frame(minWidth: 200)
                            }
                        }
                    } else {
                        EditorContentView(editorState: state, isSelected: isSelected)
                    }
                } else {
                    Text(String(localized: "editor.tab_not_found", defaultValue: "Tab not found"))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .onChange(of: isSelected) { _, newValue in
                if newValue {
                    // Tab-bar clicks never reach Bonsplit's delegate, so the
                    // outline has to be driven from here.
                    coordinator.syncActiveTabState()
                }
            }
            .onAppear {
                if isSelected {
                    coordinator.syncActiveTabState()
                }
            }
        } emptyPane: { paneId in
            Text(String(localized: "editor.no_open_tabs", defaultValue: "No open tabs"))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

}

/// The strip that stands in for the folded source pane. Clicking it brings the
/// source back; the chevron points in the direction it will come from.
private struct CollapsedSourceStrip: View {
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.tertiary)
                Image(systemName: "rectangle.lefthalf.inset.fill")
                    .font(.system(size: 11))
                Spacer(minLength: 0)
            }
            .padding(.top, 10)
            .padding(.bottom, 8)
            .frame(width: 26)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .foregroundStyle(isHovering ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
            .background(isHovering ? AnyShapeStyle(.quaternary.opacity(0.6)) : AnyShapeStyle(.clear))
        }
        .buttonStyle(.plain)
        .background(.bar)
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(.separator.opacity(0.7))
                .frame(width: 1)
        }
        .onHover { isHovering = $0 }
        .animation(.easeOut(duration: 0.1), value: isHovering)
        .help(String(localized: "preview.show_source_help", defaultValue: "显示原稿 (⌥⌘P)"))
        .accessibilityLabel(Text(String(localized: "preview.show_source", defaultValue: "显示原稿")))
    }
}
