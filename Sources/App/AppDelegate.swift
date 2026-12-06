import Bonsplit
import Cocoa
import SwiftUI

private class EditorPanel: NSPanel {
    override var hidesOnDeactivate: Bool {
        get { false }
        set { }
    }
}

private class FileDropView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        registerForDraggedTypes([.fileURL])
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard sender.draggingPasteboard.canReadObject(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) else { return [] }
        return .copy
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let urls = sender.draggingPasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] ?? []
        guard !urls.isEmpty else { return false }
        NotificationCenter.default.post(
            name: EditorTextView.fileDropNotification,
            object: nil,
            userInfo: ["urls": urls]
        )
        return true
    }
}

// MARK: - Toolbar identifiers

/// Toolbar item whose icon/tooltip/enabled state is recomputed from the current
/// tab. `itemForItemIdentifier` only runs once, so anything that depends on
/// whether the preview is open or the source pane is folded needs `validate()`.
private final class DynamicToolbarItem: NSToolbarItem {
    var refresh: ((NSToolbarItem) -> Void)?

    override func validate() {
        refresh?(self)
    }
}

private extension NSToolbarItem.Identifier {
    static let newTab = NSToolbarItem.Identifier("newTab")
    static let openFile = NSToolbarItem.Identifier("openFile")
    static let saveFile = NSToolbarItem.Identifier("saveFile")
    static let workspaceSwitch = NSToolbarItem.Identifier("workspaceSwitch")
    static let markdownPreview = NSToolbarItem.Identifier("markdownPreview")
    static let previewEditing = NSToolbarItem.Identifier("previewEditing")
    static let sourcePane = NSToolbarItem.Identifier("sourcePane")
    static let fileBrowser = NSToolbarItem.Identifier("fileBrowser")
    static let outline = NSToolbarItem.Identifier("outline")
}

@MainActor
class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation, NSToolbarDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var editorWindow: NSPanel?
    private var editorCoordinator: EditorCoordinator?
    private var fileBrowserSplitVC: FileBrowserSplitViewController?
    private var settingsWindow: NSWindow?
    private var windowWasVisible = false
    private var workspaceObserver: Any?
    private var activationObserver: Any?
    private var lastFrontmostBundleID: String?
    private var settingsObserver: Any?
    private var appearanceObservation: NSKeyValueObservation?
    private var recentFilesMenu: NSMenu?
    private var isPinned = UserDefaults.standard.bool(forKey: "alwaysOnTop") {
        didSet { UserDefaults.standard.set(isPinned, forKey: "alwaysOnTop") }
    }
    private var markdownObserver: Any?
    private var showMarkdownPreview = false
    private var pendingFileURLs: [URL] = []
    private var tabSwitchMonitor: Any?
    private var imagePasteMonitor: Any?
    private var globalSearchController: GlobalSearchController?
    private var workspaceControl: NSSegmentedControl?
    /// Where the workspace switch sat before the clipboard manager was turned
    /// off, so turning it back on puts it where the user last saw it.
    private var workspaceSwitchIndex: Int?
    private var commandPalette: CommandPaletteController?
    private weak var documentWorkspaceView: NSView?
    private weak var clipboardWorkspaceView: NSView?
    private var lastWorkspaceWasClipboard = false
    private var activeTabObserver: Any?

    /// The window used to open at a fixed 500×600, which was the right size
    /// back when it was a single-text-view tool living in the menu bar. Now it
    /// hosts a tab strip, a file sidebar, the editor and an outline, so that
    /// size leaves the outline clipped and the editor uncomfortably narrow.
    /// Pick something proportional to the display instead, clamped so it never
    /// exceeds a small screen or collapses on a huge one.
    static func defaultEditorContentSize() -> NSSize {
        sizeForVisibleFrame(NSScreen.main?.visibleFrame.size)
    }

    /// Pure so the bounds can be tested without a display attached.
    static func sizeForVisibleFrame(_ visible: NSSize?) -> NSSize {
        let fallback = NSSize(width: 1080, height: 720)
        guard let visible, visible.width > 0, visible.height > 0 else { return fallback }
        let width = min(max(visible.width * 0.62, 880), 1320)
        let height = min(max(visible.height * 0.78, 600), 940)
        return NSSize(width: width.rounded(), height: height.rounded())
    }

    /// Below this the sidebar and outline together starve the editor, so it is
    /// the floor rather than the old 320pt.
    static func minimumEditorSize() -> NSSize {
        NSSize(width: 560, height: 400)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        SelfCheck.captureState()
        // No APNs registration: the app has no push entitlement (it was
        // removed), and registering without one only produces a system-log
        // error on every launch. CloudKit changes are picked up by
        // CKSyncEngine's own polling.

        setupStatusItem()
        setupEditorWindow()
        setupMainMenu()
        updateDockVisibility()
        UpdateChecker.shared.checkIfDue()

        // Diagnostics hook: `open --env NIB_AUTOPREVIEW=1 -a Nib file.md`
        // opens the Markdown preview without needing to click, which is the only
        // way to exercise the preview pipeline from a script.
        if ProcessInfo.processInfo.environment["NIB_AUTOPREVIEW"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                self?.editorCoordinator?.togglePreview()
                // `NIB_FOLDSOURCE=1` additionally folds the source pane, so a
                // script can check the preview-only layout without clicking.
                if ProcessInfo.processInfo.environment["NIB_FOLDSOURCE"] == "1" {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                        self?.editorCoordinator?.toggleSourcePane()
                    }
                }
                // `=2` folds and then unfolds, so a script can check that the
                // editor comes back intact instead of just disappearing.
                if ProcessInfo.processInfo.environment["NIB_FOLDSOURCE"] == "2" {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                        self?.editorCoordinator?.toggleSourcePane()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                            self?.editorCoordinator?.toggleSourcePane()
                        }
                    }
                }
            }
        }

        // Register hotkey
        HotkeyManager.shared.register()

installTabSwitchMonitor()
        setupImagePasteMonitor()

        // Start clipboard monitoring if enabled
        if SettingsStore.shared.clipboardEnabled {
            ClipboardStore.shared.startMonitoring()
        }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(editorWindowWillClose),
            name: NSWindow.willCloseNotification,
            object: editorWindow
        )
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            MainActor.assumeIsolated {
                guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                      app.bundleIdentifier != Bundle.main.bundleIdentifier else { return }
                self?.lastFrontmostBundleID = app.bundleIdentifier
            }
        }
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            MainActor.assumeIsolated {
                guard let self else { return }
                let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard app?.bundleIdentifier == self.lastFrontmostBundleID else { return }
                self.restoreWindowIfNeeded()
            }
        }
        // Apply theme to window when settings change
        settingsObserver = NotificationCenter.default.addObserver(
            forName: .settingsChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                // Hold the window's drawing until this turn is over: the editor
                // recolours in the same turn now, and flushing halfway through
                // would paint the chrome in the new palette over a body still in
                // the old one.
                self.editorWindow?.disableScreenUpdatesUntilFlush()
                self.applyWindowAppearance()
                self.updateDockVisibility()
                self.updateMenuBarVisibility()
                self.updateWorkspaceSwitchAvailability()
            }
        }

        // Re-apply theme when macOS appearance changes (affects "system" mode)
        appearanceObservation = NSApp.observe(\.effectiveAppearance) { _, _ in
            MainActor.assumeIsolated {
                guard SettingsStore.shared.appearanceOverride == "system" else { return }
                NotificationCenter.default.post(name: .settingsChanged, object: nil)
            }
        }

        markdownObserver = NotificationCenter.default.addObserver(
            forName: EditorCoordinator.markdownStateChanged,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            MainActor.assumeIsolated {
                let isMarkdown = notification.userInfo?["isMarkdown"] as? Bool ?? false
                let isPreviewing = notification.userInfo?["isPreviewing"] as? Bool ?? false
                dlog("[Preview] markdownStateChanged notification received: isMarkdown=%d isPreviewing=%d", isMarkdown, isPreviewing)
                self?.updateMarkdownToolbarItem(isMarkdown: isMarkdown, isPreviewing: isPreviewing)
            }
        }

        // Notifications during EditorCoordinator.init fire before the observer above is registered,
        // so check the initial state now.
        if let isMarkdown = editorCoordinator?.isCurrentTabMarkdown {
            updateMarkdownToolbarItem(isMarkdown: isMarkdown, isPreviewing: false)
        }

        if SettingsStore.shared.newTabOnLaunch {
            let hasEmptyTab = TabStore.shared.tabs.contains { $0.content.isEmpty && $0.fileURL == nil }
            if !hasEmptyTab {
                editorCoordinator?.newTab()
            }
        }

        for url in pendingFileURLs {
            showWindowAndOpen(url: url)
        }
        pendingFileURLs.removeAll()

        setupOutlineObserver()
        setupSourcePaneObserver()
        updateOutlineContent()
    }

    @objc private func editorWindowWillClose(_ note: Notification) {
        windowWasVisible = false
        DispatchQueue.main.async { [weak self] in
            self?.updateDockVisibility()
        }
    }

    private func restoreWindowIfNeeded() {
        // Only needed in accessory mode (no dock icon) where macOS won't
        // automatically bring our window forward after the frontmost app quits.
        guard !SettingsStore.shared.showInDock else { return }
        guard windowWasVisible, let window = editorWindow else { return }
        guard window.isVisible, !window.isMiniaturized else { return }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard let window = editorWindow else { return false }
        windowWasVisible = true
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        updateDockVisibility()
        return false
    }

    func application(_ application: NSApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
    }

    func application(_ application: NSApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        // Pull remote changes when the user comes back to the app – pushes
        // can be missed while the Mac sleeps
        CloudSyncEngine.shared.fetchChanges()
    }

    /// Quitting used to persist the session and nothing else, so a file edited
    /// in a tab but never saved came back looking fine while the copy on disk
    /// stayed stale — and closing that tab lost the work for good.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        editorCoordinator?.saveActiveTabCursor()

        let dirty = Self.tabsNeedingSaveAtQuit(TabStore.shared.tabs)
        guard !dirty.isEmpty else { return .terminateNow }

        let content = UnsavedChangesPrompt.quit(names: dirty.map(\.name))
        switch UnsavedChangesPrompt.choice(for: UnsavedChangesPrompt.makeAlert(content).runModal()) {
        case .save:
            var allSaved = true
            for tab in dirty where !TabStore.shared.saveFile(id: tab.id) {
                allSaved = false
            }
            return allSaved ? .terminateNow : .terminateCancel
        case .discard:
            return .terminateNow
        case .cancel:
            return .terminateCancel
        }
    }

    /// Files that would lose work if the app quit right now. Scratch tabs have
    /// no file to write, so they are not part of the question.
    nonisolated static func tabsNeedingSaveAtQuit(_ tabs: [TabData]) -> [TabData] {
        tabs.filter { $0.isDirty && $0.fileURL != nil }
    }

    func applicationWillTerminate(_ notification: Notification) {
        CloudSyncEngine.shared.flushRecordMetadata()
        ClipboardStore.shared.stopMonitoring()

        // A diagnostic run must not write its tabs or folder into the user's app.
        if SelfCheck.isEnabled {
            SelfCheck.restoreState()
            return
        }

        editorCoordinator?.saveActiveTabCursor()
        TabStore.shared.saveSession()
    }

    func application(_ sender: NSApplication, openFile filename: String) -> Bool {
        let url = URL(fileURLWithPath: filename)
        showWindowAndOpen(url: url)
        return true
    }

    func application(_ sender: NSApplication, openFiles filenames: [String]) {
        for filename in filenames {
            let url = URL(fileURLWithPath: filename)
            showWindowAndOpen(url: url)
        }
        sender.reply(toOpenOrPrint: .success)
    }

    private func showWindowAndOpen(url: URL) {
        guard let window = editorWindow else {
            pendingFileURLs.append(url)
            return
        }
        windowWasVisible = true
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        updateDockVisibility()
        editorCoordinator?.openFile(url: url)
    }

    // MARK: - Status item

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)

        if let button = statusItem.button {
            button.image = makeMenuBarIcon()
            button.action = #selector(statusItemClicked(_:))
            button.target = self
            button.sendAction(on: [.leftMouseUp])
        }
    }

    private func makeMenuBarIcon() -> NSImage {
        let bundle: Bundle
        #if SWIFT_PACKAGE
        bundle = Bundle.module
        #else
        bundle = Bundle.main
        #endif
        guard let image = bundle.image(forResource: "menuBar") else {
            return NSImage(size: NSSize(width: 18, height: 18))
        }
        image.size = NSSize(width: 18, height: 18)
        image.isTemplate = true
        return image
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        if let window = editorWindow, !window.isVisible || !window.isKeyWindow {
            showNib()
        } else {
            showMenu()
        }
    }

    private func showMenu() {
        let menu = NSMenu()

        let windowIsActive = editorWindow?.isKeyWindow == true
        let toggleTitle = windowIsActive
            ? String(localized: "statusbar.hide", defaultValue: "Hide Nib")
            : String(localized: "statusbar.show", defaultValue: "Show Nib")
        let toggleIcon = windowIsActive ? "macwindow.badge.minus" : "macwindow"
        let showItem = NSMenuItem(title: toggleTitle, action: #selector(showNib), keyEquivalent: "")
        showItem.image = NSImage(systemSymbolName: toggleIcon, accessibilityDescription: nil)
        showItem.target = self
        if let keys = SettingsStore.shared.shortcutKeys {
            if keys.isTripleTap, let mod = keys.tapModifier {
                let symbol: String
                if mod.contains("option") { symbol = "⌥" }
                else if mod.contains("control") { symbol = "⌃" }
                else if mod.contains("shift") { symbol = "⇧" }
                else if mod.contains("command") { symbol = "⌘" }
                else { symbol = "" }
                let side = mod.hasPrefix("left-") ? " L" : mod.hasPrefix("right-") ? " R" : ""
                let hint = "  \(symbol)\(symbol)\(symbol)\(side)"
                let attributed = NSMutableAttributedString(string: toggleTitle)
                attributed.append(NSAttributedString(string: hint, attributes: [
                    .foregroundColor: NSColor.tertiaryLabelColor,
                ]))
                showItem.attributedTitle = attributed
            } else if let char = Self.characterForKeyCode(keys.keyCode) {
                showItem.keyEquivalent = char
                showItem.keyEquivalentModifierMask = NSEvent.ModifierFlags(rawValue: UInt(keys.modifiers))
            }
        }
        menu.addItem(showItem)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: String(localized: "statusbar.settings", defaultValue: "Settings..."), action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil)
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: String(localized: "statusbar.quit", defaultValue: "Quit Nib"), action: #selector(quitApp), keyEquivalent: "q")
        quitItem.image = NSImage(systemSymbolName: "power", accessibilityDescription: nil)
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    // MARK: - Editor window

    private func setupEditorWindow() {
        let coordinator = EditorCoordinator()
        editorCoordinator = coordinator

        let rootView = BonsplitRootView(coordinator: coordinator)
        let hostingView = NSHostingView(rootView: rootView)
        hostingView.autoresizingMask = [.width, .height]

        // Wrap hosting view in a container so FileDropView isn't a direct subview of NSHostingView
        let contentContainer = NSView()
        let dropView = FileDropView(frame: .zero)
        dropView.autoresizingMask = [.width, .height]
        contentContainer.addSubview(dropView)
        contentContainer.addSubview(hostingView)

        let splitVC = FileBrowserSplitViewController(contentView: contentContainer)
        splitVC.onFileSelected = { [weak coordinator] url in
            coordinator?.openFile(url: url)
        }
        fileBrowserSplitVC = splitVC

        let initialSize = Self.defaultEditorContentSize()
        let panel = EditorPanel(
            contentRect: NSRect(origin: .zero, size: initialSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        panel.title = ""
        panel.titleVisibility = .hidden
        panel.tabbingMode = .disallowed
        panel.isFloatingPanel = false
        panel.level = isPinned ? .floating : .normal
        panel.collectionBehavior = [.fullScreenPrimary, .moveToActiveSpace]
        panel.minSize = Self.minimumEditorSize()

        // Two workspaces share the window: the document split view and the
        // clipboard. The clipboard used to be a pinned tab inside the split
        // view, which meant closing a document could close it and the tab strip
        // had to explain what it was.
        let documentWorkspace = splitVC.view
        documentWorkspace.translatesAutoresizingMaskIntoConstraints = false

        let clipboardWorkspace = NSHostingView(
            rootView: ClipboardWorkspaceView(coordinator: coordinator)
        )
        clipboardWorkspace.translatesAutoresizingMaskIntoConstraints = false
        clipboardWorkspace.isHidden = true

        let statusBar = NSHostingView(rootView: EditorStatusBarView(coordinator: coordinator))
        statusBar.translatesAutoresizingMaskIntoConstraints = false

        let shell = NSView()
        shell.addSubview(documentWorkspace)
        shell.addSubview(clipboardWorkspace)
        shell.addSubview(statusBar)

        NSLayoutConstraint.activate([
            documentWorkspace.topAnchor.constraint(equalTo: shell.topAnchor),
            documentWorkspace.leadingAnchor.constraint(equalTo: shell.leadingAnchor),
            documentWorkspace.trailingAnchor.constraint(equalTo: shell.trailingAnchor),

            clipboardWorkspace.topAnchor.constraint(equalTo: documentWorkspace.topAnchor),
            clipboardWorkspace.leadingAnchor.constraint(equalTo: documentWorkspace.leadingAnchor),
            clipboardWorkspace.trailingAnchor.constraint(equalTo: documentWorkspace.trailingAnchor),
            clipboardWorkspace.bottomAnchor.constraint(equalTo: documentWorkspace.bottomAnchor),

            statusBar.topAnchor.constraint(equalTo: documentWorkspace.bottomAnchor),
            statusBar.leadingAnchor.constraint(equalTo: shell.leadingAnchor),
            statusBar.trailingAnchor.constraint(equalTo: shell.trailingAnchor),
            statusBar.heightAnchor.constraint(equalToConstant: 24),
            statusBar.bottomAnchor.constraint(equalTo: shell.bottomAnchor)
        ])

        documentWorkspaceView = documentWorkspace
        clipboardWorkspaceView = clipboardWorkspace
        panel.contentView = shell
        panel.isReleasedWhenClosed = false
        panel.center()
        panel.setFrameAutosaveName("EditorWindow")

        let toolbar = NSToolbar(identifier: "EditorToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        panel.toolbar = toolbar

        activeTabObserver = NotificationCenter.default.addObserver(
            forName: EditorCoordinator.activeTabChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyWorkspaceVisibility() }
        }

        editorWindow = panel

        // Diagnostic hook: `open --env NIB_SELFCHECK=1 -a Nib` renders the window
        // to /tmp/nib-selfcheck so layout can be measured instead of guessed.
        SelfCheck.runIfEnabled(window: panel, coordinator: coordinator, appDelegate: self)
        SelfCheck.runPreviewCheckIfRequested(coordinator: coordinator)
        SelfCheck.runOutlineCheckIfRequested(coordinator: coordinator)

        applyWindowAppearance()

        // `applyWorkspaceVisibility` normally only reacts to a change, so if the
        // workspace was swapped before this window was wired up (the clipboard
        // is disabled mid-launch, or a diagnostic switched it) neither view was
        // ever hidden. Settle it once here.
        lastWorkspaceWasClipboard = false
        applyWorkspaceVisibility()

        // Show window on launch
        windowWasVisible = true
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// The appearance the app's own windows should wear. `appearanceOverride`
    /// can force light or dark, so a window that inherits the *system* appearance
    /// can end up the other way round from the editor it belongs to.
    private var themeAppearance: NSAppearance? {
        let theme = EditorTheme.current(for: SettingsStore.shared.appearanceOverride)
        return NSAppearance(named: theme.isDark ? .darkAqua : .aqua)
    }

    private func applyWindowAppearance() {
        let theme = EditorTheme.current(for: SettingsStore.shared.appearanceOverride)
        editorWindow?.appearance = themeAppearance
        // The settings window is a separate window; leaving it on the system
        // appearance made it light while the editor was dark. Its content is
        // hosted SwiftUI, which does not repaint on a bare appearance change
        // once the window is on screen, so ask for the redraw too.
        if let settings = settingsWindow {
            settings.appearance = themeAppearance
            settings.contentView?.needsDisplay = true
            settings.displayIfNeeded()
        }

        // Window, tab bar and separators all come from one palette, so switching
        // syntax themes can no longer leave the chrome on a different temperature.
        let palette = NibTheme.palette(dark: theme.isDark)
        NibTheme.applyChrome(palette)
        editorWindow?.backgroundColor = palette.window
    }

    func toggleWindow() {
        guard let window = editorWindow else { return }

        if window.isKeyWindow {
            windowWasVisible = false
            window.orderOut(nil)
        } else {
            windowWasVisible = true
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
        updateDockVisibility()
    }

    /// Workspace switch in the title bar: 文档 / 剪贴板.
    @objc private func workspaceSegmentChanged(_ sender: NSSegmentedControl) {
        guard let coordinator = editorCoordinator else { return }
        if sender.selectedSegment == 1 {
            coordinator.selectClipboardTab()
        } else {
            coordinator.selectFirstDocumentTab()
        }
        // The switch can be a no-op (no document tabs yet, clipboard tab not
        // built). Snap the control back to reality instead of leaving it on a
        // segment the window is not showing.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.syncWorkspaceControl() }
        }
    }

    private func syncWorkspaceControl() {
        guard let control = workspaceControl else { return }
        let wantClipboard = editorCoordinator?.isClipboardActive == true ? 1 : 0
        if control.selectedSegment != wantClipboard {
            control.selectedSegment = wantClipboard
        }
    }

    /// Swaps the two workspaces, keeps the mode switch honest, and hands focus
    /// to whichever side just appeared.
    private func applyWorkspaceVisibility() {
        let showsClipboard = editorCoordinator?.isClipboardActive == true
        documentWorkspaceView?.isHidden = showsClipboard
        clipboardWorkspaceView?.isHidden = !showsClipboard
        syncWorkspaceControl()

        guard showsClipboard != lastWorkspaceWasClipboard else { return }
        lastWorkspaceWasClipboard = showsClipboard

        if showsClipboard {
            // The clipboard view listens for this to focus its search field.
            NotificationCenter.default.post(
                name: ClipboardStore.clipboardTabSelectedNotification,
                object: nil
            )
        } else {
            editorCoordinator?.focusActiveEditor()
        }
    }

    func toggleClipboard() {
        // Status bar item and global hotkey both end up here; neither should
        // open a workspace the user has switched off.
        guard SettingsStore.shared.clipboardEnabled, let window = editorWindow else { return }

        if window.isKeyWindow {
            windowWasVisible = false
            window.orderOut(nil)
        } else {
            windowWasVisible = true
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            editorCoordinator?.selectClipboardTab()
        }
        updateDockVisibility()
    }

    private func updateDockVisibility() {
        NSApp.setActivationPolicy(SettingsStore.shared.showInDock ? .regular : .accessory)
    }

    private func updateMenuBarVisibility() {
        statusItem.isVisible = SettingsStore.shared.showInMenuBar
    }

    /// Keeps the 文档/剪贴板 switch in step with the clipboard manager setting.
    /// Turning the manager off has to remove the switch, not just empty the
    /// workspace behind it — a dead segment is worse than no segment.
    private func updateWorkspaceSwitchAvailability() {
        guard let toolbar = editorWindow?.toolbar else { return }
        let wanted = SettingsStore.shared.clipboardEnabled
        let present = toolbar.items.contains { $0.itemIdentifier == .workspaceSwitch }
        guard wanted != present else { return }

        if wanted {
            let index = min(workspaceSwitchIndex ?? 3, toolbar.items.count)
            toolbar.insertItem(withItemIdentifier: .workspaceSwitch, at: index)
        } else {
            guard let index = toolbar.items.firstIndex(where: { $0.itemIdentifier == .workspaceSwitch }) else { return }
            workspaceSwitchIndex = index
            toolbar.removeItem(at: index)
            workspaceControl = nil
        }
    }

    // MARK: - NSToolbarDelegate

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        var identifiers: [NSToolbarItem.Identifier] = [.fileBrowser, .openFile, .flexibleSpace]
        // With the clipboard manager off there is no second workspace, so the
        // switch would be a control that can never change anything.
        if SettingsStore.shared.clipboardEnabled {
            identifiers.append(.workspaceSwitch)
        }
        identifiers.append(contentsOf: [.flexibleSpace, .sourcePane, .markdownPreview, .previewEditing, .space, .outline])
        return identifiers
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.outline, .fileBrowser, .openFile, .flexibleSpace, .workspaceSwitch, .space, .sourcePane, .markdownPreview, .previewEditing]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch itemIdentifier {
        case .outline:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.image = NSImage(systemSymbolName: "list.bullet.rectangle", accessibilityDescription: String(localized: "toolbar.outline", defaultValue: "大纲"))
            item.label = String(localized: "toolbar.outline", defaultValue: "大纲")
            item.toolTip = String(localized: "toolbar.toggle_outline", defaultValue: "切换大纲 (⇧⌘O)")
            item.target = self
            item.action = #selector(toggleOutline)
            return item
        case .fileBrowser:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.image = NSImage(systemSymbolName: "sidebar.left", accessibilityDescription: String(localized: "toolbar.sidebar", defaultValue: "Sidebar"))
            item.label = String(localized: "toolbar.sidebar", defaultValue: "Sidebar")
            item.toolTip = String(localized: "toolbar.toggle_sidebar", defaultValue: "Toggle sidebar (⌘B)")
            item.target = self
            item.action = #selector(toggleFileBrowser)
            return item
        case .workspaceSwitch:
            // Workspace is a top-level switch, so it keeps one position for the
            // whole life of the window. The old tab-switcher menu lived a few
            // points away from the tab strip and duplicated it.
            let control = NSSegmentedControl(
                labels: [
                    String(localized: "toolbar.workspace.documents", defaultValue: "文档"),
                    String(localized: "toolbar.workspace.clipboard", defaultValue: "剪贴板")
                ],
                trackingMode: .selectOne,
                target: self,
                action: #selector(workspaceSegmentChanged(_:))
            )
            control.segmentStyle = .rounded
            control.controlSize = .small
            control.selectedSegment = 0
            control.setAccessibilityLabel(String(localized: "toolbar.workspace", defaultValue: "工作区"))
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.view = control
            item.label = String(localized: "toolbar.workspace", defaultValue: "工作区")
            item.paletteLabel = String(localized: "toolbar.workspace", defaultValue: "工作区")
            item.toolTip = String(localized: "toolbar.workspace.tooltip", defaultValue: "在文档与剪贴板之间切换")
            workspaceControl = control
            return item
        default:
            break
        }

        let item = NSToolbarItem(itemIdentifier: itemIdentifier)

        switch itemIdentifier {
        case .newTab:
            item.image = NSImage(systemSymbolName: "plus", accessibilityDescription: String(localized: "toolbar.new_tab", defaultValue: "New tab"))
            item.label = String(localized: "toolbar.new_tab", defaultValue: "New tab")
            item.toolTip = String(localized: "toolbar.new_tab", defaultValue: "New tab")
            item.target = self
            item.action = #selector(newTabAction)
        case .openFile:
            item.image = NSImage(systemSymbolName: "doc", accessibilityDescription: String(localized: "toolbar.open", defaultValue: "Open"))
            item.label = String(localized: "toolbar.open", defaultValue: "Open")
            item.toolTip = String(localized: "toolbar.open_file", defaultValue: "Open file")
            item.target = self
            item.action = #selector(openFileAction)
        case .saveFile:
            item.image = NSImage(systemSymbolName: "square.and.arrow.down", accessibilityDescription: String(localized: "toolbar.save", defaultValue: "Save"))
            item.label = String(localized: "toolbar.save", defaultValue: "Save")
            item.toolTip = String(localized: "toolbar.save_file", defaultValue: "Save file")
            item.target = self
            item.action = #selector(saveFileAction)
        case .sourcePane:
            let sourceItem = DynamicToolbarItem(itemIdentifier: itemIdentifier)
            sourceItem.label = String(localized: "toolbar.source_pane", defaultValue: "原稿")
            sourceItem.target = self
            sourceItem.action = #selector(toggleSourcePaneAction)
            sourceItem.refresh = { [weak self] item in
                guard let self else { return }
                let tabID = self.currentSelectedTabID()
                let isPreviewing = tabID.flatMap { self.editorCoordinator?.isPreviewActive(for: $0) } ?? false
                let isCollapsed = tabID.flatMap { self.editorCoordinator?.isSourceCollapsed(for: $0) } ?? false
                // Source on the left = filled left half; folded away = only the
                // right (preview) half is left. Both must be real symbols —
                // `rectangle.lefthalf.inset` without a suffix does not exist and
                // silently produced an item with no icon.
                let symbol = isCollapsed ? "rectangle.righthalf.inset.fill" : "rectangle.lefthalf.inset.fill"
                item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: String(localized: "toolbar.source_pane", defaultValue: "原稿"))
                item.toolTip = isCollapsed
                    ? String(localized: "toolbar.show_source", defaultValue: "显示原稿 (⌥⌘P)")
                    : String(localized: "toolbar.hide_source", defaultValue: "折叠原稿 (⌥⌘P)")
                item.isEnabled = isPreviewing
            }
            sourceItem.validate()
            return sourceItem
        case .markdownPreview:
            let previewItem = DynamicToolbarItem(itemIdentifier: itemIdentifier)
            previewItem.label = String(localized: "toolbar.preview", defaultValue: "Preview")
            previewItem.toolTip = String(localized: "toolbar.toggle_preview", defaultValue: "Toggle markdown preview (⇧⌘P)")
            previewItem.target = self
            previewItem.action = #selector(togglePreviewAction)
            previewItem.refresh = { [weak self] item in
                guard let self else { return }
                let tabID = self.currentSelectedTabID()
                let isPreviewing = tabID.flatMap { self.editorCoordinator?.isPreviewActive(for: $0) } ?? false
                let symbol = isPreviewing ? "rectangle.split.2x1.fill" : "rectangle.split.2x1"
                item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: String(localized: "toolbar.preview", defaultValue: "Preview"))
                item.isEnabled = tabID != nil
            }
            previewItem.validate()
            return previewItem
        case .previewEditing:
            let editItem = DynamicToolbarItem(itemIdentifier: itemIdentifier)
            editItem.label = String(localized: "toolbar.edit_preview", defaultValue: "在预览中编辑")
            editItem.toolTip = String(localized: "toolbar.edit_preview.tooltip", defaultValue: "在预览里直接改内容 (⌥⌘E)")
            editItem.target = self
            editItem.action = #selector(togglePreviewEditingAction)
            editItem.refresh = { [weak self] item in
                guard let self else { return }
                let tabID = self.currentSelectedTabID()
                let isPreviewing = tabID.flatMap { self.editorCoordinator?.isPreviewActive(for: $0) } ?? false
                let isEditing = tabID.flatMap { self.editorCoordinator?.isPreviewEditing(for: $0) } ?? false
                // Filled pencil = the preview is live; hollow = read-only.
                let symbol = isEditing ? "pencil.circle.fill" : "pencil.circle"
                item.image = NSImage(
                    systemSymbolName: symbol,
                    accessibilityDescription: String(localized: "toolbar.edit_preview", defaultValue: "在预览中编辑")
                )
                item.isEnabled = isPreviewing
            }
            editItem.validate()
            return editItem
        default:
            return nil
        }

        return item
    }

    // MARK: - Settings

    @objc func openSettings() {
        if let window = settingsWindow {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let settingsView = SettingsView()
        let hostingController = NSHostingController(rootView: settingsView)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 580),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = String(localized: "settings.title", defaultValue: "Nib settings")
        window.appearance = themeAppearance
        window.contentViewController = hostingController
        window.minSize = NSSize(width: 760, height: 520)
        window.isReleasedWhenClosed = false
        // No toolbar: it was empty and only added a strip of chrome above the
        // settings' own sidebar.
        window.toolbar = nil

        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        settingsWindow = window
    }

    // MARK: - Main menu

    private func setupMainMenu() {
        let builder = MenuBuilder(target: self)

        let recentMenu = NSMenu(title: String(localized: "statusbar.open_recent", defaultValue: "Open recent"))
        recentMenu.delegate = self
        recentFilesMenu = recentMenu

        let mainMenu = NSMenu()
        mainMenu.addItem(builder.buildAppMenuItem())
        mainMenu.addItem(builder.buildFileMenuItem(recentFilesMenu: recentMenu))
        mainMenu.addItem(builder.buildEditMenuItem())
        mainMenu.addItem(builder.buildViewMenuItem())
        mainMenu.addItem(builder.buildHelpMenuItem())
        NSApp.mainMenu = mainMenu
    }

    // MARK: - Menu actions

    @objc private func showNib() {
        toggleWindow()
    }

    @objc private func quitApp() {
        TabStore.shared.saveSession()
        NSApp.terminate(nil)
    }

    @objc func newTabAction() {
        editorCoordinator?.newTab()
    }

    @objc func openFileAction() {
        editorCoordinator?.openFile()
    }

    @objc func saveFileAction() {
        editorCoordinator?.saveFile()
    }

    @objc func saveFileAsAction() {
        editorCoordinator?.saveFileAs()
    }

    @objc func findAction(_ sender: NSMenuItem) {
        guard let textView = editorCoordinator?.activeTextView() else { return }

        // Cmd+F toggles the in-tab find bar: close it if it's already showing.
        if sender.tag == Int(NSTextFinder.Action.showFindInterface.rawValue),
           textView.enclosingScrollView?.isFindBarVisible == true {
            let hideItem = NSMenuItem()
            hideItem.tag = Int(NSTextFinder.Action.hideFindInterface.rawValue)
            textView.performFindPanelAction(hideItem)
            return
        }

        textView.performFindPanelAction(sender)
    }

    @objc func toggleChecklistAction() {
        editorCoordinator?.activeTextView()?.toggleChecklist()
    }

    @objc func indentAction() {
        editorCoordinator?.activeTextView()?.indentLines()
    }

    @objc func outdentAction() {
        editorCoordinator?.activeTextView()?.outdentLines()
    }

    @objc func moveLineUpAction() {
        editorCoordinator?.activeTextView()?.moveLine(.up)
    }

    @objc func moveLineDownAction() {
        editorCoordinator?.activeTextView()?.moveLine(.down)
    }

    @objc func closeTabAction() {
        editorCoordinator?.closeCurrentTab()
    }

    @objc func nextTabAction() {
        editorCoordinator?.selectNextTab()
    }

    @objc func previousTabAction() {
        editorCoordinator?.selectPreviousTab()
    }

    private func installTabSwitchMonitor() {
        tabSwitchMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self,
                  event.keyCode == 48, // Tab
                  event.modifierFlags.contains(.control),
                  let window = event.window,
                  window === self.editorWindow else { return event }
            if event.modifierFlags.contains(.shift) {
                self.editorCoordinator?.selectPreviousTab()
            } else {
                self.editorCoordinator?.selectNextTab()
            }
            return nil
        }
    }

    /// Cmd+V is sometimes consumed by the window/menu before the text view's
    /// `paste(_:)` can run (which results in a beep and drop for image data), so
    /// intercept the key event up-front whenever the pasteboard carries an image
    /// and an editor is focused.
    private func setupImagePasteMonitor() {
        imagePasteMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self,
                      event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                      event.charactersIgnoringModifiers?.lowercased() == "v",
                      let window = event.window,
                      window === self.editorWindow,
                      let image = NSImage(pasteboard: NSPasteboard.general)
                else { return event }

                dlog("[Paste] LOCAL MONITOR intercepted Cmd+V with image")
                let handled = self.editorCoordinator?.handlePastedImage(image) ?? false
                dlog("[Paste] local monitor handled=\(handled)")
                return handled ? nil : event
            }
        }
    }

    @objc func selectTabByNumber(_ sender: NSMenuItem) {
        editorCoordinator?.selectTab(atIndex: sender.tag - 1)
    }

    @objc func splitRight() {
        editorCoordinator?.splitRight()
    }

    @objc func splitDown() {
        editorCoordinator?.splitDown()
    }

    @objc func increaseFontSize() {
        SettingsStore.shared.editorFontSize = min(36, SettingsStore.shared.editorFontSize + 1)
    }

    @objc func decreaseFontSize() {
        SettingsStore.shared.editorFontSize = max(8, SettingsStore.shared.editorFontSize - 1)
    }

    @objc func resetFontSize() {
        SettingsStore.shared.editorFontSize = 14
    }

    @objc func toggleLineNumbers() {
        SettingsStore.shared.showLineNumbers.toggle()
    }

    @objc func toggleWordWrap() {
        SettingsStore.shared.wordWrap.toggle()
    }

    @objc func togglePin() {
        isPinned.toggle()
        editorWindow?.level = isPinned ? .floating : .normal
    }

    @objc func toggleSourcePaneAction() {
        editorCoordinator?.toggleSourcePane()
        refreshToolbarState()
    }

    /// Re-runs the dynamic toolbar items so their icons match the new state.
    private func refreshToolbarState() {
        editorWindow?.toolbar?.validateVisibleItems()
    }

    @objc func togglePreviewAction() {
        dlog("[Preview] togglePreviewAction called from toolbar/menu")
        let isMarkdown = editorCoordinator?.isCurrentTabMarkdown ?? false
        dlog("[Preview] isCurrentTabMarkdown=\(isMarkdown)")
        if let tabID = currentSelectedTabID() {
            let isPreviewing = editorCoordinator?.isPreviewActive(for: tabID) ?? false
            dlog("[Preview] tabID=\(tabID) isPreviewing=\(isPreviewing)")
        }
        editorCoordinator?.togglePreview()
        refreshToolbarState()
    }

    /// ⌘K: one entry point for tabs, clipboard entries and app commands.
    @objc func checkForUpdatesAction() {
        UpdateChecker.shared.check(userInitiated: true)
    }

    @objc func showCommandPalette() {
        guard let window = editorWindow else { return }
        if commandPalette == nil {
            commandPalette = CommandPaletteController()
        }
        commandPalette?.toggle(over: window, providers: [
            { [weak self] in self?.paletteGroups() ?? [] }
        ])
    }

    /// Diagnostics only: the groups the palette would show.
    func debugPaletteGroups() -> [CommandPaletteGroup] {
        paletteGroups()
    }

    private func paletteGroups() -> [CommandPaletteGroup] {
        var groups: [CommandPaletteGroup] = []

        let tabs = TabStore.shared.tabs
        if !tabs.isEmpty {
            let items = tabs.map { tab in
                CommandPaletteItem(
                    id: "tab-\(tab.id.uuidString)",
                    title: tab.name,
                    subtitle: String(localized: "palette.group.tabs", defaultValue: "标签页"),
                    symbol: "doc.text",
                    kind: .tab,
                    run: { [weak self] in self?.editorCoordinator?.selectTab(storeID: tab.id) }
                )
            }
            groups.append(CommandPaletteGroup(
                id: "tabs",
                title: String(localized: "palette.group.tabs", defaultValue: "标签页"),
                items: items
            ))
        }

        // Files under the open folder, including ones that are not open yet.
        let folderFiles = FolderIndex.shared.entries()
        if !folderFiles.isEmpty {
            let items = folderFiles.prefix(400).map { file in
                CommandPaletteItem(
                    id: "file-\(file.relativePath)",
                    title: file.name,
                    subtitle: (file.relativePath as NSString).deletingLastPathComponent,
                    symbol: "doc",
                    kind: .command,
                    run: { [weak self] in self?.editorCoordinator?.openFile(url: file.url) }
                )
            }
            groups.append(CommandPaletteGroup(
                id: "files",
                title: String(localized: "palette.group.files", defaultValue: "文件夹"),
                items: Array(items)
            ))
        }

        // Everything clipboard-shaped leaves the palette with the manager off:
        // history entries that no longer collect, and a command that would open
        // a workspace the window no longer has.
        let clipboardEnabled = SettingsStore.shared.clipboardEnabled
        var clipItems: [CommandPaletteItem] = []
        if clipboardEnabled {
            clipItems = ClipboardStore.shared.entries.prefix(8).compactMap { entry in
                guard let text = entry.text, !text.isEmpty else { return nil }
                let flat = text.replacingOccurrences(of: "\n", with: " ")
                let title = flat.count > 60 ? String(flat.prefix(60)) + "…" : flat
                return CommandPaletteItem(
                    id: "clip-\(entry.id.uuidString)",
                    title: title,
                    subtitle: String(localized: "palette.group.clipboard", defaultValue: "剪贴板"),
                    symbol: "doc.on.clipboard",
                    kind: .clipboard,
                    run: { ClipboardStore.shared.copyToClipboard(entry) }
                )
            }
        }
        if !clipItems.isEmpty {
            groups.append(CommandPaletteGroup(
                id: "clipboard",
                title: String(localized: "palette.group.clipboard", defaultValue: "剪贴板"),
                items: clipItems
            ))
        }

        var commands: [CommandPaletteItem] = [
            CommandPaletteItem(id: "cmd-new-tab", title: String(localized: "menu.file.new_tab", defaultValue: "新建标签页"), subtitle: "⌘T", symbol: "plus", kind: .command, run: { [weak self] in self?.newTabAction() }),
            CommandPaletteItem(id: "cmd-open", title: String(localized: "menu.file.open", defaultValue: "打开文件…"), subtitle: "⌘O", symbol: "folder", kind: .command, run: { [weak self] in self?.openFileAction() }),
            CommandPaletteItem(id: "cmd-save", title: String(localized: "menu.file.save", defaultValue: "保存"), subtitle: "⌘S", symbol: "square.and.arrow.down", kind: .command, run: { [weak self] in self?.saveFileAction() }),
            CommandPaletteItem(id: "cmd-sidebar", title: String(localized: "menu.view.toggle_sidebar", defaultValue: "切换侧栏"), subtitle: "⌘B", symbol: "sidebar.left", kind: .command, run: { [weak self] in self?.toggleFileBrowser() }),
            CommandPaletteItem(id: "cmd-outline", title: String(localized: "menu.view.toggle_outline", defaultValue: "切换大纲"), subtitle: "⇧⌘O", symbol: "list.bullet.rectangle", kind: .command, run: { [weak self] in self?.toggleOutline() }),
            CommandPaletteItem(id: "cmd-preview", title: String(localized: "toolbar.preview", defaultValue: "切换预览"), subtitle: "⇧⌘P", symbol: "rectangle.split.2x1", kind: .command, run: { [weak self] in self?.togglePreviewAction() }),
            CommandPaletteItem(id: "cmd-preview-edit", title: String(localized: "toolbar.edit_preview", defaultValue: "在预览中编辑"), subtitle: "⌥⌘E", symbol: "pencil.circle", kind: .command, run: { [weak self] in self?.togglePreviewEditingAction() })
        ]
        if clipboardEnabled {
            commands.append(CommandPaletteItem(id: "cmd-clipboard", title: String(localized: "palette.command.clipboard_workspace", defaultValue: "打开剪贴板"), subtitle: "", symbol: "doc.on.clipboard", kind: .command, run: { [weak self] in self?.editorCoordinator?.selectClipboardTab() }))
        }
        commands.append(CommandPaletteItem(id: "cmd-settings", title: String(localized: "menu.app.settings", defaultValue: "设置…"), subtitle: "⌘,", symbol: "gearshape", kind: .command, run: { [weak self] in self?.openSettings() }))
        groups.append(CommandPaletteGroup(
            id: "commands",
            title: String(localized: "palette.group.commands", defaultValue: "命令"),
            items: commands
        ))

        return groups
    }

    @objc func togglePreviewEditingAction() {
        editorCoordinator?.togglePreviewEditing()
        refreshToolbarState()
    }

    @objc func toggleOutline() {
        fileBrowserSplitVC?.toggleOutline()
        if fileBrowserSplitVC?.isOutlineVisible == true {
            updateOutlineContent()
        }
    }

    private func setupSourcePaneObserver() {
        NotificationCenter.default.addObserver(
            forName: EditorCoordinator.sourcePaneStateChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshToolbarState()
            }
        }
    }

    private func setupOutlineObserver() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(updateOutlineContent),
            name: EditorCoordinator.textContentChanged,
            object: nil
        )
    }

    /// Parsing the whole document for headings is linear, so coalesce bursts of
    /// typing instead of running it on every keystroke.
    private var outlineUpdateWork: DispatchWorkItem?

    @objc private func updateOutlineContent() {
        outlineUpdateWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.performOutlineUpdate() }
        outlineUpdateWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    private func performOutlineUpdate() {
        guard let outlineVC = fileBrowserSplitVC?.outlineViewController else { return }
        guard let editorCoordinator,
              let text = editorCoordinator.activeTextContent(),
              let language = editorCoordinator.activeLanguage(),
              let textView = editorCoordinator.activeTextView()
        else {
            outlineVC.clearOutline()
            return
        }
        outlineVC.updateOutline(text: text, language: language)
        outlineVC.setTextView(textView)
    }

    @objc func toggleFileBrowser() {
        fileBrowserSplitVC?.toggleSidebar()
    }

    @objc func openFolderInSidebar() {
        fileBrowserSplitVC?.openFolder()
    }

    private func currentSelectedTabID() -> TabID? {
        guard let focusedPaneId = editorCoordinator?.controller.focusedPaneId else { return nil }
        return editorCoordinator?.controller.selectedTab(inPane: focusedPaneId)?.id
    }

    private func updateMarkdownToolbarItem(isMarkdown: Bool, isPreviewing: Bool) {
        guard let window = editorWindow else { return }

        showMarkdownPreview = isMarkdown
        dlog("[Preview] updateMarkdownToolbarItem: isMarkdown=%d isPreviewing=%d window.toolbar=%@", isMarkdown, isPreviewing, window.toolbar != nil ? "exists" : "nil")

        if let item = window.toolbar?.items.first(where: { $0.itemIdentifier == .markdownPreview }) {
            item.isEnabled = isMarkdown
            dlog("[Preview] updateMarkdownToolbarItem: found toolbar item, setting isEnabled=%d", isMarkdown)
            item.image = NSImage(
                systemSymbolName: isPreviewing ? "rectangle.split.2x1.fill" : "rectangle.split.2x1",
                accessibilityDescription: "Preview"
            )
        } else {
            dlog("[Preview] updateMarkdownToolbarItem: toolbar item NOT FOUND")
        }
    }

    @objc func globalSearchAction() {
        guard let window = editorWindow else { return }
        if !window.isVisible {
            windowWasVisible = true
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            updateDockVisibility()
        }

        let controller: GlobalSearchController
        if let existing = globalSearchController {
            controller = existing
        } else {
            controller = GlobalSearchController()
            controller.tabsProvider = {
                TabStore.shared.tabs.map { GlobalSearch.Source(id: $0.id, name: $0.name, content: $0.content) }
            }
            controller.onReveal = { [weak self] tabID, range in
                self?.editorCoordinator?.revealMatch(tabStoreID: tabID, range: range)
            }
            globalSearchController = controller
        }
        controller.toggle(over: window)
    }

    // MARK: - NSMenuDelegate

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === recentFilesMenu else { return }
        menu.removeAllItems()

        let recentURLs = NSDocumentController.shared.recentDocumentURLs
        if recentURLs.isEmpty {
            let emptyItem = NSMenuItem(title: String(localized: "statusbar.no_recent_files", defaultValue: "No recent files"), action: nil, keyEquivalent: "")
            emptyItem.isEnabled = false
            menu.addItem(emptyItem)
            return
        }

        for url in recentURLs {
            let item = NSMenuItem(title: url.path, action: #selector(openRecentFile(_:)), keyEquivalent: "")
            item.target = self
            item.toolTip = url.path
            item.representedObject = url
            menu.addItem(item)
        }

        menu.addItem(.separator())
        let clearItem = NSMenuItem(title: String(localized: "statusbar.clear_menu", defaultValue: "Clear menu"), action: #selector(clearRecentFiles), keyEquivalent: "")
        clearItem.target = self
        menu.addItem(clearItem)
    }

    @objc private func openRecentFile(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        showWindowAndOpen(url: url)
    }

    @objc private func clearRecentFiles() {
        NSDocumentController.shared.clearRecentDocuments(nil)
    }

    private static func characterForKeyCode(_ keyCode: UInt16) -> String? {
        let map: [UInt16: String] = [
            0: "a", 1: "s", 2: "d", 3: "f", 4: "h", 5: "g", 6: "z", 7: "x",
            8: "c", 9: "v", 11: "b", 12: "q", 13: "w", 14: "e", 15: "r",
            16: "y", 17: "t", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6",
            23: "5", 24: "=", 25: "9", 26: "7", 27: "-", 28: "8", 29: "0",
            30: "]", 31: "o", 32: "u", 33: "[", 34: "i", 35: "p", 37: "l",
            38: "j", 39: "'", 40: "k", 41: ";", 42: "\\", 43: ",", 44: "/",
            45: "n", 46: "m", 47: ".",
        ]
        return map[keyCode]
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(toggleLineNumbers) {
            menuItem.state = SettingsStore.shared.showLineNumbers ? .on : .off
        }
        if menuItem.action == #selector(toggleWordWrap) {
            menuItem.state = SettingsStore.shared.wordWrap ? .on : .off
        }
        if menuItem.action == #selector(togglePin) {
            menuItem.state = isPinned ? .on : .off
        }
        if menuItem.action == #selector(toggleOutline) {
            menuItem.state = fileBrowserSplitVC?.isOutlineVisible == true ? .on : .off
        }
        if menuItem.action == #selector(toggleFileBrowser) {
            menuItem.state = fileBrowserSplitVC?.isSidebarVisible == true ? .on : .off
        }
        if menuItem.action == #selector(toggleSourcePaneAction) {
            let tabID = currentSelectedTabID()
            let isPreviewing = tabID.flatMap { editorCoordinator?.isPreviewActive(for: $0) } ?? false
            let isCollapsed = tabID.flatMap { editorCoordinator?.isSourceCollapsed(for: $0) } ?? false
            menuItem.title = isCollapsed
                ? String(localized: "menu.view.show_source", defaultValue: "显示原稿")
                : String(localized: "menu.view.fold_source", defaultValue: "折叠原稿")
            menuItem.image = NSImage(
                systemSymbolName: isCollapsed ? "rectangle.righthalf.inset.fill" : "rectangle.lefthalf.inset.fill",
                accessibilityDescription: nil
            )
            return isPreviewing
        }
        if menuItem.action == #selector(togglePreviewAction) {
            let isMarkdown = editorCoordinator?.isCurrentTabMarkdown ?? false
            if isMarkdown, let tabID = currentSelectedTabID() {
                menuItem.state = editorCoordinator?.isPreviewActive(for: tabID) ?? false ? .on : .off
            } else {
                menuItem.state = .off
            }
            return isMarkdown
        }
        return true
    }

}
