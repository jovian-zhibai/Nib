import AppKit
import WebKit

/// Keeps the editor and the Markdown preview at the same place in the document.
///
/// Both sides report "the character offset of whatever is at the top of my
/// viewport". The preview knows it because the renderer stamps every top-level
/// block with `data-src`, the editor knows it because TextKit can turn a point
/// into a character index. Everything in between is a linear interpolation
/// between those anchors, so a 2000-line file stays aligned instead of drifting
/// the way a percentage-of-height sync does.
@MainActor
final class MarkdownSyncBridge {
    static let shared = MarkdownSyncBridge()

    private final class Link {
        weak var scrollView: NSScrollView?
        weak var textView: EditorTextView?
        weak var webView: WKWebView?
        var boundsObserver: NSObjectProtocol?
        /// Scroll events are echoed back by the other side; ignore anything that
        /// arrives while we are the ones driving the scroll.
        var suppressUntil: TimeInterval = 0
        var lastEditorPush: TimeInterval = 0
    }

    /// Keyed by the text view, which is what both sides can identify.
    private var links: [ObjectIdentifier: Link] = [:]

    /// The JS helpers live in the preview page and are (re)injected after every
    /// load, so only the accessor names are shared here.
    static let handlerName = "nibSync"

    private init() {}

    // MARK: - Wiring

    func attach(editor: EditorState, webView: WKWebView) {
        let key = ObjectIdentifier(editor.textView)
        if let existing = links[key] {
            existing.webView = webView
            return
        }

        let link = Link()
        link.scrollView = editor.scrollView
        link.textView = editor.textView
        link.webView = webView

        editor.scrollView.contentView.postsBoundsChangedNotifications = true
        let textView = editor.textView
        let scrollView = editor.scrollView
        link.boundsObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: editor.scrollView.contentView,
            queue: .main
        ) { [weak self, weak textView, weak scrollView] _ in
            MainActor.assumeIsolated {
                guard let self, let textView, let scrollView else { return }
                self.editorDidScroll(textView: textView, scrollView: scrollView)
            }
        }

        links[key] = link
    }

    func detach(editor: EditorState) {
        let key = ObjectIdentifier(editor.textView)
        guard let link = links.removeValue(forKey: key) else { return }
        if let observer = link.boundsObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    // MARK: - Editor → preview

    private func editorDidScroll(textView: EditorTextView, scrollView: NSScrollView) {
        let key = ObjectIdentifier(textView)
        guard let link = links[key],
              let webView = link.webView,
              webView.window != nil
        else { return }

        let now = Date().timeIntervalSinceReferenceDate
        guard now >= link.suppressUntil else { return }
        // Typing moves the caret and therefore the viewport many times a
        // second; there is no point pushing more than one frame's worth.
        guard now - link.lastEditorPush > 0.016 else { return }
        link.lastEditorPush = now

        let offset = Self.topCharacterOffset(in: textView, scrollView: scrollView)
        webView.evaluateJavaScript("window.__nibSyncFromSource && window.__nibSyncFromSource(\(offset));")
    }

    // MARK: - Preview → editor

    func previewDidScroll(webView: WKWebView, sourceOffset: Int) {
        guard let link = links.values.first(where: { $0.webView === webView }) else { return }

        let now = Date().timeIntervalSinceReferenceDate
        guard now >= link.suppressUntil else { return }
        guard let textView = link.textView, let scrollView = link.scrollView else { return }

        link.suppressUntil = now + 0.12
        Self.scrollEditor(textView, in: scrollView, to: sourceOffset)
    }

    // MARK: - Page lifecycle

    /// Called after a navigation finishes or the preview body was replaced.
    func pageDidRender(_ webView: WKWebView, editor: EditorState) {
        let key = ObjectIdentifier(editor.textView)
        links[key]?.suppressUntil = 0
        webView.evaluateJavaScript("window.__nibInstall && window.__nibInstall();")
        // Pull the preview to wherever the caret/scroll position is, so opening
        // preview does not start at the top of the file.
        let offset = Self.topCharacterOffset(in: editor.textView, scrollView: editor.scrollView)
        webView.evaluateJavaScript("window.__nibSyncFromSource && window.__nibSyncFromSource(\(offset), true);") { result, error in
            dlog("[Sync] page -> %@ err=%@", String(describing: result), String(describing: error))
        }
    }

    // MARK: - Geometry

    static func topCharacterOffset(in textView: EditorTextView, scrollView: NSScrollView) -> Int {
        guard let layoutManager = textView.layoutManager,
              let container = textView.textContainer
        else { return 0 }

        let y = scrollView.contentView.bounds.minY - textView.textContainerInset.height
        if y <= 0 { return 0 }

        let glyphIndex = layoutManager.glyphIndex(for: NSPoint(x: 0, y: y), in: container)
        let charIndex = layoutManager.characterIndexForGlyph(at: glyphIndex)
        return max(0, charIndex)
    }

    static func scrollEditor(_ textView: NSTextView, in scrollView: NSScrollView, to offset: Int) {
        guard let layoutManager = textView.layoutManager,
              let container = textView.textContainer
        else { return }

        let length = (textView.string as NSString).length
        guard length > 0 else { return }

        let location = min(max(0, offset), length - 1)
        let glyphRange = layoutManager.glyphRange(
            forCharacterRange: NSRange(location: location, length: 0),
            actualCharacterRange: nil
        )
        let rect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: container)

        let contentHeight = layoutManager.usedRect(for: container).height + textView.textContainerInset.height * 2
        let viewportHeight = scrollView.contentView.bounds.height
        let maxY = max(0, contentHeight - viewportHeight)
        let target = min(max(0, rect.minY + textView.textContainerInset.height - 2), maxY)

        scrollView.contentView.scroll(to: NSPoint(x: scrollView.contentView.bounds.minX, y: target))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }
}
