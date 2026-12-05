import SwiftUI

/// The clipboard as a first-class workspace.
///
/// It sits beside the document split view in the window rather than inside its
/// tab strip: a clipboard entry is not a document, and mixing them made closing
/// tabs ambiguous. Reading `coordinator.cssTheme` from the body keeps the panel
/// in step with the editor's theme without an explicit plumbing call.
struct ClipboardWorkspaceView: View {
    let coordinator: EditorCoordinator

    var body: some View {
        ClipboardTabView(theme: coordinator.cssTheme, isSelected: false)
    }
}
