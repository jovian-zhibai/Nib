import AppKit
import JavaScriptCore

class MarkdownRenderer {
    static let shared = MarkdownRenderer()

    private var context: JSContext?
    private var didLoad = false

    private static let appBundle: Bundle = {
        #if SWIFT_PACKAGE
        return Bundle.module
        #else
        return Bundle.main
        #endif
    }()

    init() {}

    private func ensureLoaded() -> JSContext? {
        if didLoad { return context }
        didLoad = true

        guard let ctx = JSContext() else { return nil }

        // Load marked.min.js
        guard let markedPath = Self.appBundle.path(forResource: "marked.min", ofType: "js"),
              let markedSrc = try? String(contentsOfFile: markedPath) else { return nil }
        ctx.evaluateScript(markedSrc)

        // Register ==highlight== extension for <mark> tags
        ctx.evaluateScript("""
        marked.use({ extensions: [{
            name: 'highlight',
            level: 'inline',
            start: function(src) { return src.indexOf('=='); },
            tokenizer: function(src) {
                var match = src.match(/^==([^=](?:[^=]|=[^=])*?)==/);
                if (match) {
                    var token = { type: 'highlight', raw: match[0], text: match[1], tokens: [] };
                    this.lexer.inline(token.text, token.tokens);
                    return token;
                }
            },
            renderer: function(token) {
                return '<mark>' + this.parser.parseInline(token.tokens) + '</mark>';
            }
        }]});
        """)

        // Load highlight.min.js for code block highlighting
        if let hljsPath = Self.appBundle.path(forResource: "highlight.min", ofType: "js"),
           let hljsSrc = try? String(contentsOfFile: hljsPath) {
            ctx.evaluateScript(hljsSrc)
        }

        context = ctx
        return ctx
    }

    func render(markdown: String, theme: EditorTheme) -> String {
        guard let ctx = ensureLoaded() else {
            return documentShell(body: "<p>Failed to load markdown renderer</p>", syntaxCSS: "", theme: theme)
        }

        // Front matter is stripped before parsing, but the anchors we stamp into
        // the HTML must be offsets into the *original* buffer, otherwise the
        // editor and the preview disagree by however long the front matter was.
        let source = stripFrontmatter(markdown)
        let frontMatterOffset = markdown.utf16.count - source.utf16.count

        // One lex feeds both the HTML and the block offsets. Lexing the same
        // document a second time for the offsets cost as much as the render
        // itself on a long file (1.4 s of 2.8 s for a 156 KB document).
        let rendered = renderSource(source, ctx: ctx, baseOffset: frontMatterOffset)

        // Load the current syntax CSS for code blocks
        let syntaxCSS = loadSyntaxCSS(isDark: theme.isDark)

        // Apply highlight.js to code blocks client-side via post-processing
        let highlightedHTML = highlightCodeBlocks(html: rendered.html, ctx: ctx)

        // Stamp every top-level block with `data-src` (character offset in the
        // document) and give headings a sequential id so the outline panel can
        // scroll the rendered preview to the matching heading.
        let body = MarkdownHTMLDecorator.decorate(html: highlightedHTML, anchors: rendered.anchors)

        return documentShell(body: body, syntaxCSS: syntaxCSS, theme: theme)
    }

    /// Swap the colour layer of an already-rendered preview.
    ///
    /// Nothing in the body depends on the theme: colours live in the inline
    /// stylesheet and the palette values in the head, and the decorator stamps
    /// only offsets and ids. Re-rendering a long document to change colour
    /// therefore re-lexes it twice for a body that comes out identical, which is
    /// what made an appearance switch take seconds. This keeps the body byte for
    /// byte and rebuilds only the head.
    ///
    /// Returns nil when the input is not a document this renderer produced.
    func retheme(_ document: String, theme: EditorTheme) -> String? {
        guard let bodyStart = document.range(of: "<body>"),
              let bodyEnd = document.range(of: "</body>", options: .backwards),
              bodyStart.upperBound <= bodyEnd.lowerBound
        else { return nil }

        let body = document[bodyStart.upperBound..<bodyEnd.lowerBound]
            .trimmingCharacters(in: .newlines)
        return documentShell(body: body, syntaxCSS: loadSyntaxCSS(isDark: theme.isDark), theme: theme)
    }

    /// The text of the document's stylesheet, which is where every colour lives.
    ///
    /// A theme switch changes this and nothing else, so the preview can swap it
    /// in place instead of reloading the page: a reload costs the web process a
    /// full re-parse and layout of the document (about 1 s on a long file) and
    /// flashes white while it happens.
    static func styleSheet(in document: String) -> String? {
        guard let open = document.range(of: "<style id=\"nib-preview-style\">"),
              let close = document.range(of: "</style>", range: open.upperBound..<document.endIndex)
        else { return nil }
        return String(document[open.upperBound..<close.lowerBound])
    }

    private struct RenderedSource {
        let html: String
        let anchors: [MarkdownHTMLDecorator.BlockAnchor]
    }

    /// Lex once, then ask marked to render those exact tokens.
    private func renderSource(_ source: String, ctx: JSContext, baseOffset: Int) -> RenderedSource {
        let escaped = Self.escapeForJavaScript(source)
        let script = """
        (function(){
            var tokens = marked.lexer(`\(escaped)`);
            var anchors = [];
            var pos = 0;
            for (var i = 0; i < tokens.length; i++) {
                var t = tokens[i];
                if (t.type !== 'space' && t.type !== 'def') anchors.push([pos, t.type]);
                pos += t.raw.length;
            }
            return JSON.stringify({ html: marked.parser(tokens), anchors: anchors });
        })()
        """

        guard let json = ctx.evaluateScript(script)?.toString(),
              let data = json.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let html = object["html"] as? String
        else { return RenderedSource(html: "", anchors: []) }

        let rawAnchors = object["anchors"] as? [[Any]] ?? []
        let anchors: [MarkdownHTMLDecorator.BlockAnchor] = rawAnchors.compactMap { pair in
            guard pair.count == 2,
                  let offset = (pair[0] as? NSNumber)?.intValue,
                  let kind = pair[1] as? String
            else { return nil }
            return MarkdownHTMLDecorator.BlockAnchor(offset: offset + baseOffset, kind: kind)
        }
        return RenderedSource(html: html, anchors: anchors)
    }

    /// Character offsets of every top-level block, in document order.
    ///
    /// Lexing only: this runs after every edit made in the preview, where the
    /// HTML is already on screen and all that is missing is the offsets.
    ///
    /// The preview stamps these into `data-src` when it renders. After the user
    /// edits the rendered document, the DOM no longer matches the old offsets,
    /// so the page re-stamps them from this list instead of waiting for a full
    /// re-render.
    func sourceOffsets(markdown: String) -> [Int] {
        guard let ctx = ensureLoaded() else { return [] }
        let source = stripFrontmatter(markdown)
        let frontMatterOffset = markdown.utf16.count - source.utf16.count
        return sourceAnchors(for: source, ctx: ctx, baseOffset: frontMatterOffset).map(\.offset)
    }

    static func escapeForJavaScript(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "`", with: "\\`")
            .replacingOccurrences(of: "$", with: "\\$")
    }

    /// Asks marked's own lexer where every top-level block starts.
    ///
    /// Using the lexer instead of a hand-written scanner is what keeps the
    /// offsets honest: they are produced by the same code that produces the
    /// HTML, so lists, tables, setext headings and fenced code all line up.
    private func sourceAnchors(for source: String, ctx: JSContext, baseOffset: Int) -> [MarkdownHTMLDecorator.BlockAnchor] {
        let escaped = Self.escapeForJavaScript(source)
        let script = """
        JSON.stringify((function(){
            var out = [];
            var pos = 0;
            var tokens = marked.lexer(`\(escaped)`);
            for (var i = 0; i < tokens.length; i++) {
                var t = tokens[i];
                if (t.type !== 'space' && t.type !== 'def') out.push([pos, t.type]);
                pos += t.raw.length;
            }
            return out;
        })())
        """

        guard let json = ctx.evaluateScript(script)?.toString(),
              let data = json.data(using: .utf8),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [[Any]]
        else { return [] }

        return raw.compactMap { pair in
            guard pair.count == 2,
                  let offset = (pair[0] as? NSNumber)?.intValue,
                  let kind = pair[1] as? String
            else { return nil }
            return MarkdownHTMLDecorator.BlockAnchor(offset: offset + baseOffset, kind: kind)
        }
    }

    private func highlightCodeBlocks(html: String, ctx: JSContext) -> String {
        // Use JS to parse and highlight code blocks
        let escaped = Self.escapeForJavaScript(html)

        let script = """
        (function() {
            var div = `\(escaped)`;
            // Match <code class="language-xxx">...</code> blocks
            return div.replace(/<code class="language-([^"]+)">([\\s\\S]*?)<\\/code>/g, function(match, lang, code) {
                // Decode HTML entities for highlight.js input
                var decoded = code.replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&amp;/g, '&').replace(/&quot;/g, '"').replace(/&#39;/g, "'");
                try {
                    if (typeof hljs !== 'undefined' && hljs.getLanguage(lang)) {
                        var result = hljs.highlight(decoded, {language: lang, ignoreIllegals: true});
                        return '<code class="hljs language-' + lang + '">' + result.value + '</code>';
                    }
                } catch(e) {}
                return '<code class="hljs language-' + lang + '">' + code + '</code>';
            });
        })()
        """

        let result = ctx.evaluateScript(script)
        return result?.toString() ?? html
    }

    private func loadSyntaxCSS(isDark: Bool) -> String {
        let themeId = SettingsStore.shared.syntaxTheme
        let cssName = SyntaxThemeRegistry.cssResource(for: themeId, isDark: isDark)
        guard let url = Self.appBundle.url(forResource: cssName, withExtension: "css"),
              let css = try? String(contentsOf: url) else { return "" }
        return css
    }

    /// Everything from `<!DOCTYPE html>` to the closing `</body>`, with
    /// `body` in between. Split out so a theme change can rebuild the head and
    /// keep the body instead of re-rendering the document.
    private func documentShell(body: String, syntaxCSS: String, theme: EditorTheme) -> String {
        let bg = hexString(theme.background)
        let fg = hexString(theme.foreground)
        let linkColor = hexString(theme.linkColor)
        let codeBg = theme.isDark ? "rgba(255,255,255,0.06)" : "rgba(0,0,0,0.06)"
        let borderColor = theme.isDark ? "rgba(255,255,255,0.1)" : "rgba(0,0,0,0.1)"

        return """
        <!DOCTYPE html>
        <html>
        <head>
        <meta charset="utf-8">
        <!--
          The document is untrusted Markdown. Scripts are already off at the
          web-view level (`allowsContentJavaScript`); this policy makes the rest
          of the page inert as well: nothing may be fetched except images, and
          only from two places —

            * `data:` — what the renderer inlines for local images, and
            * `https:` — so a badge or a hosted image still shows. A picture
              cannot run code, and with page scripts off its handlers never
              fire, so this is the one remote fetch the preview allows.

          `http:` stays out: an upgrade to https is available to the author, and
          a plaintext fetch of an untrusted document's asset is not worth it.
          Styles must be inline because the syntax theme is a `<style>` block.

          The app's own helpers are not affected: `WKUserScript` and
          `evaluateJavaScript` are executed by the app, not by the page, so no
          `script-src` allowance is needed here. Adding one would re-open
          exactly the hole this closes.
        -->
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data: https:; style-src 'unsafe-inline'; form-action 'none'">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <style id="nib-preview-style">
        \(syntaxCSS)

        * { box-sizing: border-box; }

        body {
            font-family: -apple-system, BlinkMacSystemFont, "Helvetica Neue", sans-serif;
            font-size: 14px;
            line-height: 1.6;
            color: \(fg);
            background: \(bg);
            padding: 16px 24px;
            margin: 0;
            -webkit-font-smoothing: antialiased;
        }

        /* Editable preview: no focus ring on the whole document, and only the
           caret distinguishes editing from reading. */
        html.nib-editing body:focus { outline: none; }
        html.nib-editing body { caret-color: \(fg); }

        h1, h2, h3, h4, h5, h6 {
            margin-top: 1.4em;
            margin-bottom: 0.6em;
            font-weight: 600;
            line-height: 1.25;
        }
        h1 { font-size: 1.8em; border-bottom: 1px solid \(borderColor); padding-bottom: 0.3em; }
        h2 { font-size: 1.5em; border-bottom: 1px solid \(borderColor); padding-bottom: 0.3em; }
        h3 { font-size: 1.25em; }
        h1:first-child, h2:first-child, h3:first-child { margin-top: 0; }

        p { margin: 0.8em 0; }

        a { color: \(linkColor); text-decoration: none; }
        a:hover { text-decoration: underline; }

        code {
            font-family: ui-monospace, "SF Mono", Menlo, monospace;
            font-size: 0.9em;
            background: \(codeBg);
            padding: 0.2em 0.4em;
            border-radius: 4px;
        }

        pre {
            background: \(codeBg);
            border-radius: 6px;
            padding: 12px 16px;
            overflow-x: auto;
            margin: 1em 0;
        }
        pre code {
            background: none;
            padding: 0;
            font-size: 0.85em;
            line-height: 1.5;
        }

        /* Override highlight.js block styling to match our container */
        pre code.hljs {
            background: none;
            padding: 0;
        }

        blockquote {
            border-left: 3px solid \(borderColor);
            margin: 1em 0;
            padding: 0.5em 1em;
            color: \(fg);
            opacity: 0.8;
        }

        img {
            max-width: 100%;
            height: auto;
            border-radius: 4px;
        }

        table {
            border-collapse: collapse;
            width: 100%;
            margin: 1em 0;
        }
        th, td {
            border: 1px solid \(borderColor);
            padding: 8px 12px;
            text-align: left;
        }
        th { font-weight: 600; }

        hr {
            border: none;
            border-top: 1px solid \(borderColor);
            margin: 1.5em 0;
        }

        ul, ol { padding-left: 2em; margin: 0.5em 0; }
        li { margin: 0.3em 0; }

        mark {
            background: rgba(255, 230, 0, 0.35);
            color: inherit;
            padding: 0.1em 0.2em;
            border-radius: 2px;
        }

        /* Checklist styling */
        ul li input[type="checkbox"] {
            margin-right: 0.4em;
        }
        </style>
        </head>
        <body>
        \(body)
        </body>
        </html>
        """
    }

    func stripFrontmatter(_ markdown: String) -> String {
        // `---\n` is four characters, `---\r\n` is five: the offset has to
        // follow the line ending or a CRLF file loses one character of the
        // first front matter line and the closing delimiter is never found.
        let usesCRLF = markdown.hasPrefix("---\r\n")
        let usesLF = markdown.hasPrefix("---\n")
        guard usesCRLF || usesLF else { return markdown }

        let newline = usesCRLF ? "\r\n" : "\n"
        let openLength = 3 + newline.count
        guard markdown.count > openLength else { return markdown }

        let searchStart = markdown.index(markdown.startIndex, offsetBy: openLength)
        let rest = markdown[searchStart...]

        if let closingRange = rest.range(of: newline + "---" + newline) {
            return String(rest[closingRange.upperBound...])
        }
        // Frontmatter at end of file (no trailing content)
        if rest.hasSuffix(newline + "---") {
            return ""
        }
        return markdown
    }

    private func hexString(_ color: NSColor) -> String {
        guard let srgb = color.usingColorSpace(.sRGB) else { return "#808080" }
        let r = Int(round(srgb.redComponent * 255))
        let g = Int(round(srgb.greenComponent * 255))
        let b = Int(round(srgb.blueComponent * 255))
        return String(format: "#%02x%02x%02x", r, g, b)
    }
}
