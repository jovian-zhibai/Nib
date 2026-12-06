import SwiftUI
import WebKit

/// Shared bridge that lets the outline panel scroll the active Markdown preview
/// to a given heading.
///
/// Several previews can be alive at once (split view, multiple tabs), so this
/// keeps a weak set of every registered web view and scrolls the ones that are
/// actually on screen. A request made before the page finished loading is
/// replayed once the navigation completes, otherwise the very first outline
/// click after opening the preview would be dropped.
@MainActor
final class MarkdownPreviewScroller {
    static let shared = MarkdownPreviewScroller()

    private struct WeakWebView {
        weak var value: WKWebView?
    }

    private var registered: [WeakWebView] = []
    private var pendingHeading: [ObjectIdentifier: Int] = [:]
    private var lastRequest: (index: Int, at: Date)?

    private init() {}

    func register(_ webView: WKWebView) {
        registered.removeAll { $0.value == nil || $0.value === webView }
        registered.append(WeakWebView(value: webView))
    }

    func unregister(_ webView: WKWebView) {
        registered.removeAll { $0.value == nil || $0.value === webView }
        pendingHeading.removeValue(forKey: ObjectIdentifier(webView))
    }

    /// The preview that is actually on screen, for diagnostics.
    func visibleWebView() -> WKWebView? {
        registered.removeAll { $0.value == nil }
        return registered.compactMap(\.value).first { $0.window != nil }
    }

    func clear() {
        registered.removeAll()
        pendingHeading.removeAll()
        lastRequest = nil
    }

    /// Scrolls the preview to the heading with the given sequential id (`h0`, `h1`, ...).
    func scrollToHeading(_ index: Int) {
        registered.removeAll { $0.value == nil }
        lastRequest = (index, Date())

        for box in registered {
            guard let webView = box.value, webView.window != nil else { continue }
            pendingHeading[ObjectIdentifier(webView)] = index
            apply(index, to: webView)
        }
    }

    /// Called by the preview coordinator after a navigation finishes.
    func handleDidFinish(_ webView: WKWebView) {
        // A request issued while the page was loading is either still pending
        // (JS reported an error) or was silently dropped by WebKit. Replaying
        // it here covers both cases.
        if let index = pendingHeading[ObjectIdentifier(webView)] {
            apply(index, to: webView)
            return
        }
        guard let request = lastRequest,
              Date().timeIntervalSince(request.at) < 5,
              webView.window != nil
        else { return }
        apply(request.index, to: webView)
    }

    private func apply(_ index: Int, to webView: WKWebView) {
        let key = ObjectIdentifier(webView)
        webView.evaluateJavaScript("""
        (function(){
            // The editor is already being scrolled to this heading by the
            // outline, so suppress the sync echo instead of nudging it twice.
            window.__nibQuietUntil = Date.now() + 250;
            var e = document.getElementById('h\(index)');
            if (e) { e.scrollIntoView({ behavior: 'auto', block: 'start' }); return true; }
            return false;
        })();
        """) { [weak self] result, error in
            guard let self else { return }
            if error == nil, (result as? Bool) == true {
                self.pendingHeading.removeValue(forKey: key)
            }
        }
    }
}

struct MarkdownPreviewView: NSViewRepresentable {
    let html: String
    let theme: EditorTheme
    let editorState: EditorState
    /// When true the rendered document itself accepts typing, and edits are
    /// serialised back to Markdown and pushed into the source pane.
    var isEditable: Bool = false

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.preferences.isElementFullscreenEnabled = false

        // Untrusted Markdown is rendered in this web view, so nothing that came
        // in with the document may execute: no `<script>`, no `onerror`, no
        // `javascript:` URL. `allowsContentJavaScript` turns off page scripts
        // and inline handlers while leaving the app's own injection alone —
        // `evaluateJavaScript` and `WKUserScript` are not affected by it.
        config.defaultWebpagePreferences.allowsContentJavaScript = false

        config.userContentController.add(context.coordinator, name: MarkdownSyncBridge.handlerName)
        config.userContentController.add(context.coordinator, name: Coordinator.editHandlerName)

        // Injection runs from user scripts rather than only after `didFinish`:
        // user scripts are app-provided and therefore still execute with page
        // scripts switched off, and they are installed before the first paint
        // instead of after the whole document has loaded.
        for source in [Coordinator.editScript, Coordinator.syncScript] {
            config.userContentController.addUserScript(
                WKUserScript(source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
            )
        }

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.setValue(false, forKey: "drawsBackground")
        webView.allowsMagnification = true

        MarkdownPreviewScroller.shared.register(webView)
        MarkdownSyncBridge.shared.attach(editor: editorState, webView: webView)

        context.coordinator.editorState = editorState
        context.coordinator.lastHTML = html
        context.coordinator.lastHead = Self.head(of: html)

        loadHTML(in: webView)
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        if context.coordinator.isLoaded, isEditable != context.coordinator.lastEditable {
            context.coordinator.lastEditable = isEditable
            webView.evaluateJavaScript(
                "window.__nibSetEditable && window.__nibSetEditable(\(isEditable));"
            )
        }

        guard html != context.coordinator.lastHTML else { return }

        let head = Self.head(of: html)
        let canPatch = context.coordinator.isLoaded
            && head == context.coordinator.lastHead

        // An edit that came from the preview page is already on screen. Applying
        // the freshly rendered body would throw the caret away mid-word, so keep
        // the cached HTML in sync and leave the DOM alone.
        if context.coordinator.suppressNextPatch {
            context.coordinator.suppressNextPatch = false
            context.coordinator.lastHTML = html
            context.coordinator.lastHead = head
            return
        }

        // A theme switch rewrites the stylesheet and leaves the body alone. Swap
        // the stylesheet in place: reloading the page costs the web process a
        // full re-parse and layout of the document — about a second on a long
        // file — and flashes white, for a change that only moves colours.
        if context.coordinator.isLoaded,
           let oldBody = Self.body(of: context.coordinator.lastHTML),
           let newBody = Self.body(of: html),
           oldBody == newBody,
           let style = MarkdownRenderer.styleSheet(in: html),
           let oldStyle = MarkdownRenderer.styleSheet(in: context.coordinator.lastHTML),
           style != oldStyle,
           let styleLiteral = Self.javaScriptString(style) {
            context.coordinator.lastHTML = html
            context.coordinator.lastHead = head
            webView.evaluateJavaScript("""
            (function(){
                var sheet = document.getElementById('nib-preview-style');
                if (!sheet) { return false; }
                sheet.textContent = \(styleLiteral);
                return true;
            })();
            """)
            return
        }

        if canPatch,
           let body = Self.body(of: html),
           let literal = Self.javaScriptString(body) {
            context.coordinator.lastHTML = html
            // Replacing only the body keeps the WebKit process warm, avoids a
            // white flash, and preserves the scroll position until the sync
            // bridge re-aligns the two panes.
            webView.evaluateJavaScript("""
            (function(){
                document.body.innerHTML = \(literal);
                if (window.__nibCollect) window.__nibCollect();
                if (window.__nibInstall) window.__nibInstall();
                if (window.__nibSetEditable) window.__nibSetEditable(\(context.coordinator.lastEditable));
            })();
            """)
            if let editorState = context.coordinator.editorState {
                MarkdownSyncBridge.shared.pageDidRender(webView, editor: editorState)
            }
            return
        }

        context.coordinator.lastHTML = html
        context.coordinator.lastHead = head
        context.coordinator.isLoaded = false
        loadHTML(in: webView)
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        MarkdownPreviewScroller.shared.unregister(webView)
        if let editorState = coordinator.editorState {
            MarkdownSyncBridge.shared.detach(editor: editorState)
        }
        webView.configuration.userContentController.removeScriptMessageHandler(
            forName: MarkdownSyncBridge.handlerName
        )
        webView.configuration.userContentController.removeScriptMessageHandler(
            forName: Coordinator.editHandlerName
        )
    }

    private func loadHTML(in webView: WKWebView) {
        // Everything the page needs is already inside `html` — local images are
        // inlined as data URIs by MarkdownImageInliner — so the web view gets no
        // base URL and therefore no filesystem access at all. That removed the
        // old hidden `.nib-preview-<id>.html` written next to the document,
        // the write permission it needed on the user's folder, and the leftover
        // files it stranded whenever the app was force-quit.
        webView.loadHTMLString(html, baseURL: nil)
    }

    // MARK: - Body / head plumbing for incremental updates

    private static func head(of html: String) -> String {
        guard let bodyTag = html.range(of: "<body>") else { return "" }
        return String(html[html.startIndex..<bodyTag.lowerBound])
    }

    private static func body(of html: String) -> String? {
        guard let open = html.range(of: "<body>"),
              let close = html.range(of: "</body>", options: .backwards),
              open.upperBound <= close.lowerBound
        else { return nil }
        return String(html[open.upperBound..<close.lowerBound])
    }

    private static func javaScriptString(_ value: String) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: .fragmentsAllowed),
              let literal = String(data: data, encoding: .utf8)
        else { return nil }
        return literal
    }

    class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        static let editHandlerName = "nibEdit"

        var lastHTML: String = ""
        var lastHead: String = ""
        var isLoaded = false
        var pendingScrollY: CGFloat?
        var editorState: EditorState?
        var lastEditable = false
        /// Set when the change we are about to render came from the page itself.
        var suppressNextPatch = false
        private weak var webView: WKWebView?

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            let kind: PreviewNavigationKind
            switch navigationAction.navigationType {
            case .linkActivated: kind = .linkClick
            case .other: kind = .initialLoad
            default: kind = .other
            }

            switch PreviewNavigationPolicy.action(for: navigationAction.request.url, kind: kind) {
            case .allowInPage:
                decisionHandler(.allow)
            case .openExternally(let url):
                NSWorkspace.shared.open(url)
                decisionHandler(.cancel)
            case .block:
                dlog("[Preview] Blocked navigation: %@", navigationAction.request.url?.absoluteString ?? "nil")
                decisionHandler(.cancel)
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            isLoaded = true
            self.webView = webView

            // The sync helpers live in the page, so they have to be reinstalled
            // after every navigation.
            webView.evaluateJavaScript(Self.editScript)
            // A full reload (theme change) rebuilds the page; re-apply the mode
            // or editing would silently switch itself off.
            webView.evaluateJavaScript(
                "window.__nibSetEditable && window.__nibSetEditable(\(self.lastEditable));"
            )
            webView.evaluateJavaScript(Self.syncScript) { _, _ in
                if let scrollY = self.pendingScrollY, scrollY > 0 {
                    webView.evaluateJavaScript("window.scrollTo(0, \(scrollY))")
                    self.pendingScrollY = nil
                }
                if let editorState = self.editorState {
                    MarkdownSyncBridge.shared.pageDidRender(webView, editor: editorState)
                }
            }

            MarkdownPreviewScroller.shared.handleDidFinish(webView)
        }

        // MARK: WKScriptMessageHandler

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            if message.name == Self.editHandlerName {
                handlePreviewEdit(message)
                return
            }
            guard message.name == MarkdownSyncBridge.handlerName,
                  let payload = message.body as? [String: Any],
                  let source = payload["src"] as? NSNumber,
                  let webView = message.webView
            else { return }
            MarkdownSyncBridge.shared.previewDidScroll(webView: webView, sourceOffset: source.intValue)
        }

        /// Installed into the preview page: turns the rendered document into an
        /// editor and serialises it back to Markdown.
        ///
        /// Round-tripping through the DOM is lossy by nature, so the serialiser
        /// only claims the constructs the renderer actually emits: headings,
        /// paragraphs, lists, quotes, fences, tables, rules and inline marks.
        /// Anything it does not recognise degrades to its text, never to raw
        /// HTML, which keeps the Markdown source valid.
        fileprivate static let editScript = #"""
        (function(){
          if (window.__nibEditInstalled) { return; }
          window.__nibEditInstalled = true;

          var pending = null;

          // No escaping. Every character here came out of the rendered DOM,
          // which was produced from the author's own Markdown: re-emitting it
          // verbatim is what makes a round trip byte-stable. Escaping here was
          // what turned **bold** into \*\*bold\*\* and rule_id into rule\_id.
          function text(node){ return node.nodeValue || ''; }

          // Markdown for one node, including its own markers. Needed because a
          // list item passes its children one by one: calling a children-only
          // walker on a <strong> returned the text without the ** around it.
          function wrapped(node){
            if (node.nodeType === 3) { return text(node); }
            if (node.nodeType !== 1) { return ''; }
            var tag = node.tagName.toLowerCase();
            if (tag === 'strong' || tag === 'b') { return '**' + inline(node) + '**'; }
            if (tag === 'em' || tag === 'i') { return '*' + inline(node) + '*'; }
            if (tag === 'code') { return '`' + (node.textContent || '') + '`'; }
            if (tag === 'del' || tag === 's' || tag === 'strike') { return '~~' + inline(node) + '~~'; }
            if (tag === 'mark') { return '==' + inline(node) + '=='; }
            if (tag === 'a') { return '[' + inline(node) + '](' + (node.getAttribute('href') || '') + ')'; }
            if (tag === 'img') { return '![' + (node.getAttribute('alt') || '') + '](' + (node.getAttribute('src') || '') + ')'; }
            if (tag === 'br') { return '  \n'; }
            if (tag === 'input') { return ''; }
            return inline(node);
          }

          function inline(node){
            if (node.nodeType === 3) { return text(node); }
            var out = '';
            for (var c = node.firstChild; c; c = c.nextSibling) { out += wrapped(c); }
            return out;
          }

          function indentAll(value, prefix){
            return value.split('\n').map(function(line){
              return line.length ? prefix + line : prefix.replace(/\s+$/, '');
            }).join('\n');
          }

          function listMd(node, depth){
            var ordered = node.tagName.toLowerCase() === 'ol';
            var out = '';
            var index = 1;
            for (var li = node.firstElementChild; li; li = li.nextElementSibling) {
              if (li.tagName.toLowerCase() !== 'li') { continue; }
              var textPart = '';
              var nested = '';
              for (var c = li.firstChild; c; c = c.nextSibling) {
                if (c.nodeType === 1) {
                  var lt = c.tagName.toLowerCase();
                  if (lt === 'ul' || lt === 'ol') { nested += listMd(c, depth + 1); continue; }
                  if (lt === 'p') { textPart += inline(c); continue; }
                  if (lt === 'input') { continue; }
                }
                textPart += wrapped(c);
              }
              var pad = new Array(depth + 1).join('  ');
              var marker = ordered ? (index++) + '. ' : '- ';
              out += pad + marker + textPart.replace(/\s+/g, ' ').trim() + '\n';
              out += nested;
            }
            return out;
          }

          function tableMd(node){
            var rows = [];
            var tr = node.querySelector('tr');
            for (; tr; tr = tr.nextElementSibling) {
              var cells = [];
              for (var td = tr.firstElementChild; td; td = td.nextElementSibling) {
                cells.push(inline(td).trim());
              }
              rows.push(cells);
            }
            if (!rows.length) { return ''; }
            var out = '';
            for (var i = 0; i < rows.length; i++) {
              if (i === 1) { out += '| ' + rows[0].map(function(){ return '---'; }).join(' | ') + ' |\n'; }
              out += '| ' + rows[i].join(' | ') + ' |\n';
            }
            return out;
          }

          function blockMd(node){
            if (node.nodeType === 3) { return text(node); }
            if (node.nodeType !== 1) { return ''; }
            var tag = node.tagName.toLowerCase();
            var head = tag.match(/^h([1-6])$/);
            if (head) { return new Array(parseInt(head[1], 10) + 1).join('#') + ' ' + inline(node).trim(); }
            if (tag === 'p') { return inline(node).trim(); }
            if (tag === 'blockquote') { return indentAll(serializeChildren(node).trim(), '> '); }
            if (tag === 'pre') {
              var code = node.querySelector('code');
              var cls = code ? (code.className || '') : '';
              var lang = (cls.match(/language-([\w+-]+)/) || [])[1] || '';
              var body = (code || node).textContent.replace(/\n$/, '');
              return '```' + lang + '\n' + body + '\n```';
            }
            if (tag === 'ul' || tag === 'ol') { return listMd(node, 0).replace(/\n$/, ''); }
            if (tag === 'hr') { return '---'; }
            if (tag === 'table') { return tableMd(node); }
            if (tag === 'div') { return serializeChildren(node); }
            return inline(node);
          }

          function serializeChildren(node){
            var parts = [];
            for (var c = node.firstChild; c; c = c.nextSibling) {
              var md = blockMd(c);
              if (md !== '') { parts.push(md); }
            }
            return parts.join('\n\n');
          }

          // Top-level blocks in document order. Includes blocks the author just
          // created, which have no source offset yet.
          function blocks(){
            return Array.prototype.slice.call(document.body.children);
          }

          function sourceOf(el){
            var raw = el.getAttribute('data-src');
            if (raw === null) { return null; }
            var value = parseInt(raw, 10);
            return isNaN(value) ? null : value;
          }

          function snapshot(){
            var all = blocks();
            window.__nibKnownSrc = [];
            for (var i = 0; i < all.length; i++) {
              all[i].__md = blockMd(all[i]);
              var src = sourceOf(all[i]);
              if (src !== null) { window.__nibKnownSrc.push(src); }
            }
          }

          function collect(){
            var out = [];
            var all = blocks();
            var seen = [];
            var anchor = null;

            for (var i = 0; i < all.length; i++) {
              var el = all[i];
              var md = blockMd(el);
              var src = sourceOf(el);

              if (src === null) {
                // A block that did not come from the source: it has to be
                // inserted after the last block that did, or it is lost.
                out.push({ anchor: anchor === null ? -1 : anchor, md: md });
                el.__md = md;
                continue;
              }

              seen.push(src);
              anchor = src;
              if (md !== el.__md) {
                out.push({ src: src, md: md });
                el.__md = md;
              }
            }

            var known = window.__nibKnownSrc || [];
            for (var k = 0; k < known.length; k++) {
              if (seen.indexOf(known[k]) === -1) { out.push({ src: known[k], md: '' }); }
            }
            window.__nibKnownSrc = seen;
            return out;
          }

          document.addEventListener('input', function(){
            if (!document.body.isContentEditable) { return; }
            if (pending) { clearTimeout(pending); }
            pending = setTimeout(function(){
              var edits = collect();
              if (!edits.length) { return; }
              if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.nibEdit) {
                window.webkit.messageHandlers.nibEdit.postMessage({ edits: edits });
              }
            }, 700);
          });

          window.__nibSnapshot = snapshot;

          window.__nibSerialize = function(){ return serializeChildren(document.body); };

          // Offsets arrive for every top-level block in document order, so a
          // block the author just created finally gets one and stops being "new".
          window.__nibRestamp = function(offsets){
            var all = blocks();
            var n = Math.min(all.length, offsets.length);
            for (var i = 0; i < n; i++) { all[i].setAttribute('data-src', offsets[i]); }
            if (window.__nibCollect) { window.__nibCollect(); }
            if (window.__nibSnapshot) { window.__nibSnapshot(); }
          };

          window.__nibSetEditable = function(on){
            var body = document.body;
            body.contentEditable = on ? 'true' : 'false';
            body.spellcheck = true;
            document.documentElement.classList.toggle('nib-editing', !!on);
            if (on) { body.focus(); window.__nibSnapshot(); }
          };
        })();
        """#



        /// An edit typed into the rendered document.
        ///
        /// The page sends only the blocks whose serialised form changed, keyed by
        /// the source offset they were rendered from. Splicing those ranges means
        /// everything the author did not touch is preserved byte for byte — a
        /// whole-document rewrite is what made this feature lossy.
        private func handlePreviewEdit(_ message: WKScriptMessage) {
            guard let payload = message.body as? [String: Any],
                  let rawEdits = payload["edits"] as? [[String: Any]],
                  let editorState else { return }

            let textView = editorState.textView
            var source = textView.string as NSString
            let starts = MarkdownRenderer.shared.sourceOffsets(markdown: textView.string).sorted()
            guard !starts.isEmpty, let lastStart = starts.last else { return }

            func blockEnd(after start: Int) -> Int {
                for candidate in starts where candidate > start { return candidate }
                return source.length
            }

            // Replacements of existing blocks and insertions of blocks the author
            // just created, all expressed against the current source so they can
            // be applied back to front.
            struct Operation {
                let location: Int
                let length: Int
                let text: String
            }

            var operations: [Operation] = []

            for dict in rawEdits {
                guard let md = dict["md"] as? String else { continue }
                let body = md.trimmingCharacters(in: .whitespacesAndNewlines)

                if let start = dict["src"] as? Int {
                    guard start >= 0, start <= source.length else { continue }
                    let end = min(blockEnd(after: start), source.length)
                    guard end >= start else { continue }
                    let separator = start == lastStart ? "\n" : "\n\n"
                    operations.append(Operation(
                        location: start,
                        length: end - start,
                        text: body.isEmpty ? "" : body + separator
                    ))
                } else if let anchor = dict["anchor"] as? Int {
                    // Insert after the block that starts at `anchor`; -1 means the
                    // top of the document.
                    guard !body.isEmpty else { continue }
                    if anchor < 0 {
                        operations.append(Operation(location: 0, length: 0, text: body + "\n\n"))
                    } else {
                        let end = min(blockEnd(after: anchor), source.length)
                        operations.append(Operation(location: end, length: 0, text: body + "\n\n"))
                    }
                }
            }

            guard !operations.isEmpty else { return }

            for operation in operations.sorted(by: { $0.location > $1.location }) {
                guard operation.location >= 0, operation.location <= source.length else { continue }
                let length = min(operation.length, source.length - operation.location)
                source = source.replacingCharacters(
                    in: NSRange(location: operation.location, length: length),
                    with: operation.text
                ) as NSString
            }

            let updated = source as String
            guard updated != textView.string else { return }

            suppressNextPatch = true
            let origin = editorState.scrollView.contentView.bounds.origin
            let full = NSRange(location: 0, length: (textView.string as NSString).length)
            if textView.shouldChangeText(in: full, replacementString: updated) {
                textView.textStorage?.replaceCharacters(in: full, with: updated)
                textView.didChangeText()
            }
            editorState.scrollView.contentView.scroll(to: origin)
            editorState.scrollView.reflectScrolledClipView(editorState.scrollView.contentView)

            if updated.count <= 200_000,
               let data = try? JSONSerialization.data(
                   withJSONObject: MarkdownRenderer.shared.sourceOffsets(markdown: updated)
               ),
               let json = String(data: data, encoding: .utf8) {
                message.webView?.evaluateJavaScript("window.__nibRestamp && window.__nibRestamp(\(json));")
            }
        }

        /// Installed into the preview page: maps a character offset in the
        /// Markdown source to a scroll position, and reports the reverse.
        fileprivate static let syncScript = """
        (function(){
          if (window.__nibInstalled) { if (window.__nibCollect) window.__nibCollect(); return; }
          window.__nibInstalled = true;

          var anchors = [];
          var lastSent = 0;

          function collect(){
            var out = [];
            var els = document.querySelectorAll('[data-src]');
            for (var i = 0; i < els.length; i++) {
              var el = els[i];
              var src = parseInt(el.getAttribute('data-src'), 10);
              if (isNaN(src)) continue;
              var rect = el.getBoundingClientRect();
              out.push({ src: src, top: rect.top + window.scrollY });
            }
            out.sort(function(a, b){ return a.src - b.src; });
            anchors = out;
          }
          window.__nibCollect = collect;

          function sourceForTop(y){
            if (!anchors.length) return null;
            if (y <= anchors[0].top) return anchors[0].src;
            var last = anchors.length - 1;
            if (y >= anchors[last].top) return anchors[last].src;
            for (var i = 0; i < last; i++) {
              var a = anchors[i], b = anchors[i + 1];
              if (y >= a.top && y < b.top) {
                var span = b.top - a.top;
                var t = span > 0 ? (y - a.top) / span : 0;
                return a.src + t * (b.src - a.src);
              }
            }
            return anchors[last].src;
          }

          function topForSource(src){
            if (!anchors.length) return null;
            if (src <= anchors[0].src) return anchors[0].top;
            var last = anchors.length - 1;
            if (src >= anchors[last].src) return anchors[last].top;
            for (var i = 0; i < last; i++) {
              var a = anchors[i], b = anchors[i + 1];
              if (src >= a.src && src < b.src) {
                var span = b.src - a.src;
                var t = span > 0 ? (src - a.src) / span : 0;
                return a.top + t * (b.top - a.top);
              }
            }
            return anchors[last].top;
          }

          window.__nibSyncFromSource = function(src, immediate){
            var y = topForSource(src);
            if (y === null) return 'no-anchors:' + anchors.length;
            window.__nibQuietUntil = Date.now() + 140;
            window.scrollTo(0, Math.max(0, y));
            return 'y=' + Math.round(y) + ' anchors=' + anchors.length + ' src=' + Math.round(src);
          };

          window.addEventListener('scroll', function(){
            if (Date.now() < (window.__nibQuietUntil || 0)) return;
            var now = Date.now();
            if (now - lastSent < 40) return;
            lastSent = now;
            var src = sourceForTop(window.scrollY);
            if (src === null) return;
            try {
              window.webkit.messageHandlers.nibSync.postMessage({ src: Math.round(src) });
            } catch (e) {}
          }, { passive: true });

          window.__nibInstall = function(){ collect(); };
          window.addEventListener('load', collect);
          if (document.readyState === 'complete') collect();
        })();
        """
    }
}
