import AppKit
import SwiftUI

/// Borderless panel that can take key focus so the palette's field is typeable.
private final class CommandPalettePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Presents the ⌘K command palette as a child of the editor window.
///
/// Deliberately separate from `GlobalSearchController`: that one searches inside
/// the open documents, this one navigates the app. Merging them would bring back
/// the two-searches confusion the toolbar used to have.
@MainActor
final class CommandPaletteController {
    private let model = CommandPaletteModel()
    private var panel: CommandPalettePanel?
    private var hosting: NSHostingView<CommandPaletteView>?
    private var resignObserver: Any?
    private weak var parentWindow: NSWindow?
    private var isShown = false

    private static let width: CGFloat = 560
    private static let height: CGFloat = 420
    private static let topInset: CGFloat = 96

    var isVisible: Bool { isShown }

    func toggle(over parent: NSWindow, providers: [() -> [CommandPaletteGroup]]) {
        if isShown {
            dismiss()
            return
        }
        present(over: parent, providers: providers)
    }

    func present(over parent: NSWindow, providers: [() -> [CommandPaletteGroup]]) {
        parentWindow = parent
        model.providers = providers
        model.query = ""
        model.selection = 0
        model.refresh()

        let panel = self.panel ?? makePanel()
        self.panel = panel

        hosting?.rootView = CommandPaletteView(
            model: model,
            onRun: { [weak self] item in
                self?.dismiss()
                // Let the palette leave the screen before the action rearranges
                // the window underneath it.
                DispatchQueue.main.async { item.run() }
            },
            onClose: { [weak self] in self?.dismiss() }
        )

        // A borderless panel does not inherit the parent's forced appearance, so
        // the palette could open light over a dark editor. Follow the window.
        panel.appearance = parent.effectiveAppearance

        isShown = true
        position(panel, over: parent)
        parent.addChildWindow(panel, ordered: .above)
        panel.makeKeyAndOrderFront(nil)

        if resignObserver == nil {
            resignObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification,
                object: panel,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.dismiss() }
            }
        }
    }

    func dismiss() {
        guard isShown, let panel else { return }
        isShown = false
        panel.orderOut(nil)
        parentWindow?.removeChildWindow(panel)
    }

    // MARK: - Panel

    private func makePanel() -> CommandPalettePanel {
        let panel = CommandPalettePanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.width, height: Self.height),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = true
        panel.isMovableByWindowBackground = false

        let view = CommandPaletteView(
            model: model,
            onRun: { [weak self] item in
                self?.dismiss()
                DispatchQueue.main.async { item.run() }
            },
            onClose: { [weak self] in self?.dismiss() }
        )
        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(x: 0, y: 0, width: Self.width, height: Self.height)
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting
        self.hosting = hosting

        return panel
    }

    private func position(_ panel: NSPanel, over parent: NSWindow) {
        let parentFrame = parent.frame
        let x = parentFrame.midX - Self.width / 2
        let y = parentFrame.maxY - Self.topInset - Self.height
        panel.setFrame(NSRect(x: x, y: y, width: Self.width, height: Self.height), display: false)
    }
}
