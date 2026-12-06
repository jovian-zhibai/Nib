import Foundation
import Bonsplit

final class MarkdownPreviewManager {
    private var previewingTabs: Set<TabID> = []
    private var htmlCache: [TabID: String] = [:]
    /// The Markdown each cached document was rendered from, so a theme change
    /// can tell "only the colours moved" from "the text moved too".
    private var contentCache: [TabID: String] = [:]
    private var debounceWork: [TabID: DispatchWorkItem] = [:]

    func isActive(for tabID: TabID) -> Bool {
        previewingTabs.contains(tabID)
    }

    /// Tabs currently showing their rendered document, so the state can be
    /// written somewhere durable.
    var activeTabIDs: Set<TabID> {
        previewingTabs
    }

    func html(for tabID: TabID) -> String? {
        htmlCache[tabID]
    }

    /// Toggle preview on/off. Returns true if preview is now active.
    @discardableResult
    func toggle(for tabID: TabID, language: String?, content: String, fileURL: URL?, theme: EditorTheme) -> Bool {
        if previewingTabs.contains(tabID) {
            dlog("[Preview] toggle OFF for %@", "\(tabID)")
            previewingTabs.remove(tabID)
            htmlCache.removeValue(forKey: tabID)
            return false
        } else {
            dlog("[Preview] toggle ON for %@, language=%@, contentLen=%d", "\(tabID)", language ?? "nil", content.count)
            guard language == "markdown" else {
                dlog("[Preview] REJECTED – language is not markdown")
                return false
            }
            render(for: tabID, content: content, fileURL: fileURL, theme: theme)
            previewingTabs.insert(tabID)
            dlog("[Preview] rendered, htmlLen=%d", htmlCache[tabID]?.count ?? 0)
            return true
        }
    }

    /// Debounced re-render on text change.
    func scheduleUpdate(for tabID: TabID, content: String, fileURL: URL?, theme: EditorTheme, onChange: (() -> Void)? = nil) {
        guard previewingTabs.contains(tabID) else { return }
        // Per-tab work items – a shared one lets one previewing tab cancel
        // another's pending render (stale preview in split panes)
        debounceWork[tabID]?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.render(for: tabID, content: content, fileURL: fileURL, theme: theme)
            onChange?()
        }
        debounceWork[tabID] = work
        // Short enough to feel live while typing, long enough that a burst of
        // keystrokes collapses into one render. Very large documents pay for a
        // full re-render each time, so they get a longer quiet period.
        let delay: TimeInterval = content.count > 300_000 ? 0.45 : 0.12
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Re-render all active previews (e.g. after settings/theme change).
    /// Re-colour every active preview for a new theme.
    ///
    /// A theme change touches only the head — the rendered body is theme-free —
    /// so when the content has not moved since the last render this swaps the
    /// head and keeps the body, instead of re-lexing and re-rendering a document
    /// nobody edited. On a 156 KB file that is the difference between a 2.8 s
    /// stall and a string splice.
    func renderAll(tabs: [(id: TabID, content: String, fileURL: URL?)], theme: EditorTheme, onChange: (() -> Void)? = nil) {
        var didRender = false
        for tab in tabs where previewingTabs.contains(tab.id) {
            if contentCache[tab.id] == tab.content,
               let cached = htmlCache[tab.id],
               let rethemed = MarkdownRenderer.shared.retheme(cached, theme: theme) {
                htmlCache[tab.id] = rethemed
            } else {
                render(for: tab.id, content: tab.content, fileURL: tab.fileURL, theme: theme)
            }
            didRender = true
        }
        if didRender { onChange?() }
    }

    /// Cleanup on tab close.
    func removeTab(_ tabID: TabID) {
        previewingTabs.remove(tabID)
        htmlCache.removeValue(forKey: tabID)
        contentCache.removeValue(forKey: tabID)
    }

    /// Exit preview if language changed away from markdown.
    /// Returns true if the tab was previewing and got removed.
    @discardableResult
    func exitIfNotMarkdown(for tabID: TabID, language: String) -> Bool {
        guard language != "markdown", previewingTabs.contains(tabID) else { return false }
        previewingTabs.remove(tabID)
        htmlCache.removeValue(forKey: tabID)
        contentCache.removeValue(forKey: tabID)
        return true
    }

    private func render(for tabID: TabID, content: String, fileURL: URL?, theme: EditorTheme) {
        let raw = MarkdownRenderer.shared.render(markdown: content, theme: theme)
        // Local images become data URIs so the web view never needs filesystem
        // access, which is what let us drop the temp .html written next to the
        // document (and the Desktop/Downloads write prompt that came with it).
        htmlCache[tabID] = MarkdownImageInliner.inline(
            html: raw,
            baseDirectory: fileURL?.deletingLastPathComponent()
        )
        contentCache[tabID] = content
    }
}
