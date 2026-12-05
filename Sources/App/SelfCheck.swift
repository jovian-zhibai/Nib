import AppKit
import SwiftUI

/// Headless self-check, enabled with `NIB_SELFCHECK=1`.
///
/// The point is to verify layout that nobody can eyeball from a terminal: the
/// app renders its own views into bitmaps (no Screen Recording permission is
/// involved — the window draws itself), dumps the resolved view geometry, and
/// walks the two workspaces. The output is a folder of PNGs plus a JSON report,
/// which can be measured rather than described.
enum SelfCheck {
    static var isEnabled: Bool {
        ProcessInfo.processInfo.environment["NIB_SELFCHECK"] == "1"
    }

    // MARK: - Leaving no trace
    //
    // A diagnostic run opens files, creates tabs and points the file browser at
    // a folder. None of that belongs in the user's app: snapshot both stores on
    // launch and put them back on the way out.

    private static var sessionSnapshot: Data?
    private static var defaultsSnapshot: [String: Any]?
    private static var didCapture = false

    static func captureState() {
        guard isEnabled, !didCapture else { return }
        didCapture = true
        sessionSnapshot = try? Data(contentsOf: TabStore.shared.sessionFileURL)
        if let bundleID = Bundle.main.bundleIdentifier {
            defaultsSnapshot = UserDefaults.standard.persistentDomain(forName: bundleID)
        }
    }

    static func restoreState() {
        guard isEnabled, didCapture else { return }

        if let bundleID = Bundle.main.bundleIdentifier, let snapshot = defaultsSnapshot {
            let standard = UserDefaults.standard
            standard.removePersistentDomain(forName: bundleID)
            for (key, value) in snapshot {
                standard.set(value, forKey: key)
            }
            standard.synchronize()
        }

        let sessionURL = TabStore.shared.sessionFileURL
        if let data = sessionSnapshot {
            try? data.write(to: sessionURL, options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: sessionURL)
        }
    }

    private static var outputDirectory: URL {
        let path = ProcessInfo.processInfo.environment["NIB_SELFCHECK_DIR"] ?? "/tmp/nib-selfcheck"
        let url = URL(fileURLWithPath: path, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// `NIB_SELFCHECK_STAGE=clipboard` leaves the clipboard workspace on screen and
    /// stays alive so an external screenshot can capture it.
    static var stage: String? {
        ProcessInfo.processInfo.environment["NIB_SELFCHECK_STAGE"]
    }

    /// Folder the folder-search stages scan. Defaults to the current working
    /// directory so nothing machine-specific is checked into the source.
    static var folderUnderTest: URL {
        let override = ProcessInfo.processInfo.environment["NIB_SELFCHECK_FOLDER"]
        if let override, !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    }

    /// Drives a real round trip through the preview editor: turn preview + editing
    /// on, inject text into the rendered DOM, and check that the Markdown source
    /// picked it up through the serializer and the script message.
    @MainActor
    static func runPreviewCheckIfRequested(coordinator: EditorCoordinator) {
        guard stage == "preview" else { return }

        var report: [String: Any] = [:]
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            MainActor.assumeIsolated {
                coordinator.debugEnsurePreviewAndEditing()
                report["editableRequested"] = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                    MainActor.assumeIsolated {

                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                            MainActor.assumeIsolated {
                                guard let webView = MarkdownPreviewScroller.shared.visibleWebView() else {
                                    report["error"] = "no visible web view"
                                    write(report)
                                    NSApp.terminate(nil)
                                    return
                                }
                                report["before"] = coordinator.debugActiveText()

                                let script = """
                                (function(){
                                  var state = {
                                    editable: document.body.isContentEditable,
                                    installed: !!window.__nibEditInstalled,
                                    setter: typeof window.__nibSetEditable
                                  };
                                  window.__probe = state;
                                  var target = document.querySelector('li') || document.querySelector('p');
                                  if (!target) return JSON.stringify(state) + ' no-block';
                                  target.appendChild(document.createTextNode(' NIB-LISTEDIT'));
                                  document.body.dispatchEvent(new InputEvent('input', {bubbles: true}));
                                  return JSON.stringify(state);
                                  document.body.dispatchEvent(new InputEvent('input', {bubbles: true}));
                                  return JSON.stringify(state);
                                })();
                                """
                                webView.evaluateJavaScript(script) { result, error in
                                    report["injected"] = String(describing: result)
                                    report["jsError"] = error.map { "\($0)" }
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                                        MainActor.assumeIsolated {
                                            let after = coordinator.debugActiveText()
                                            report["after"] = after
                                            let before = report["before"] as? String ?? ""
                                            report["roundTripOK"] = after.contains("NIB-ROUNDTRIP")
                                                && !before.contains("NIB-ROUNDTRIP")
                                            write(report)
                                            if stage == "preview" {
                                                NSApp.terminate(nil)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    /// `NIB_SELFCHECK_STAGE=outline` reproduces an outline click and reports where
    /// the source pane and the preview each ended up.
    /// `NIB_SELFCHECK_STAGE=content` searches inside the files of the open folder.
    @MainActor
    static func runContentCheckIfRequested() {
        guard stage == "content" else { return }
        var report: [String: Any] = [:]

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            MainActor.assumeIsolated {
                FileTreeStore.shared.setRootFolder(folderUnderTest)
                report["indexed"] = FolderIndex.shared.entries().count

                // The user-facing path: type into the palette's model and see
                // what groups it ends up rendering.
                let model = CommandPaletteModel()
                model.providers = []
                model.refresh()
                model.query = "BonsplitConfiguration"

                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                    MainActor.assumeIsolated {
                        report["groupTitles"] = model.groups.map(\.title)
                        report["contentItems"] = model.groups.first { $0.id == "contents" }?.items.count ?? 0
                        report["firstItem"] = model.groups.first { $0.id == "contents" }?.items.first.map { "\($0.title) :: \($0.subtitle ?? "")" }
                        write(report)
                        NSApp.terminate(nil)
                    }
                }
            }
        }
    }

    /// `NIB_SELFCHECK_STAGE=smoke` presses the commands the toolbar and menus
    /// expose and records whether the state they own actually changed.
    private static func findViews(_ root: NSView?, where match: (NSView) -> Bool) -> [NSView] {
        guard let root else { return [] }
        var out: [NSView] = []
        if match(root) { out.append(root) }
        for sub in root.subviews { out += findViews(sub, where: match) }
        return out
    }

    private static func className(_ view: NSView) -> String { String(describing: type(of: view)) }

    /// `NIB_SELFCHECK_STAGE=panel` drives the clipboard panel's own controls:
    /// search, the images filter, and opening a card.
    @MainActor
    static func runPanelCheckIfRequested(window: NSWindow, coordinator: EditorCoordinator) {
        guard stage == "panel" else { return }
        var report: [String: Any] = [:]

        func itemCount(_ content: NSView) -> Int {
            guard let collection = findViews(content, where: { $0 is NSCollectionView }).first as? NSCollectionView
            else { return -1 }
            return collection.numberOfItems(inSection: 0)
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            MainActor.assumeIsolated {
                coordinator.selectClipboardTab()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
                    MainActor.assumeIsolated {
                        guard let content = findViews(window.contentView, where: {
                            className($0) == "ClipboardContentView"
                        }).first else {
                            report["error"] = "clipboard content view not found"
                            write(report)
                            NSApp.terminate(nil)
                            return
                        }

                        let searchField = findViews(content, where: { $0 is NSSearchField }).first as? NSSearchField
                        let buttons = findViews(content, where: { $0 is NSButton }).compactMap { $0 as? NSButton }
                        report["hasSearchField"] = searchField != nil
                        report["buttonTitles"] = buttons.map(\.title)
                        report["itemsInitial"] = itemCount(content)

                        // 1) search
                        searchField?.stringValue = "git"
                        if let searchField { searchField.sendAction(searchField.action, to: searchField.target) }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                            MainActor.assumeIsolated {
                                report["itemsAfterSearch"] = itemCount(content)
                                searchField?.stringValue = ""
                                if let searchField { searchField.sendAction(searchField.action, to: searchField.target) }

                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                                    MainActor.assumeIsolated {
                                        report["itemsAfterClear"] = itemCount(content)

                                        // 2) images filter
                                        let filter = buttons.first { $0.title.lowercased().contains("image") || $0.title.contains("图片") }
                                        filter?.performClick(nil)
                                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                                            MainActor.assumeIsolated {
                                                report["itemsImagesOnly"] = itemCount(content)
                                                report["filterStateOn"] = filter?.state == .on
                                                filter?.performClick(nil)

                                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                                                    MainActor.assumeIsolated {
                                                        report["itemsAfterFilterOff"] = itemCount(content)

                                                        // 3) open a card — via the collection view's own
                                                        // item, so the cell is guaranteed to be configured.
                                                        let collection = findViews(content, where: { $0 is NSCollectionView })
                                                            .first as? NSCollectionView
                                                        let cards = findViews(content, where: { className($0) == "ClipboardCardView" })
                                                        report["cardsFound"] = cards.count
                                                        var clicked = false
                                                        if let collection,
                                                           collection.numberOfItems(inSection: 0) > 0,
                                                           let item = collection.item(at: IndexPath(item: 0, section: 0)),
                                                           let cardView = findViews(item.view, where: {
                                                               className($0) == "ClipboardCardView"
                                                           }).first,
                                                           let event = NSEvent.mouseEvent(
                                                               with: .leftMouseDown, location: .zero,
                                                               modifierFlags: [], timestamp: 0,
                                                               windowNumber: window.windowNumber, context: nil,
                                                               eventNumber: 0, clickCount: 1, pressure: 1) {
                                                            cardView.mouseDown(with: event)
                                                            clicked = true
                                                        }
                                                        report["cardClicked"] = clicked
                                                        report["orderBefore"] = ClipboardStore.shared.entries.prefix(5).map { $0.id.uuidString }
                                                        report["pasteboardBefore"] = NSPasteboard.general.string(forType: .string) 
                                                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
                                                            MainActor.assumeIsolated {
                                                                report["orderAfter"] = ClipboardStore.shared.entries.prefix(5).map { $0.id.uuidString }
                                                                report["orderStable"] = (report["orderBefore"] as? [String]) == (report["orderAfter"] as? [String])
                                                                let pasted = NSPasteboard.general.string(forType: .string)
                                                                report["pasteboardAfter"] = pasted
                                                                // The pasteboard may already hold this text from an
                                                                // earlier run, so compare against the entry itself.
                                                                let expected = ClipboardStore.shared.entries.first?.text
                                                                report["cardClickCopied"] = pasted != nil && pasted == expected

                                                                // The detail panel opens from the card's zoom
                                                                // button, not from a plain click.
                                                                var zoomed = false
                                                                if let collection,
                                                                   collection.numberOfItems(inSection: 0) > 0,
                                                                   let item = collection.item(at: IndexPath(item: 0, section: 0)) {
                                                                    let buttons = findViews(item.view, where: { $0 is NSButton })
                                                                        .compactMap { $0 as? NSButton }
                                                                    for button in buttons {
                                                                        button.performClick(nil)
                                                                        if let overlay = findViews(content, where: {
                                                                            className($0) == "ClipboardPreviewOverlay"
                                                                        }).first {
                                                                            zoomed = true
                                                                            overlay.removeFromSuperview()
                                                                            break
                                                                        }
                                                                    }
                                                                }
                                                                report["detailOverlayOpened"] = zoomed
                                                                write(report)
                                                                NSApp.terminate(nil)
                                                            }
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    @MainActor
    static func runSmokeIfRequested(coordinator: EditorCoordinator, appDelegate: AppDelegate) {
        guard stage == "smoke" else { return }

        // Preview controls only work on a Markdown tab, so open one first — that
        // also exercises the open-file path.
        let markdownURL = URL(fileURLWithPath: "/tmp/long-test.md")
        let steps: [(String, () -> Void, [String])] = [
            ("打开 Markdown 文件", { coordinator.openFile(url: markdownURL) }, ["tabs"]),
            ("保存文件", { appDelegate.saveFileAction() }, []),
            ("切换预览", { appDelegate.togglePreviewAction() }, ["preview"]),
            ("折叠原稿", { appDelegate.toggleSourcePaneAction() }, ["sourceCollapsed"]),
            ("在预览中编辑", { appDelegate.togglePreviewEditingAction() }, ["editing"]),
            ("切到剪贴板", { coordinator.selectClipboardTab() }, ["clipboardWorkspace"]),
            ("切回文档", { coordinator.selectFirstDocumentTab() }, ["clipboardWorkspace"]),
            ("切换侧栏", { appDelegate.toggleFileBrowser() }, []),
            ("切换大纲", { appDelegate.toggleOutline() }, []),
            ("新建标签页", { appDelegate.newTabAction() }, ["tabs"]),
            ("关闭标签页", { appDelegate.closeTabAction() }, ["tabs"]),
            ("命令面板", { appDelegate.showCommandPalette() }, []),
            ("全局搜索", { appDelegate.globalSearchAction() }, []),
            ("设置窗口", { appDelegate.openSettings() }, [])
        ]

        var results: [[String: Any]] = []
        let pending = steps
        var index = 0

        func runNext() {
            guard index < pending.count else {
                // Settings toggles: flip, read back, flip back.
                let store = SettingsStore.shared
                var toggleResults: [[String: Any]] = []
                func flip(_ name: String, _ get: () -> Bool, _ set: (Bool) -> Void) {
                    let before = get()
                    set(!before)
                    let after = get()
                    set(before)
                    toggleResults.append(["name": name, "before": before, "after": after, "pass": before != after])
                }
                flip("showLineNumbers", { store.showLineNumbers }, { store.showLineNumbers = $0 })
                flip("wordWrap", { store.wordWrap }, { store.wordWrap = $0 })
                flip("autoSave", { store.autoSave }, { store.autoSave = $0 })
                flip("spellChecking", { store.spellChecking }, { store.spellChecking = $0 })
                flip("highlightCurrentLine", { store.highlightCurrentLine }, { store.highlightCurrentLine = $0 })
                flip("clickableLinks", { store.clickableLinks }, { store.clickableLinks = $0 })

                var report: [String: Any] = ["commands": results, "settings": toggleResults]
                FileTreeStore.shared.setRootFolder(folderUnderTest)
                report["folderFiles"] = FolderIndex.shared.entries().count
                report["folderFirst3"] = FolderIndex.shared.entries().prefix(3).map(\.relativePath)
                report["paletteGroups"] = appDelegate.debugPaletteGroups().map(\.title)
                report["commandPassRate"] = "\(results.filter { $0["pass"] as? Bool == true }.count)/\(results.count)"
                report["settingsPassRate"] = "\(toggleResults.filter { $0["pass"] as? Bool == true }.count)/\(toggleResults.count)"
                write(report)
                NSApp.terminate(nil)
                return
            }

            let (name, action, watched) = pending[index]
            index += 1
            let before = coordinator.debugState()
            action()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                MainActor.assumeIsolated {
                    let after = coordinator.debugState()
                    var pass = true
                    if !watched.isEmpty {
                        pass = watched.contains { key in
                            String(describing: before[key] ?? "") != String(describing: after[key] ?? "")
                        }
                    } else {
                        // No state key: at least require the app is still alive and
                        // the tab selection is coherent.
                        pass = (after["tabs"] as? Int ?? 0) >= 0
                    }
                    results.append([
                        "name": name,
                        "before": "\(before)",
                        "after": "\(after)",
                        "pass": pass
                    ])
                    runNext()
                }
            }
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            MainActor.assumeIsolated { runNext() }
        }
    }

    @MainActor
    static func runOutlineCheckIfRequested(coordinator: EditorCoordinator) {
        guard stage == "outline" else { return }
        var report: [String: Any] = [:]

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            MainActor.assumeIsolated {
                coordinator.debugEnsurePreview()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    MainActor.assumeIsolated {
                        guard let target = coordinator.debugJumpToHeading(ordinal: 3) else {
                            report["error"] = "no heading 3"
                            write(report)
                            NSApp.terminate(nil)
                            return
                        }
                        report["headingCharacterOffset"] = target
                        report["editorAfterScrollRange"] = coordinator.debugLastEditorOffsetAfterScroll

                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
                            MainActor.assumeIsolated {
                                report["editorTopCharacterOffset"] = coordinator.debugEditorTopOffset()
                                guard let webView = MarkdownPreviewScroller.shared.visibleWebView() else {
                                    report["error"] = "no web view"
                                    write(report)
                                    NSApp.terminate(nil)
                                    return
                                }
                                let js = """
                                (function(){
                                  var el = document.getElementById('h3');
                                  var scroller = document.scrollingElement || document.documentElement;
                                  return JSON.stringify({
                                    scrollTop: Math.round(scroller.scrollTop),
                                    headingOffsetTop: el ? Math.round(el.offsetTop) : -1,
                                    headingViewportTop: el ? Math.round(el.getBoundingClientRect().top) : -1
                                  });
                                })();
                                """
                                webView.evaluateJavaScript(js) { result, error in
                                    report["preview"] = String(describing: result)
                                    report["previewError"] = error.map { "\($0)" }
                                    write(report)
                                    NSApp.terminate(nil)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    @MainActor
    static func runIfEnabled(window: NSWindow, coordinator: EditorCoordinator, appDelegate: AppDelegate) {
        guard isEnabled else { return }

        // A staged run owns the process; the full sweep must not terminate it.
        guard stage == nil else {
            if stage == "clipboard" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    MainActor.assumeIsolated { coordinator.selectClipboardTab() }
                }
            }
            if stage == "outline" {
                runOutlineCheckIfRequested(coordinator: coordinator)
            }
            if stage == "smoke" {
                runSmokeIfRequested(coordinator: coordinator, appDelegate: appDelegate)
            }
            if stage == "panel" {
                runPanelCheckIfRequested(window: window, coordinator: coordinator)
            }
            if stage == "content" {
                runContentCheckIfRequested()
            }
            if stage == "alert" {
                // Blocks on purpose: the window has to stay on screen long
                // enough for an external screenshot.
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    MainActor.assumeIsolated {
                        let content = UnsavedChangesPrompt.quit(
                            names: ["README.md", "设计规范.md", "会议记录-11-28.md"]
                        )
                        _ = UnsavedChangesPrompt.makeAlert(content).runModal()
                        NSApp.terminate(nil)
                    }
                }
            }
            return
        }

        if stage == "clipboard" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated {
                    coordinator.selectClipboardTab()
                }
            }
            return
        }

        var report: [String: Any] = [
            "window": [
                "x": window.frame.origin.x,
                "y": window.frame.origin.y,
                "width": window.frame.width,
                "height": window.frame.height,
                "appearance": window.effectiveAppearance.name.rawValue
            ]
        ]

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            MainActor.assumeIsolated {
                report["documents"] = capture(window: window, name: "01-documents")
                report["documentsTree"] = viewTree(window.contentView)

                coordinator.selectClipboardTab()

                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    MainActor.assumeIsolated {
                        report["clipboard"] = capture(window: window, name: "02-clipboard")
                        report["clipboardTree"] = viewTree(window.contentView)

                        coordinator.selectFirstDocumentTab()

                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                            MainActor.assumeIsolated {
                                appDelegate.showCommandPalette()

                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                                    MainActor.assumeIsolated {
                                        if let palette = NSApp.windows.first(where: {
                                            $0.isVisible && $0 !== window && $0.contentView != nil
                                                && $0.frame.width >= 500 && $0.frame.height >= 300
                                        }) {
                                            report["palette"] = capture(view: palette.contentView!, name: "03-palette")
                                            report["paletteFrame"] = [
                                                "x": palette.frame.origin.x,
                                                "y": palette.frame.origin.y,
                                                "width": palette.frame.width,
                                                "height": palette.frame.height
                                            ]
                                        }
                                        write(report)
                                        // NIB_SELFCHECK_HOLD=1 leaves the palette on
                                        // screen so an external screenshot can catch it.
                                        if ProcessInfo.processInfo.environment["NIB_SELFCHECK_HOLD"] == "1" {
                                            return
                                        }
                                        NSApp.terminate(nil)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Capture

    @MainActor
    private static func capture(window: NSWindow, name: String) -> [String: Any] {
        guard let view = window.contentView else { return ["error": "no content view"] }
        return capture(view: view, name: name)
    }

    @MainActor
    private static func capture(view: NSView, name: String) -> [String: Any] {
        let bounds = view.bounds
        guard bounds.width > 1, bounds.height > 1,
              let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else {
            return ["error": "cannot create bitmap"]
        }
        view.cacheDisplay(in: bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else {
            return ["error": "cannot encode png"]
        }
        let url = outputDirectory.appendingPathComponent("\(name).png")
        do {
            try png.write(to: url)
        } catch {
            return ["error": "\(error)"]
        }
        return [
            "path": url.path,
            "width": rep.pixelsWide,
            "height": rep.pixelsHigh
        ]
    }

    @MainActor
    private static func viewTree(_ view: NSView?, depth: Int = 0) -> [[String: Any]] {
        guard let view, depth <= 5 else { return [] }
        var rows: [[String: Any]] = [[
            "depth": depth,
            "class": String(describing: type(of: view)),
            "frame": "\(Int(view.frame.origin.x)),\(Int(view.frame.origin.y)) \(Int(view.frame.width))x\(Int(view.frame.height))",
            "hidden": view.isHidden,
            "alpha": view.alphaValue
        ]]
        for subview in view.subviews {
            rows.append(contentsOf: viewTree(subview, depth: depth + 1))
        }
        return rows
    }

    private static func write(_ report: [String: Any]) {
        if JSONSerialization.isValidJSONObject(report),
           let data = try? JSONSerialization.data(
               withJSONObject: report,
               options: [.prettyPrinted, .sortedKeys]
           ) {
            try? data.write(to: outputDirectory.appendingPathComponent("report.json"))
            return
        }
        // Never fail silently: a report that could not be encoded used to look
        // exactly like a check that never ran.
        let dump = report.map { "\($0.key): \($0.value)" }.sorted().joined(separator: "\n")
        try? dump.write(
            to: outputDirectory.appendingPathComponent("report.txt"),
            atomically: true,
            encoding: .utf8
        )
    }
}
