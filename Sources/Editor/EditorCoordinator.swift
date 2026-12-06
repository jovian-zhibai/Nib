import Cocoa
import SwiftUI
import Bonsplit

@Observable
final class EditorCoordinator: BonsplitDelegate, @unchecked Sendable {
    let controller: BonsplitController
    private let tabStore = TabStore.shared
    private let fileWatcher = FileWatcher()

    private var tabIDMap: [UUID: TabID] = [:]
    private var reverseMap: [TabID: UUID] = [:]
    private var editorStates: [TabID: EditorState] = [:]
    private var isClosingConfirmedTab = false

    private var previousBonsplitTabID: TabID?
    private var isRestoringLayout = false
    private var settingsObserver: Any?
    private var fileDropObserver: Any?
    private var cloudMergeObserver: Any?
    private var editorFocusObserver: Any?

    private let previewManager = MarkdownPreviewManager()
    private var previewRevision = 0
    /// Tabs whose source pane is folded away so the preview gets the full width.
    /// Kept per tab: reading one document wants both panes, another wants only
    /// the rendered result.
    private var collapsedSourceTabs: Set<TabID> = []
    private var previewEditingTabs: Set<TabID> = []

    @MainActor
    init() {
        var config = BonsplitConfiguration.default
        config.allowSplits = true
        config.allowTabReordering = false
        config.allowCrossPaneTabMove = false
        config.contentViewLifecycle = .keepAllAlive
        config.allowCloseLastPane = false
        config.newTabPosition = .end
        config.appearance.tabBarHeight = 28

        controller = BonsplitController(configuration: config)

        // Remove Bonsplit's default "Welcome" tab
        for tabId in controller.allTabIds {
            _ = controller.closeTab(tabId)
        }

        controller.delegate = self

        applyBonsplitTheme()
        restoreSession()

        tabStore.onLanguageDetected = { [weak self] tabID, language in
            MainActor.assumeIsolated {
                guard let self, let bonsplitID = self.tabIDMap[tabID] else { return }
                self.highlighterForTab(bonsplitID)?.language = language

                if let state = self.editorStates[bonsplitID] {
                    EditorStateFactory.applySpellChecking(textView: state.textView, language: language)
                }

                self.previewManager.exitIfNotMarkdown(for: bonsplitID, language: language)

                self.postMarkdownState(for: bonsplitID)
            }
        }

        settingsObserver = NotificationCenter.default.addObserver(
            forName: .settingsChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                // A theme change is visible in every pane at once, and the
                // window chrome is recoloured by another observer of the same
                // notification. Deferring this pass by a runloop turn let the
                // chrome change while the editor still drew the old palette —
                // one window, two themes, for as long as nothing repainted.
                // Applying it in the same turn leaves AppKit a single flush, so
                // the switch is atomic. Everything else stays coalesced.
                if self.themeIsOutdated() {
                    self.applySettings()
                } else {
                    self.scheduleApplySettings()
                }
            }
        }

        fileDropObserver = NotificationCenter.default.addObserver(
            forName: EditorTextView.fileDropNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            MainActor.assumeIsolated {
                guard let urls = notification.userInfo?["urls"] as? [URL] else { return }
                for url in urls {
                    self?.openFile(url: url)
                }
            }
        }

        cloudMergeObserver = NotificationCenter.default.addObserver(
            forName: TabStore.cloudTabsMerged,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            MainActor.assumeIsolated {
                guard let result = notification.userInfo?["result"] as? TabStore.CloudMergeResult else { return }
                self?.handleCloudMerge(result)
            }
        }

        editorFocusObserver = NotificationCenter.default.addObserver(
            forName: EditorTextView.didReceiveClickNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            MainActor.assumeIsolated {
                guard let textView = notification.object as? EditorTextView else { return }
                self?.handleEditorFocused(textView)
            }
        }

        // Start sync engine if enabled (deferred so init completes first)
        DispatchQueue.main.async {
            CloudSyncEngine.shared.startIfEnabled()
        }
    }

    deinit {
        fileWatcher.stopAll()
        if let observer = settingsObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = fileDropObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = cloudMergeObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = editorFocusObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    // MARK: - Session restore

    @MainActor
    private func restoreSession() {
        let savedSelectedID = tabStore.selectedTabID

        isRestoringLayout = tabStore.savedLayout != nil
        let restorer = SessionRestorer(
            controller: controller,
            tabStore: tabStore,
            createEditorState: { [self] tab in self.createEditorState(for: tab) }
        )
        let result = restorer.restore()
        isRestoringLayout = false

        tabIDMap = result.tabIDMap
        reverseMap = result.reverseMap
        editorStates = result.editorStates
        refreshCSSTheme()

        // Restore the original selection
        tabStore.selectedTabID = savedSelectedID
        if let selectedID = savedSelectedID,
           let bonsplitID = tabIDMap[selectedID] {
            controller.selectTab(bonsplitID)
            previousBonsplitTabID = bonsplitID
        } else if let firstTab = tabStore.tabs.first,
                  let bonsplitID = tabIDMap[firstTab.id] {
            controller.selectTab(bonsplitID)
            previousBonsplitTabID = bonsplitID
        }

        restoreViewState()
    }

    // MARK: - Persisted view state

    /// Which tabs had their preview open and which had the source pane folded
    /// away, keyed by the store's stable tab id. Written on every toggle so a
    /// relaunch comes back with the same panes the user was looking at.
    private enum ViewStateKey {
        static let previewing = "previewingTabIDs"
        static let collapsedSource = "collapsedSourceTabIDs"
    }

    @MainActor
    private func persistViewState() {
        let defaults = UserDefaults.standard
        let previewing = previewManager.activeTabIDs.compactMap { reverseMap[$0]?.uuidString }
        let collapsed = collapsedSourceTabs.compactMap { reverseMap[$0]?.uuidString }
        defaults.set(previewing, forKey: ViewStateKey.previewing)
        defaults.set(collapsed, forKey: ViewStateKey.collapsedSource)
    }

    /// Which panes a restored session should re-open.
    ///
    /// A preview only comes back while the tab is still Markdown — a file
    /// renamed to something else must not get one — and the folded source pane
    /// only comes back alongside an open preview, since there is nothing to
    /// fold to otherwise.
    struct RestoredPane: Equatable {
        let tabID: UUID
        let collapsedSource: Bool
    }

    static func restorablePanes(
        tabs: [(id: UUID, language: String?)],
        previewing: Set<String>,
        collapsed: Set<String>
    ) -> [RestoredPane] {
        tabs.compactMap { tab in
            let key = tab.id.uuidString
            guard previewing.contains(key), tab.language == "markdown" else { return nil }
            return RestoredPane(tabID: tab.id, collapsedSource: collapsed.contains(key))
        }
    }

    /// Re-opens the previews that were showing when the app last quit.
    @MainActor
    private func restoreViewState() {
        let defaults = UserDefaults.standard
        let previewingIDs = Set(defaults.stringArray(forKey: ViewStateKey.previewing) ?? [])
        let collapsedIDs = Set(defaults.stringArray(forKey: ViewStateKey.collapsedSource) ?? [])
        guard !previewingIDs.isEmpty || !collapsedIDs.isEmpty else { return }

        let candidates = tabStore.tabs.map { tab -> (id: UUID, language: String?) in
            let language = tabIDMap[tab.id].flatMap { highlighterForTab($0)?.language }
            return (id: tab.id, language: language)
        }
        for pane in Self.restorablePanes(tabs: candidates, previewing: previewingIDs, collapsed: collapsedIDs) {
            guard let tab = tabStore.tabs.first(where: { $0.id == pane.tabID }),
                  let bonsplitID = tabIDMap[pane.tabID]
            else { continue }
            previewManager.toggle(
                for: bonsplitID,
                language: "markdown",
                content: tab.content,
                fileURL: tab.fileURL,
                theme: cssTheme
            )
            if previewManager.isActive(for: bonsplitID), pane.collapsedSource {
                collapsedSourceTabs.insert(bonsplitID)
            }
        }
        previewRevision += 1
        // Rewrite the list so tabs closed since the last quit drop out of it.
        persistViewState()
    }

    // MARK: - Editor state factory

    @MainActor
    private func createEditorState(for tab: TabData) -> EditorState {
        let state = EditorStateFactory.create(for: tab)
        wireUpTextChanges(textView: state.textView, tabID: tab.id)
        if let fileURL = tab.fileURL {
            startWatching(url: fileURL, tabID: tab.id)
        }
        return state
    }

    /// Pending autosaves, one per tab, so a burst of keystrokes collapses into
    /// a single write and switching tabs does not cancel someone else's save.
    private var autoSaveWork: [UUID: DispatchWorkItem] = [:]

    /// Writes a file-backed tab back to disk once typing pauses. Tabs that were
    /// never saved have no URL, so they are skipped rather than prompting.
    @MainActor
    private func scheduleAutoSave(tabID: UUID) {
        guard SettingsStore.shared.autoSave,
              let tab = tabStore.tabs.first(where: { $0.id == tabID }),
              tab.fileURL != nil
        else { return }

        autoSaveWork[tabID]?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self,
                  let current = self.tabStore.tabs.first(where: { $0.id == tabID }),
                  current.isDirty,
                  current.fileURL != nil
            else { return }
            if self.tabStore.saveFile(id: tabID),
               let bonsplitID = self.tabIDMap[tabID] {
                self.controller.updateTab(bonsplitID, title: current.name, isDirty: false)
            }
        }
        autoSaveWork[tabID] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: work)
    }

    static let textContentChanged = Notification.Name("EditorCoordinatorTextContentChanged")

    /// Fires when the tab in front changes, so window chrome (the workspace
    /// switch in the title bar, the status bar) can follow along without
    /// polling the split-view controller.
    static let activeTabChanged = Notification.Name("EditorCoordinatorActiveTabChanged")

    /// Which half of the window is in front. The clipboard is a sibling
    /// workspace, not a tab, so this cannot be derived from the tab selection.
    private(set) var workspaceShowsClipboard = false

    /// True while the clipboard workspace is showing.
    var isClipboardActive: Bool { workspaceShowsClipboard }

    /// Swaps the window between the documents and the clipboard. Posted through
    /// the same notification the tab bar uses, so the mode switch and the status
    /// bar follow without knowing about each other.
    @MainActor
    func setWorkspace(showsClipboard: Bool) {
        guard workspaceShowsClipboard != showsClipboard else { return }
        workspaceShowsClipboard = showsClipboard
        if showsClipboard {
            saveActiveTabCursor()
            NotificationCenter.default.post(name: ClipboardStore.clipboardTabSelectedNotification, object: nil)
        }
        NotificationCenter.default.post(name: Self.activeTabChanged, object: nil)
    }

    @MainActor
    private func wireUpTextChanges(textView: EditorTextView, tabID: UUID) {
        textView.onTextChange = { [weak self] text in
            guard let self else { return }
            guard let tabIndex = self.tabStore.tabs.firstIndex(where: { $0.id == tabID }) else { return }

            let oldName = self.tabStore.tabs[tabIndex].name
            let oldDirty = self.tabStore.tabs[tabIndex].isDirty

            self.tabStore.updateContent(id: tabID, content: text)
            self.scheduleAutoSave(tabID: tabID)

            if let bonsplitID = self.tabIDMap[tabID] {
                let tab = self.tabStore.tabs[tabIndex]
                // Only update Bonsplit tab bar when visible properties changed
                if tab.name != oldName || tab.isDirty != oldDirty {
                    self.controller.updateTab(bonsplitID, title: tab.name, isDirty: tab.isDirty)
                }
                self.highlighterForTab(bonsplitID)?.language = tab.language
                self.previewManager.scheduleUpdate(
                    for: bonsplitID,
                    content: tab.content,
                    fileURL: tab.fileURL,
                    theme: self.cssTheme
                ) { [weak self] in self?.previewRevision += 1 }
            }

            NotificationCenter.default.post(name: Self.textContentChanged, object: nil)
        }

        textView.imagePasteHandler = { [weak self] image in
            MainActor.assumeIsolated {
                self?.handleImagePaste(image, textView: textView, tabID: tabID) ?? false
            }
        }
    }

    /// Saves a pasted image next to the current file and inserts Markdown syntax
    /// `![](images/xxx.png)` at the cursor. If the tab has no file yet, prompts to
    /// save first and retries on completion.
    ///
    /// - Returns: `true` when the paste was handled (image saved / prompt shown).
    @MainActor
    private func handleImagePaste(_ image: NSImage, textView: EditorTextView, tabID: UUID, retryCount: Int = 0) -> Bool {
        guard let index = tabStore.tabs.firstIndex(where: { $0.id == tabID }) else {
            dlog("[PasteImage] FAILED: tab \(tabID) not found in store")
            return false
        }
        let tab = tabStore.tabs[index]
        dlog("[PasteImage] start: tab=%@ fileURL=%@", tab.name, tab.fileURL?.path ?? "nil")

        guard tab.fileURL != nil else {
            guard retryCount < 1 else {
                dlog("[PasteImage] max retries reached, giving up")
                return true
            }
            dlog("[PasteImage] no file URL — showing save prompt")
            let alert = NSAlert()
            alert.messageText = String(localized: "alert.save_for_paste_image.title", defaultValue: "Save the file first")
            alert.informativeText = String(localized: "alert.save_for_paste_image.message", defaultValue: "This tab is not saved as a file yet. Images are stored next to the Markdown file, so save it first, then paste again.")
            alert.addButton(withTitle: String(localized: "alert.save_for_paste_image.save", defaultValue: "Save"))
            alert.addButton(withTitle: String(localized: "alert.save_for_paste_image.cancel", defaultValue: "Cancel"))
            alert.alertStyle = .informational

            let response = alert.runModal()
            dlog("[PasteImage] save prompt response=\(response.rawValue)")
            guard response == .alertFirstButtonReturn else { return true }

            // Default the save panel to the folder open in the sidebar when possible
            let directory = FileTreeStore.shared.rootURL
            let saved = tabStore.saveFile(id: tabID, directoryURL: directory)
            dlog("[PasteImage] saveFile returned \(saved)")
            if saved {
                // Refresh the tab bar title and start watching the now-saved file,
                // then retry the paste once.
                if let bonsplitID = tabIDMap[tabID],
                   let updatedTab = tabStore.tabs.first(where: { $0.id == tabID }) {
                    controller.updateTab(bonsplitID, title: updatedTab.name, isDirty: updatedTab.isDirty)
                    if let fileURL = updatedTab.fileURL {
                        startWatching(url: fileURL, tabID: tabID)
                    }
                }
                return handleImagePaste(image, textView: textView, tabID: tabID, retryCount: retryCount + 1)
            }
            return true
        }

        guard let fileURL = tab.fileURL else { return false }
        dlog("[PasteImage] saving to dir: \(fileURL.deletingLastPathComponent().path)")

        let imagesDir = fileURL.deletingLastPathComponent().appendingPathComponent("images", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: imagesDir, withIntermediateDirectories: true)
        } catch {
            dlog("[PasteImage] FAILED to create images dir: \(error)")
            showImageSaveError(title: String(localized: "alert.paste_image_failed.title", defaultValue: "Couldn't save the image"), message: String(localized: "alert.paste_image_failed.dir", defaultValue: "The folder “images” couldn't be created next to “\(fileURL.lastPathComponent)”. Check that the file's folder is readable."))
            return true
        }

        let filename = "\(Int(Date().timeIntervalSince1970)).png"
        let targetURL = imagesDir.appendingPathComponent(filename)

        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let imageData = rep.representation(using: .png, properties: [:]) else {
            dlog("[PasteImage] FAILED to encode image as PNG")
            showImageSaveError(title: String(localized: "alert.paste_image_failed.title", defaultValue: "Couldn't save the image"), message: String(localized: "alert.paste_image_failed.encode", defaultValue: "The image could not be converted to PNG."))
            return true
        }
        do {
            try imageData.write(to: targetURL)
        } catch {
            dlog("[PasteImage] FAILED to write image: \(error)")
            showImageSaveError(title: String(localized: "alert.paste_image_failed.title", defaultValue: "Couldn't save the image"), message: String(localized: "alert.paste_image_failed.write", defaultValue: "The image couldn't be written to “\(targetURL.path)”. Check that the folder is writable."))
            return true
        }

        let markdown = "![\(filename)](images/\(filename))"
        textView.insertText(markdown, replacementRange: textView.selectedRange())
        dlog("[PasteImage] OK inserted '\(markdown)' → \(targetURL.path)")
        return true
    }

    private func showImageSaveError(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .critical
        alert.addButton(withTitle: String(localized: "alert.paste_image_failed.ok", defaultValue: "OK"))
        alert.runModal()
    }

    // MARK: - Lookup helpers

    func editorState(for bonsplitTabID: TabID) -> EditorState? {
        editorStates[bonsplitTabID]
    }

    private func highlighterForTab(_ bonsplitID: TabID) -> SyntaxHighlightCoordinator? {
        editorStates[bonsplitID]?.highlightCoordinator
    }

    @MainActor
    func activeTextView() -> EditorTextView? {
        guard let focusedPaneId = controller.focusedPaneId,
              let selectedTab = controller.selectedTab(inPane: focusedPaneId),
              let state = editorStates[selectedTab.id] else { return nil }
        return state.textView
    }

    @MainActor
    func activeTextContent() -> String? {
        guard let focusedPaneId = controller.focusedPaneId,
              let selectedTab = controller.selectedTab(inPane: focusedPaneId),
              let tabStoreID = reverseMap[selectedTab.id],
              let tab = tabStore.tabs.first(where: { $0.id == tabStoreID })
        else { return nil }
        return tab.content
    }

    @MainActor
    func activeLanguage() -> String? {
        guard let focusedPaneId = controller.focusedPaneId,
              let selectedTab = controller.selectedTab(inPane: focusedPaneId),
              let state = editorStates[selectedTab.id]
        else { return nil }
        return state.highlightCoordinator.language
    }

    @MainActor
    func activeEditorState() -> EditorState? {
        guard let focusedPaneId = controller.focusedPaneId,
              let selectedTab = controller.selectedTab(inPane: focusedPaneId),
              let state = editorStates[selectedTab.id]
        else { return nil }
        return state
    }

    /// Handles an image pasted via the global Cmd+V monitor, targeting the
    /// currently focused editor tab.
    ///
    /// - Returns: `true` when the paste was consumed (image saved / prompt shown).
    @MainActor
    func handlePastedImage(_ image: NSImage) -> Bool {
        guard let focusedPaneId = controller.focusedPaneId,
              let selectedTab = controller.selectedTab(inPane: focusedPaneId),
              let tabStoreID = reverseMap[selectedTab.id],
              let state = editorStates[selectedTab.id]
        else {
            dlog("[PasteImage] handlePastedImage: no active editor tab")
            return false
        }
        return handleImagePaste(image, textView: state.textView, tabID: tabStoreID)
    }

    // MARK: - Markdown preview

    static let markdownStateChanged = Notification.Name("EditorCoordinatorMarkdownStateChanged")
    /// Posted when the source pane is folded/unfolded, so the toolbar can redraw
    /// its icon even when the change came from the in-window strip.
    static let sourcePaneStateChanged = Notification.Name("EditorCoordinatorSourcePaneStateChanged")

    @MainActor
    var isCurrentTabMarkdown: Bool {
        guard let focusedPaneId = controller.focusedPaneId,
              let selectedTab = controller.selectedTab(inPane: focusedPaneId) else { return false }
        return highlighterForTab(selectedTab.id)?.language == "markdown"
    }

    func isPreviewActive(for bonsplitTabID: TabID) -> Bool {
        _ = previewRevision
        return previewManager.isActive(for: bonsplitTabID)
    }

    /// True when the rendered document itself accepts typing for this tab.
    func isPreviewEditing(for bonsplitTabID: TabID) -> Bool {
        _ = previewRevision
        return previewEditingTabs.contains(bonsplitTabID)
    }

    /// Turns the preview into an editor (or back into a read-only view).
    @MainActor
    func togglePreviewEditing() {
        guard let focusedPaneId = controller.focusedPaneId,
              let selectedTab = controller.selectedTab(inPane: focusedPaneId) else { return }
        guard previewManager.isActive(for: selectedTab.id) else {
            NSSound.beep()
            return
        }
        if previewEditingTabs.contains(selectedTab.id) {
            previewEditingTabs.remove(selectedTab.id)
        } else {
            previewEditingTabs.insert(selectedTab.id)
        }
        // Drive the web view directly: relying on SwiftUI to re-run updateNSView
        // with the new flag did not reach the page.
        let editing = previewEditingTabs.contains(selectedTab.id)
        // Bonsplit keeps tab content alive, so SwiftUI does not necessarily
        // re-run updateNSView with the new flag. Push it at the page directly,
        // retrying once the preview's web view exists.
        for delay in [0.0, 0.25, 0.8] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                MarkdownPreviewScroller.shared.visibleWebView()?
                    .evaluateJavaScript("window.__nibSetEditable && window.__nibSetEditable(\(editing));")
            }
        }
        previewRevision += 1
    }

    func previewHTML(for bonsplitTabID: TabID) -> String? {
        _ = previewRevision
        return previewManager.html(for: bonsplitTabID)
    }

    // MARK: - Folding the source pane

    func isSourceCollapsed(for bonsplitTabID: TabID) -> Bool {
        _ = previewRevision
        return collapsedSourceTabs.contains(bonsplitTabID)
    }

    /// Folds or unfolds the source pane of the tab in front. Only meaningful
    /// while the preview is open — with no preview there is nothing to fold *to*.
    @MainActor
    func toggleSourcePane() {
        guard let focused = controller.focusedPaneId,
              let tab = controller.selectedTab(inPane: focused),
              previewManager.isActive(for: tab.id) else { return }
        setSourceCollapsed(!collapsedSourceTabs.contains(tab.id), for: tab.id)
    }

    @MainActor
    func setSourceCollapsed(_ collapsed: Bool, for bonsplitTabID: TabID) {
        if collapsed {
            collapsedSourceTabs.insert(bonsplitTabID)
        } else {
            collapsedSourceTabs.remove(bonsplitTabID)
        }
        persistViewState()
        previewRevision += 1
        NotificationCenter.default.post(name: Self.sourcePaneStateChanged, object: nil)
    }

    @MainActor
    func togglePreview() {
        guard let focusedPaneId = controller.focusedPaneId,
              let selectedTab = controller.selectedTab(inPane: focusedPaneId) else {
            dlog("[Preview] togglePreview: no focused pane or clipboard tab")
            return
        }

        guard let tabStoreID = reverseMap[selectedTab.id],
              let tab = tabStore.tabs.first(where: { $0.id == tabStoreID }) else {
            dlog("[Preview] togglePreview: tab not found in store")
            return
        }

        let lang = highlighterForTab(selectedTab.id)?.language
        dlog("[Preview] togglePreview: tab=%@, language=%@", tab.name, lang ?? "nil")

        previewManager.toggle(
            for: selectedTab.id,
            language: lang,
            content: tab.content,
            fileURL: tab.fileURL,
            theme: cssTheme
        )
        // A closed preview cannot be edited in place any more.
        if !previewManager.isActive(for: selectedTab.id) {
            previewEditingTabs.remove(selectedTab.id)
        }
        persistViewState()
        previewRevision += 1

        postMarkdownState(for: selectedTab.id)
    }

    /// Refreshes everything that depends on *which* tab is currently in front.
    ///
    /// Bonsplit only calls `didSelectTab` when the selection is changed through
    /// its public API. A click on the tab bar goes straight to its internal
    /// controller, so the delegate never fires and the outline sidebar would
    /// keep showing the previous document. SwiftUI does observe the selection
    /// change, so the views call this instead.
    @MainActor
    func syncActiveTabState() {
        // The pane focus may still be moving from the old pane to the new one,
        // so refresh now and once more after AppKit finishes the switch.
        NotificationCenter.default.post(name: Self.textContentChanged, object: nil)

        // A tab that was hidden when the theme changed skipped its highlight
        // pass; showing it is the moment to catch up. The call is a no-op when
        // nothing changed, so this costs nothing on an ordinary tab switch.
        if let focused = controller.focusedPaneId,
           let selected = controller.selectedTab(inPane: focused) {
            highlighterForTab(selected.id)?.prepareForDisplay()
        }

        NotificationCenter.default.post(name: Self.activeTabChanged, object: nil)

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            NotificationCenter.default.post(name: Self.textContentChanged, object: nil)
            NotificationCenter.default.post(name: Self.activeTabChanged, object: nil)
            if let focused = self.controller.focusedPaneId,
               let selected = self.controller.selectedTab(inPane: focused) {
                self.postMarkdownState(for: selected.id)
            }
        }
    }

    func postMarkdownState(for bonsplitTabID: TabID) {
        let isMarkdown = highlighterForTab(bonsplitTabID)?.language == "markdown"
        let isPreviewing = previewManager.isActive(for: bonsplitTabID)
        dlog("[Preview] postMarkdownState isMarkdown=%d isPreviewing=%d", isMarkdown, isPreviewing)
        NotificationCenter.default.post(
            name: Self.markdownStateChanged,
            object: nil,
            userInfo: ["isMarkdown": isMarkdown, "isPreviewing": isPreviewing]
        )
    }

    // MARK: - Editor focus → pane focus

    @MainActor
    private func handleEditorFocused(_ textView: EditorTextView) {
        // Find which Bonsplit tab owns this text view
        guard let bonsplitTabID = editorStates.first(where: { $0.value.textView === textView })?.key else { return }

        // Find which pane contains that tab
        for paneID in controller.allPaneIds {
            let paneTabs = controller.tabs(inPane: paneID)
            if paneTabs.contains(where: { $0.id == bonsplitTabID }) {
                if controller.focusedPaneId != paneID {
                    controller.focusPane(paneID)
                }
                return
            }
        }
    }

    // MARK: - Public actions (menu/toolbar)

    @MainActor
    func newTab() {
        saveCursorForSelectedTab()
        tabStore.addNewTab()
        guard let newTab = tabStore.tabs.last else { return }
        if let bonsplitTabID = controller.createTab(
            title: newTab.name,
            icon: nil,
            isDirty: newTab.isDirty
        ) {
            tabIDMap[newTab.id] = bonsplitTabID
            reverseMap[bonsplitTabID] = newTab.id
            editorStates[bonsplitTabID] = createEditorState(for: newTab)
            controller.selectTab(bonsplitTabID)
        }
    }

    @MainActor
    func openFile() {
        saveCursorForSelectedTab()

        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false

        guard panel.runModal() == .OK else { return }

        for url in panel.urls {
            openFile(url: url)
        }
    }

    @MainActor
    func openFile(url: URL) {
        // Check if already open
        if let existing = tabStore.tabs.first(where: { $0.fileURL == url }) {
            if let bonsplitID = tabIDMap[existing.id] {
                controller.selectTab(bonsplitID)
            }
            NSDocumentController.shared.noteNewRecentDocumentURL(url)
            return
        }

        let scoped = url.startAccessingSecurityScopedResource()
        tabStore.openFile(url: url)
        guard let newTab = tabStore.tabs.last else { return }
        if scoped, newTab.fileURL == url {
            // Register ownership so closeTab balances the scope – stopping an
            // unowned scope is a programmer error
            tabStore.adoptScopedAccess(id: newTab.id)
        }
        if let bonsplitTabID = controller.createTab(
            title: newTab.name,
            icon: nil,
            isDirty: newTab.isDirty
        ) {
            tabIDMap[newTab.id] = bonsplitTabID
            reverseMap[bonsplitTabID] = newTab.id
            editorStates[bonsplitTabID] = createEditorState(for: newTab)
            controller.selectTab(bonsplitTabID)
            postMarkdownState(for: bonsplitTabID)
        }
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
    }

    @MainActor
    func saveFile() {
        guard let selectedTabStoreID = selectedTabStoreID() else { return }
        tabStore.saveFile(id: selectedTabStoreID)
        if let bonsplitID = tabIDMap[selectedTabStoreID],
           let tab = tabStore.tabs.first(where: { $0.id == selectedTabStoreID }) {
            controller.updateTab(bonsplitID, title: tab.name, isDirty: tab.isDirty)
        }
    }

    @MainActor
    func saveFileAs() {
        guard let selectedTabStoreID = selectedTabStoreID() else { return }
        let hadFile = tabStore.tabs.first(where: { $0.id == selectedTabStoreID })?.fileURL != nil
        tabStore.saveFileAs(id: selectedTabStoreID)
        if let bonsplitID = tabIDMap[selectedTabStoreID],
           let tab = tabStore.tabs.first(where: { $0.id == selectedTabStoreID }) {
            controller.updateTab(bonsplitID, title: tab.name, isDirty: tab.isDirty)
            if !hadFile, let fileURL = tab.fileURL {
                startWatching(url: fileURL, tabID: selectedTabStoreID)
            }
        }
    }

    @MainActor
    func closeCurrentTab() {
        guard let focusedPaneId = controller.focusedPaneId,
              let selectedTab = controller.selectedTab(inPane: focusedPaneId) else { return }

        guard let tabStoreID = reverseMap[selectedTab.id],
              let tab = tabStore.tabs.first(where: { $0.id == tabStoreID }) else { return }

        if !confirmCloseTab(tab) { return }

        saveCursorForSelectedTab()
        isClosingConfirmedTab = true
        _ = controller.closeTab(selectedTab.id)
        isClosingConfirmedTab = false
    }

    @MainActor
    func selectNextTab() {
        controller.selectNextTab()
    }

    @MainActor
    func selectPreviousTab() {
        controller.selectPreviousTab()
    }

    @MainActor
    func splitRight() {
        controller.splitPane(orientation: .horizontal)
    }

    @MainActor
    func splitDown() {
        controller.splitPane(orientation: .vertical)
    }

    @MainActor
    func selectTab(atIndex index: Int) {
        guard let focusedPaneId = controller.focusedPaneId else { return }
        let tabs = controller.tabs(inPane: focusedPaneId)
        guard index >= 0, index < tabs.count else { return }
        controller.selectTab(tabs[index].id)
    }

    @MainActor
    func selectClipboardTab() {
        // No entry point leads here while the manager is off — the toolbar
        // switch, the palette command and the hotkey are all gone or guarded —
        // but a stale call must not resurrect an empty workspace either.
        guard SettingsStore.shared.clipboardEnabled else { return }
        setWorkspace(showsClipboard: true)
    }

    /// Selects a document tab by its TabStore id (used by the command palette).
    @MainActor
    func selectTab(storeID: UUID) {
        guard let bonsplitID = tabIDMap[storeID] else { return }
        controller.selectTab(bonsplitID)
    }

    /// Switches back from the clipboard workspace to the documents.
    @MainActor
    func selectFirstDocumentTab() {
        setWorkspace(showsClipboard: false)
    }

    /// Diagnostics only: a compact snapshot of the states the toolbar and menus
    /// are supposed to change.
    @MainActor
    func debugState() -> [String: Any] {
        var result: [String: Any] = [
            "tabs": tabStore.tabs.count,
            "clipboardWorkspace": workspaceShowsClipboard,
            "selection": tabStore.selectedTabID?.uuidString ?? "-"
        ]
        if let focused = controller.focusedPaneId,
           let tab = controller.selectedTab(inPane: focused) {
            result["preview"] = previewManager.isActive(for: tab.id)
            result["sourceCollapsed"] = collapsedSourceTabs.contains(tab.id)
            result["editing"] = previewEditingTabs.contains(tab.id)
        }
        return result
    }

    /// Diagnostics only: preview on, editing off.
    @MainActor
    func debugEnsurePreview() {
        guard let focused = controller.focusedPaneId,
              let tab = controller.selectedTab(inPane: focused) else { return }
        if !previewManager.isActive(for: tab.id) { togglePreview() }
    }

    /// Diagnostics only: reproduce an outline click on the nth heading.
    /// Returns the heading's character offset in the source.
    @MainActor
    func debugJumpToHeading(ordinal: Int) -> Int? {
        guard let focused = controller.focusedPaneId,
              let tab = controller.selectedTab(inPane: focused),
              let state = editorStates[tab.id] else { return nil }

        let text = state.textView.string as NSString
        var found = 0
        var location = 0
        var lineStart = 0
        while lineStart < text.length {
            var lineEnd = 0
            var contentsEnd = 0
            text.getLineStart(nil, end: &lineEnd, contentsEnd: &contentsEnd, for: NSRange(location: lineStart, length: 0))
            let line = text.substring(with: NSRange(location: lineStart, length: contentsEnd - lineStart))
            if line.hasPrefix("#") {
                if found == ordinal {
                    location = lineStart
                    break
                }
                found += 1
            }
            lineStart = lineEnd
        }
        guard location > 0 || found == ordinal else { return nil }

        let range = NSRange(location: location, length: 0)
        state.textView.setSelectedRange(range)
        MarkdownSyncBridge.scrollEditor(state.textView, in: state.scrollView, to: location)
        debugLastEditorOffsetAfterScroll = MarkdownSyncBridge.topCharacterOffset(
            in: state.textView, scrollView: state.scrollView
        )
        MarkdownPreviewScroller.shared.scrollToHeading(ordinal)
        return location
    }

    /// Diagnostics only: where the editor landed right after scrollRangeToVisible.
    var debugLastEditorOffsetAfterScroll: Int = -1

    /// Diagnostics only: the character offset at the top of the editor.
    @MainActor
    func debugEditorTopOffset() -> Int {
        guard let focused = controller.focusedPaneId,
              let tab = controller.selectedTab(inPane: focused),
              let state = editorStates[tab.id] else { return -1 }
        return MarkdownSyncBridge.topCharacterOffset(in: state.textView, scrollView: state.scrollView)
    }

    /// Diagnostics only: force preview + in-place editing on for the tab in front,
    /// without toggling either one off if it is already on.
    @MainActor
    func debugEnsurePreviewAndEditing() {
        guard let focused = controller.focusedPaneId,
              let tab = controller.selectedTab(inPane: focused) else { return }
        if !previewManager.isActive(for: tab.id) {
            togglePreview()
        }
        if !previewEditingTabs.contains(tab.id) {
            togglePreviewEditing()
        }
    }

    /// Diagnostics only: the Markdown of the tab in front.
    @MainActor
    func debugActiveText() -> String {
        guard let focused = controller.focusedPaneId,
              let tab = controller.selectedTab(inPane: focused),
              let storeID = reverseMap[tab.id],
              let entry = tabStore.tabs.first(where: { $0.id == storeID })
        else { return "" }
        return entry.content
    }

    /// Returns first responder to the visible editor. Needed after the clipboard
    /// workspace is swapped out, because nothing in the split view changed.
    @MainActor
    func focusActiveEditor() {
        guard let pane = controller.focusedPaneId,
              let tab = controller.selectedTab(inPane: pane),
              let state = editorStates[tab.id] else { return }
        state.textView.window?.makeFirstResponder(state.textView)
    }

    /// Switches to the tab and selects + scrolls to the given content range (global search).
    @MainActor
    func revealMatch(tabStoreID: UUID, range: NSRange) {
        guard let bonsplitID = tabIDMap[tabStoreID] else { return }
        controller.selectTab(bonsplitID)
        guard let state = editorStates[bonsplitID] else { return }

        let textView = state.textView
        let length = (textView.string as NSString).length
        let location = min(range.location, length)
        let clamped = NSRange(location: location, length: min(range.length, length - location))

        textView.setSelectedRange(clamped)
        textView.scrollRangeToVisible(clamped)
        textView.window?.makeFirstResponder(textView)
    }

    // MARK: - BonsplitDelegate

    func splitTabBar(
        _ controller: BonsplitController,
        shouldCloseTab tab: Bonsplit.Tab,
        inPane pane: PaneID
    ) -> Bool {
        if isClosingConfirmedTab { return true }

        guard let tabStoreID = reverseMap[tab.id],
              let tabData = tabStore.tabs.first(where: { $0.id == tabStoreID }) else {
            return true
        }
        return confirmCloseTab(tabData)
    }

    func splitTabBar(
        _ controller: BonsplitController,
        didSelectTab tab: Bonsplit.Tab,
        inPane pane: PaneID
    ) {
        MainActor.assumeIsolated {
            // Save cursor for previously selected tab and resign its first responder
            if let prevID = previousBonsplitTabID,
               let prevState = editorStates[prevID] {
                if let tabStoreID = reverseMap[prevID] {
                    tabStore.updateCursorPosition(id: tabStoreID, position: prevState.textView.selectedRange().location)
                }
                prevState.textView.window?.makeFirstResponder(nil)
            }

            previousBonsplitTabID = tab.id

            // Update TabStore selection
            if let tabStoreID = reverseMap[tab.id] {
                tabStore.selectedTabID = tabStoreID
            }

            // Markdown toolbar state is handled by BonsplitRootView.onChange(of: isSelected)
            // since this delegate only fires for programmatic selectTab() calls, not user clicks.

            // First responder is handled by EditorContentView.updateNSView
            // when isSelected changes, ensuring correct SwiftUI timing

            // Notify outline that the active tab has changed
            NotificationCenter.default.post(name: Self.textContentChanged, object: nil)
        }
    }

    func splitTabBar(
        _ controller: BonsplitController,
        didCloseTab tabId: TabID,
        fromPane pane: PaneID
    ) {
        guard let tabStoreID = reverseMap[tabId] else { return }
        if let fileURL = tabStore.tabs.first(where: { $0.id == tabStoreID })?.fileURL {
            fileWatcher.stop(url: fileURL)
        }
        editorStates.removeValue(forKey: tabId)
        previewManager.removeTab(tabId)
        collapsedSourceTabs.remove(tabId)
        previewEditingTabs.remove(tabId)
        tabIDMap.removeValue(forKey: tabStoreID)
        reverseMap.removeValue(forKey: tabId)
        tabStore.closeTab(id: tabStoreID)

        // Refresh outline: either the next tab becomes active (didSelectTab also
        // posts this), or nothing is selected and the outline should clear.
        NotificationCenter.default.post(name: Self.textContentChanged, object: nil)
    }

    func splitTabBar(
        _ controller: BonsplitController,
        didSplitPane originalPane: PaneID,
        newPane: PaneID,
        orientation: SplitOrientation
    ) {
        MainActor.assumeIsolated {
            guard !isRestoringLayout else { return }

            // New panes must never be empty — create an untitled tab
            tabStore.addNewTab()
            guard let newTab = tabStore.tabs.last else { return }
            if let bonsplitTabID = controller.createTab(
                title: newTab.name,
                icon: nil,
                isDirty: newTab.isDirty,
                inPane: newPane
            ) {
                tabIDMap[newTab.id] = bonsplitTabID
                reverseMap[bonsplitTabID] = newTab.id
                editorStates[bonsplitTabID] = createEditorState(for: newTab)
                controller.selectTab(bonsplitTabID)

                // The new text view isn't in the window yet; defer first responder
                let newState = editorStates[bonsplitTabID]
                DispatchQueue.main.async {
                    newState?.textView.window?.makeFirstResponder(newState?.textView)
                }
            }
        }
    }

    func splitTabBar(
        _ controller: BonsplitController,
        didMoveTab tab: Bonsplit.Tab,
        fromPane source: PaneID,
        toPane destination: PaneID
    ) {
        // Bonsplit handles the visual reorder; just persist if needed
        tabStore.scheduleSave()
    }

    func splitTabBar(
        _ controller: BonsplitController,
        didDoubleClickTabBarInPane pane: PaneID
    ) {
        MainActor.assumeIsolated {
            newTab()
        }
    }

    func splitTabBar(
        _ controller: BonsplitController,
        contextMenuItemsForTab tab: Bonsplit.Tab,
        inPane pane: PaneID
    ) -> [TabContextMenuItem] {
        guard let tabStoreID = reverseMap[tab.id],
              let tabData = tabStore.tabs.first(where: { $0.id == tabStoreID }) else { return [] }

        var items: [TabContextMenuItem] = []

        let hasFile = tabData.fileURL != nil

        items.append(TabContextMenuItem(title: String(localized: "context_menu.copy_path", defaultValue: "Copy path"), icon: "doc.on.doc", isEnabled: hasFile) {
            if let url = tabData.fileURL {
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                pasteboard.setString(url.path, forType: .string)
            }
        })

        items.append(TabContextMenuItem(title: String(localized: "context_menu.reveal_in_finder", defaultValue: "Reveal in Finder"), icon: "folder", isEnabled: hasFile) {
            if let url = tabData.fileURL {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        })

        let isPlainText = tabData.language == "plain" && tabData.languageLocked
        items.append(TabContextMenuItem(title: String(localized: "context_menu.plain_text", defaultValue: "Force plain text"), isChecked: isPlainText) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if isPlainText {
                    self.tabStore.unlockLanguage(id: tabStoreID)
                } else {
                    self.tabStore.updateLanguage(id: tabStoreID, language: "plain")
                    guard let bonsplitID = self.tabIDMap[tabStoreID] else { return }
                    self.highlighterForTab(bonsplitID)?.language = "plain"
                    if let state = self.editorStates[bonsplitID] {
                        EditorStateFactory.applySpellChecking(textView: state.textView, language: "plain")
                    }
                    self.previewManager.exitIfNotMarkdown(for: bonsplitID, language: "plain")
                    self.postMarkdownState(for: bonsplitID)
                }
            }
        })

        if tab.isPinned {
            items.append(TabContextMenuItem(title: String(localized: "context_menu.unpin_tab", defaultValue: "Unpin tab"), icon: "pin.slash") { [weak self] in
                MainActor.assumeIsolated {
                    self?.controller.updateTab(tab.id, isPinned: false)
                    self?.updatePinnedState(bonsplitTabID: tab.id, isPinned: false)
                }
            })
        } else {
            items.append(TabContextMenuItem(title: String(localized: "context_menu.pin_tab", defaultValue: "Pin tab"), icon: "pin") { [weak self] in
                MainActor.assumeIsolated {
                    self?.controller.updateTab(tab.id, isPinned: true)
                    self?.updatePinnedState(bonsplitTabID: tab.id, isPinned: true)
                }
            })
        }

        appendStats(for: tabData, to: &items)

        return items
    }

    /// Appends a non-interactive statistics section. Prose tabs (plain text, markdown) show
    /// word/sentence/paragraph counts and reading time; code tabs show only line and character
    /// counts, since prose metrics are meaningless for source.
    private func appendStats(for tab: TabData, to items: inout [TabContextMenuItem]) {
        let stats = TabStats.compute(content: tab.content)
        let isProse = tab.language == "plain" || tab.language == "markdown"

        items.append(.separator)
        items.append(.info(
            String(localized: "tab.stats.format", defaultValue: "Format: \(TabStats.displayName(forLanguage: tab.language))"),
            icon: "doc.text"
        ))

        if isProse {
            items.append(.info(
                String(localized: "tab.stats.words", defaultValue: "Words: \(stats.words.formatted())"),
                icon: "textformat"
            ))
            items.append(.info(
                String(localized: "tab.stats.characters_with_spaces", defaultValue: "Characters with spaces: \(stats.charactersWithSpaces.formatted())"),
                icon: "character"
            ))
            items.append(.info(
                String(localized: "tab.stats.characters_without_spaces", defaultValue: "Characters without spaces: \(stats.charactersWithoutSpaces.formatted())"),
                icon: "character.textbox"
            ))
            items.append(.info(
                String(localized: "tab.stats.sentences", defaultValue: "Sentences: \(stats.sentences.formatted())"),
                icon: "text.quote"
            ))
            items.append(.info(
                String(localized: "tab.stats.paragraphs", defaultValue: "Paragraphs: \(stats.paragraphs.formatted())"),
                icon: "paragraphsign"
            ))
            items.append(.info(
                String(localized: "tab.stats.reading_time", defaultValue: "Reading time: \(stats.readingTimeText)"),
                icon: "clock"
            ))
        } else {
            items.append(.info(
                String(localized: "tab.stats.lines", defaultValue: "Lines: \(stats.lines.formatted())"),
                icon: "line.3.horizontal"
            ))
            items.append(.info(
                String(localized: "tab.stats.characters", defaultValue: "Characters: \(stats.charactersWithSpaces.formatted())"),
                icon: "character"
            ))
        }

        if let fileURL = tab.fileURL,
           let size = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize {
            let formattedSize = ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
            items.append(.info(
                String(localized: "tab.stats.file_size", defaultValue: "Size: \(formattedSize)"),
                icon: "internaldrive"
            ))
        }
    }

    @MainActor
    func saveActiveTabCursor() {
        saveCursorForSelectedTab()
        tabStore.currentLayout = LayoutSerializer.captureLayout(controller: controller, tabIDMap: tabIDMap)
    }

    @MainActor
    private func updatePinnedState(bonsplitTabID: TabID, isPinned: Bool) {
        guard let tabStoreID = reverseMap[bonsplitTabID],
              let index = tabStore.tabs.firstIndex(where: { $0.id == tabStoreID }) else { return }
        tabStore.tabs[index].isPinned = isPinned
        tabStore.scheduleSave()
    }

    // MARK: - Private helpers

    @MainActor
    private func selectedTabStoreID() -> UUID? {
        guard let focusedPaneId = controller.focusedPaneId,
              let selectedTab = controller.selectedTab(inPane: focusedPaneId),
              let tabStoreID = reverseMap[selectedTab.id] else { return nil }
        return tabStoreID
    }

    @MainActor
    private func saveCursorForSelectedTab() {
        guard let focusedPaneId = controller.focusedPaneId,
              let selectedTab = controller.selectedTab(inPane: focusedPaneId),
              let tabStoreID = reverseMap[selectedTab.id],
              let state = editorStates[selectedTab.id] else { return }
        tabStore.updateCursorPosition(id: tabStoreID, position: state.textView.selectedRange().location)
    }

    /// Whether closing this tab would lose something. Pure so it can be tested
    /// without driving the modal alert.
    nonisolated static func needsCloseConfirmation(_ tab: TabData) -> Bool {
        guard tab.isDirty else { return false }
        // Unsaved scratch tab whose content is empty — no real changes to preserve.
        if tab.fileURL == nil && tab.content.isEmpty { return false }
        return true
    }

    func confirmCloseTab(_ tab: TabData) -> Bool {
        guard Self.needsCloseConfirmation(tab) else { return true }

        let content = UnsavedChangesPrompt.closeTab(named: tab.name)
        switch UnsavedChangesPrompt.choice(for: UnsavedChangesPrompt.makeAlert(content).runModal()) {
        case .save:
            // Close only if the save actually completed — cancelling the save
            // panel, or a write failure, must keep the tab and its content alive.
            return tabStore.saveFile(id: tab.id)
        case .discard:
            return true
        case .cancel:
            return false
        }
    }

    // MARK: - File watching

    @MainActor
    private func startWatching(url: URL, tabID: UUID) {
        fileWatcher.watch(url: url) { [weak self] in
            self?.handleFileChanged(tabID: tabID)
        }
    }

    @MainActor
    private func handleFileChanged(tabID: UUID) {
        guard let index = tabStore.tabs.firstIndex(where: { $0.id == tabID }),
              let fileURL = tabStore.tabs[index].fileURL,
              let bonsplitID = tabIDMap[tabID],
              let state = editorStates[bonsplitID] else { return }

        guard let newContent = try? String(contentsOf: fileURL, encoding: .utf8) else { return }

        // Skip if content matches (e.g. user just saved from nib)
        if tabStore.tabs[index].content == newContent { return }

        if tabStore.tabs[index].isDirty {
            let alert = NSAlert()
            alert.messageText = String(localized: "alert.file_changed.title", defaultValue: "\"\(tabStore.tabs[index].name)\" has been modified externally.")
            alert.informativeText = String(localized: "alert.file_changed.message", defaultValue: "Do you want to reload it from disk or keep your changes?")
            alert.addButton(withTitle: String(localized: "alert.file_changed.reload", defaultValue: "Reload"))
            alert.addButton(withTitle: String(localized: "alert.file_changed.keep", defaultValue: "Keep my changes"))
            alert.alertStyle = .informational

            let response = alert.runModal()
            guard response == .alertFirstButtonReturn else { return }
        }

        let cursorPos = state.textView.selectedRange().location
        _ = tabStore.reloadFromDisk(id: tabID)
        // Re-resolve: the modal run loop above still delivers main-queue work
        // (e.g. cloud merges) that can reorder tabs, so `index` may be stale
        guard let tab = tabStore.tabs.first(where: { $0.id == tabID }) else { return }

        state.textView.string = tab.content
        // The old undo stack references ranges in the replaced text – replaying
        // them against the new content corrupts it or raises range exceptions
        state.textView.undoManager?.removeAllActions()
        let clampedPos = min(cursorPos, (tab.content as NSString).length)
        state.textView.setSelectedRange(NSRange(location: clampedPos, length: 0))
        state.highlightCoordinator.scheduleHighlightIfNeeded()
        controller.updateTab(bonsplitID, title: tab.name, isDirty: tab.isDirty)

        // Re-watch since delete/rename events invalidate the source
        startWatching(url: fileURL, tabID: tabID)
    }

    // MARK: - iCloud sync

    @MainActor
    private func handleCloudMerge(_ result: TabStore.CloudMergeResult) {
        // Create Bonsplit tabs for new cloud tabs
        for tabID in result.newTabIDs {
            guard let tab = tabStore.tabs.first(where: { $0.id == tabID }),
                  tabIDMap[tabID] == nil else { continue }
            if let bonsplitTabID = controller.createTab(
                title: tab.name,
                icon: nil,
                isDirty: tab.isDirty
            ) {
                tabIDMap[tab.id] = bonsplitTabID
                reverseMap[bonsplitTabID] = tab.id
                editorStates[bonsplitTabID] = createEditorState(for: tab)
            }
        }

        // Update editor content for existing tabs
        for tabID in result.updatedTabIDs {
            guard let tab = tabStore.tabs.first(where: { $0.id == tabID }),
                  let bonsplitID = tabIDMap[tabID],
                  let state = editorStates[bonsplitID] else { continue }

            let cursorPos = state.textView.selectedRange().location
            state.textView.string = tab.content
            state.textView.undoManager?.removeAllActions()
            let clampedPos = min(cursorPos, (tab.content as NSString).length)
            state.textView.setSelectedRange(NSRange(location: clampedPos, length: 0))
            state.highlightCoordinator.language = tab.language
            state.highlightCoordinator.scheduleHighlightIfNeeded()
            state.gutterView.needsDisplay = true
            controller.updateTab(bonsplitID, title: tab.name, isDirty: tab.isDirty)
        }

        // Close tabs removed from cloud
        for tabID in result.removedTabIDs {
            guard let bonsplitID = tabIDMap[tabID] else { continue }
            editorStates.removeValue(forKey: bonsplitID)
            tabIDMap.removeValue(forKey: tabID)
            reverseMap.removeValue(forKey: bonsplitID)
            _ = controller.closeTab(bonsplitID)
        }
    }

    // MARK: - Settings

    /// Last settings actually applied, so the expensive parts of a pass —
    /// chrome recolouring, markdown previews — only run when the palette moved.
    /// The per-tab restyle itself still runs on every post: several editor
    /// settings (list markers, link colouring, letter spacing) reach the text
    /// view through the highlight pass, which is not free to skip.
    private var lastAppliedSettings: SettingsSnapshot?
    private var settingsPassScheduled = false

    /// True when the palette moved since the last pass, i.e. this change has to
    /// land in the same runloop turn as the window's own recolouring.
    @MainActor
    private func themeIsOutdated() -> Bool {
        let snapshot = SettingsSnapshot(SettingsStore.shared)
        return snapshot.requiresThemeRefresh(from: lastAppliedSettings)
    }

    /// Coalesces the burst of `.settingsChanged` posts a single user action can
    /// produce into one pass over the open tabs.
    @MainActor
    private func scheduleApplySettings() {
        guard !settingsPassScheduled else { return }
        settingsPassScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.settingsPassScheduled = false
                self.applySettings()
            }
        }
    }

    @MainActor
    private func applySettings() {
        let settings = SettingsStore.shared
        let snapshot = SettingsSnapshot(settings)
        let previous = lastAppliedSettings
        lastAppliedSettings = snapshot

        let themeChanged = snapshot.requiresThemeRefresh(from: previous)
        let layoutChanged = snapshot.requiresLayoutRefresh(from: previous)
        let font = settings.editorFont
        let showGutter = settings.showLineNumbers

        applyClipboardEnabled(settings.clipboardEnabled)

        // Tabs the user can actually see. A hidden tab gets its colour from the
        // highlight pass anyway, so repainting every open tab synchronously only
        // bought a flash-free switch on tabs nobody was looking at.
        let visibleTabs = Set(controller.allPaneIds.compactMap { controller.selectedTab(inPane: $0)?.id })

        for (bonsplitID, state) in editorStates {
            // A theme switch changes no metric: re-measuring every paragraph is
            // the expensive half of the pass and it has nothing to update.
            if layoutChanged {
                state.textView.font = font
                state.textView.wrapsLines = settings.wordWrap
                applyGutterVisibility(state: state, showGutter: showGutter)
                state.textView.textContainerInset = NSSize(width: showGutter ? 4 : 12, height: 12)
                state.highlightCoordinator.applyWrapIndent(to: state.textView, font: font)
            }
            state.highlightCoordinator.font = font
            // Not free to skip: the highlight pass is what re-applies list
            // markers, link colouring and letter spacing.
            // Only the tab on screen is repainted here. Every other tab is
            // brought up to date by `prepareForDisplay` the moment it is shown,
            // so the switch costs the same with one file open as with ten —
            // before this, each tab paid a full-document pass and a dozen tabs
            // turned a switch into a multi-second freeze.
            let isVisible = visibleTabs.contains(bonsplitID)
            state.highlightCoordinator.updateTheme(immediatePaint: isVisible, rehighlightNow: isVisible)
            EditorStateFactory.applySpellChecking(textView: state.textView, language: state.highlightCoordinator.language, settings: settings)

            EditorStateFactory.applyTheme(textView: state.textView, gutter: state.gutterView, coordinator: state.highlightCoordinator)
            // The theme pass no longer re-indents the document, and that pass
            // used to be what forced the text view to redraw. Ask for the repaint
            // explicitly, or a tab can keep painting the previous palette: the
            // model is right, the pixels are stale, and the window ends up with
            // two themes in it.
            state.textView.needsDisplay = true
            state.textView.enclosingScrollView?.contentView.needsDisplay = true
            state.gutterView.needsDisplay = true
        }

        guard themeChanged else { return }

        refreshCSSTheme()
        applyBonsplitTheme()

        // Re-render any active markdown previews with the new theme
        let previewTabs: [(id: TabID, content: String, fileURL: URL?)] = controller.allTabIds.compactMap { bonsplitID in
            guard let tabStoreID = reverseMap[bonsplitID],
                  let tab = tabStore.tabs.first(where: { $0.id == tabStoreID }) else { return nil }
            return (id: bonsplitID, content: tab.content, fileURL: tab.fileURL)
        }
        previewManager.renderAll(tabs: previewTabs, theme: cssTheme) { [weak self] in self?.previewRevision += 1 }

    }

    @MainActor
    private func applyClipboardEnabled(_ enabled: Bool) {
        if enabled {
            ClipboardStore.shared.startMonitoring()
        } else {
            ClipboardStore.shared.stopMonitoring()
            if workspaceShowsClipboard {
                setWorkspace(showsClipboard: false)
            }
        }
    }

    private(set) var cssTheme: EditorTheme = EditorTheme.current(for: SettingsStore.shared.appearanceOverride)

    private func refreshCSSTheme() {
        if let first = editorStates.values.first {
            cssTheme = first.highlightCoordinator.theme
        } else {
            cssTheme = EditorTheme.current(for: SettingsStore.shared.appearanceOverride)
        }
    }

    private func applyBonsplitTheme() {
        let bg = cssTheme.background
        let isDark = cssTheme.isDark
        let blendTarget: NSColor = isDark ? .white : .black

        // Active tab = editor background
        BonsplitTheme.shared.activeTabBackground = bg

        // Tab bar background = slightly lighter/darker than editor
        BonsplitTheme.shared.barBackground = bg.blended(withFraction: 0.06, of: blendTarget) ?? bg

        // Separator blends into the bar
        BonsplitTheme.shared.separator = bg.blended(withFraction: 0.12, of: blendTarget) ?? bg
    }

    private func applyGutterVisibility(state: EditorState, showGutter: Bool) {
        let lineCount = state.textView.string.components(separatedBy: "\n").count
        state.gutterView.updateVisibility(showGutter, lineCount: lineCount)
    }

}
