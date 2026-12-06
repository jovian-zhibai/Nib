import AppKit

class SyntaxHighlightCoordinator: NSObject, NSTextViewDelegate {
    weak var textView: EditorTextView?
    var language: String = "plain" {
        didSet {
            if language != oldValue { setLanguage(language) }
        }
    }
    var font: NSFont = NSFont.monospacedSystemFont(ofSize: 14, weight: .regular)

    // Shared across all coordinators — JSContext created lazily on first highlight call.
    // All access serialized via highlightQueue.
    private static let highlightJS = HighlightJS.shared
    private static let highlightQueue = DispatchQueue(label: "Nib.SyntaxHighlight", qos: .userInitiated)

    private(set) var theme: EditorTheme = EditorTheme.current(for: SettingsStore.shared.appearanceOverride)
    private(set) var themeBackgroundColor: NSColor = EditorTheme.current(for: SettingsStore.shared.appearanceOverride).background
    private(set) var themeIsDark: Bool = EditorTheme.current(for: SettingsStore.shared.appearanceOverride).isDark

    private var pendingHighlight: DispatchWorkItem?
    private var highlightGeneration = 0
    private var lastHighlightedText: String = ""
    private var lastLanguage: String?
    private var lastAppearance: String?
    /// For large documents, the window that was highlighted last. Used to skip
    /// re-highlighting when a scroll stays inside what is already coloured.
    private var lastHighlightedRange: NSRange?
    /// Set when the theme changed while this tab was off screen, so its colours
    /// are known to be behind. `prepareForDisplay` only repaints when this is
    /// true — repainting unconditionally wiped the token colours of a tab that
    /// was already up to date, and the highlight pass then had nothing to do and
    /// returned early, leaving the document plain.
    private var needsPaletteRefresh = false
    private var scrollObserver: Any?
    private var scrollRefresh: DispatchWorkItem?

    deinit {
        if let scrollObserver {
            NotificationCenter.default.removeObserver(scrollObserver)
        }
        scrollRefresh?.cancel()
        pendingHighlight?.cancel()
    }

    override init() {
        super.init()
        applyTheme()
        setLanguage(language)
    }

    /// - Parameters:
    ///   - immediatePaint: repaint the text storage before returning. Only worth
    ///     it for a tab on screen.
    ///   - rehighlightNow: run the highlight pass now. A tab that is not on screen
    ///     can wait until it is — `syncActiveTabState` asks for the pass when the
    ///     tab is shown, and `lastAppearance` is cleared here so that request is
    ///     not filtered out as a no-op.
    func updateTheme(immediatePaint: Bool = true, rehighlightNow: Bool = true) {
        theme = EditorTheme.current(for: SettingsStore.shared.appearanceOverride)
        applyTheme()

        // Immediately replace stale per-character background/foreground
        // attributes so the editor does not flash the old theme while the async
        // highlight pass runs.
        //
        // This covers the *whole* document, never just the visible window. The
        // highlight pass is windowed on large files, so repainting a window here
        // left everything outside it wearing the previous theme's token colours:
        // scroll a little and the document came apart into blocks of two
        // different palettes. Resetting the base colour everywhere is one linear
        // attribute pass — cheap next to the pass it is standing in for — and it
        // leaves the file uniformly coloured until the highlighter comes back
        // for each window.
        if immediatePaint { paintBaseAttributes() }

        textView?.needsDisplay = true

        lastAppearance = nil
        // The cached window belongs to the theme that just went away; without
        // this a large document would keep the old colours until it scrolled.
        lastHighlightedRange = nil
        needsPaletteRefresh = !rehighlightNow
        guard rehighlightNow else { return }
        rehighlight(refreshingLayout: false)
    }

    /// The theme currently loaded into the shared highlight.js context.
    /// Read and written only inside `highlightQueue.sync` in `applyTheme()`.
    private static var loadedThemeName: String?

    /// Reset every character to the new theme's base colour.
    ///
    /// One linear attribute pass over the whole document — the guarantee that no
    /// character keeps the previous theme once a switch has happened. It is
    /// proportional to document size, so it runs for the tab on screen and for
    /// any tab the moment it is about to be shown, not for every open tab at
    /// once: a switch should cost the same whether one file is open or ten.
    func paintBaseAttributes() {
        guard let tv = textView, let storage = tv.textStorage else { return }
        let len = storage.length
        guard len > 0 else { return }
        let full = NSRange(location: 0, length: len)
        storage.beginEditing()
        storage.removeAttribute(.backgroundColor, range: full)
        storage.addAttribute(.foregroundColor, value: theme.foreground, range: full)
        storage.endEditing()
        tv.needsDisplay = true
    }

    /// Bring a tab up to date just before it appears: base colour everywhere,
    /// then the highlight pass for the part that is about to be drawn.
    ///
    /// Does nothing when the tab already carries the current palette — the
    /// common case of simply switching between tabs.
    func prepareForDisplay() {
        if needsPaletteRefresh {
            needsPaletteRefresh = false
            lastAppearance = nil
            lastHighlightedRange = nil
            paintBaseAttributes()
        }
        scheduleHighlightIfNeeded()
    }

    private func applyTheme() {
        let isDark = theme.isDark
        let themeId = SettingsStore.shared.syntaxTheme
        let themeName = SyntaxThemeRegistry.cssResource(for: themeId, isDark: isDark)
        let currentFont = font

        // Cancel any queued highlight so this sync hop only ever waits for a
        // job that is already mid-flight, not a whole backlog.
        pendingHighlight?.cancel()
        Self.highlightQueue.sync {
            // Every open tab re-applies the same theme. Reloading and
            // re-parsing the CSS once per tab was most of the cost of a theme
            // switch on a window with tabs to spare; the shared context already
            // holds the theme after the first tab, so only a genuinely
            // different theme pays for a load.
            if Self.loadedThemeName != themeName {
                if Self.highlightJS.loadTheme(named: themeName) {
                    Self.loadedThemeName = themeName
                    dlog("[SyntaxHighlight] Loaded theme '%@'", themeName)
                } else {
                    dlog("[SyntaxHighlight] FAILED to load theme '%@'", themeName)
                }
            }
            Self.highlightJS.setCodeFont(currentFont)
        }

        themeBackgroundColor = Self.highlightJS.backgroundColor
        if let srgb = themeBackgroundColor.usingColorSpace(.sRGB) {
            let luminance = 0.2126 * srgb.redComponent + 0.7152 * srgb.greenComponent + 0.0722 * srgb.blueComponent
            themeIsDark = luminance < 0.5
        } else {
            themeIsDark = isDark
        }

        theme = EditorTheme(
            isDark: themeIsDark,
            background: themeBackgroundColor,
            foreground: Self.highlightJS.foregroundColor
        )
    }

    private func setLanguage(_ lang: String) {
        scheduleHighlightIfNeeded()
    }

    /// Documents above this length are highlighted by visible region rather than
    /// in full. A whole-document pass on a megabyte of text blocks the main
    /// thread long enough that typing stutters, but turning highlighting off
    /// entirely leaves the user staring at flat text — so the window is
    /// highlighted instead, and re-highlighted as it scrolls.
    static let fullHighlightLimit = 200_000

    /// Lines of slack above and below the visible rect, so a small scroll does
    /// not immediately need another pass.
    private static let highlightMargin = 40

    func scheduleHighlightIfNeeded(text: String? = nil) {
        guard let tv = textView else { return }
        let text = text ?? tv.string
        let lang = language
        let appearance = appearanceKey

        if text == lastHighlightedText && lastLanguage == lang
            && lastAppearance == appearance {
            return
        }

        rehighlight()
    }

    /// What the cached attributes were built from. The syntax theme is part of
    /// it: switching themes without invalidating this cache would leave a tab
    /// coloured by the previous theme until the text or language changed.
    private var appearanceKey: String {
        let settings = SettingsStore.shared
        return "\(settings.appearanceOverride)|\(settings.syntaxTheme)"
    }

    /// - Parameter refreshingLayout: recompute wrap indents, tab stops and line
    ///   spacing at the end. A colour-only pass does not touch any of them, and
    ///   the re-indent walks every line through `ListHelper.parseLine`, which was
    ///   the single largest cost of a theme switch on a long document.
    func rehighlight(refreshingLayout: Bool = true) {
        guard let tv = textView else { return }
        let textSnapshot = tv.string
        let userFont = font
        let currentTheme = theme
        let hlLang = LanguageDetector.shared.highlightrLanguage(for: language)
        let isLarge = (textSnapshot as NSString).length > Self.fullHighlightLimit
        let highlightRange = isLarge ? visibleCharacterRange(of: tv, in: textSnapshot) : nil

        pendingHighlight?.cancel()

        // No language — plain text with bullet dash highlighting only
        guard let hlLang else {
            applyPlainText(tv: tv, text: textSnapshot, font: userFont, theme: currentTheme, refreshingLayout: refreshingLayout)
            return
        }

        let highlightJS = Self.highlightJS

        // Generation counter instead of checking work.isCancelled inside the
        // block: a work item whose closure references the item itself is a
        // permanent retain cycle that leaks the item plus its full-document
        // text snapshot on every keystroke.
        highlightGeneration &+= 1
        let generation = highlightGeneration

        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            highlightJS.setCodeFont(userFont)

            // Large documents: send only the window to the highlighter and let
            // the offsets be shifted back. Slicing on line boundaries keeps the
            // lexer from starting mid-token.
            let slice: String
            let sliceOffset: Int
            if let highlightRange {
                let clipped = self.lineAlignedSlice(textSnapshot, range: highlightRange)
                slice = clipped.text
                sliceOffset = clipped.offset
            } else {
                slice = textSnapshot
                sliceOffset = 0
            }

            let highlightedSlice = highlightJS.highlight(slice, as: hlLang)
            if highlightedSlice == nil {
                dlog("[SyntaxHighlight] highlight() returned nil for language '%@'", hlLang)
            }

            DispatchQueue.main.async { [weak self] in
                guard let self, self.highlightGeneration == generation, let tv = self.textView else { return }
                guard tv.string == textSnapshot else { return }

                let ns = textSnapshot as NSString
                let fullRange = NSRange(location: 0, length: ns.length)

                // On a large document only the visible window is being
                // rewritten; touching the whole range would re-run the three
                // marker passes over a megabyte of text and stall the editor.
                let editRange: NSRange
                if highlightRange != nil {
                    editRange = NSRange(
                        location: sliceOffset,
                        length: (slice as NSString).length
                    )
                } else {
                    editRange = fullRange
                }

                tv.textStorage?.beginEditing()

                // Apply attributes without replacing text – preserves scroll and selection
                let kern = SettingsStore.shared.letterSpacing
                var baseAttrs: [NSAttributedString.Key: Any] = [
                    .font: userFont,
                    .foregroundColor: currentTheme.foreground,
                ]
                if kern != 0 { baseAttrs[.kern] = kern }
                tv.textStorage?.setAttributes(baseAttrs, range: editRange)

                // Apply syntax colors from highlight.js, shifted back into
                // document coordinates, clipped to the edited window.
                if let highlightedSlice {
                    let localLength = (highlightedSlice.string as NSString).length
                    highlightedSlice.enumerateAttribute(
                        .foregroundColor,
                        in: NSRange(location: 0, length: localLength)
                    ) { value, range, _ in
                        guard let color = value as? NSColor else { return }
                        let shifted = NSRange(
                            location: range.location + sliceOffset,
                            length: range.length
                        )
                        guard shifted.location + shifted.length <= fullRange.length else { return }
                        tv.textStorage?.addAttribute(.foregroundColor, value: color, range: shifted)
                    }
                }

                self.applyListMarkers(tv: tv, text: textSnapshot, theme: currentTheme, range: editRange)
                self.applyLinkHighlighting(tv: tv, text: textSnapshot, theme: currentTheme, range: editRange)
                self.applyHighlightMarkers(tv: tv, text: textSnapshot, theme: currentTheme, range: editRange)

                tv.textStorage?.endEditing()
                if refreshingLayout {
                    self.applyWrapIndent(to: tv, font: userFont)
                }

                self.lastHighlightedText = textSnapshot
                self.lastLanguage = self.language
                self.lastAppearance = self.appearanceKey
                self.lastHighlightedRange = highlightRange
            }
        }

        pendingHighlight = work
        Self.highlightQueue.asyncAfter(deadline: .now() + 0.05, execute: work)
    }

    private func applyPlainText(tv: EditorTextView, text: String, font: NSFont, theme: EditorTheme, refreshingLayout: Bool = true) {
        let ns = text as NSString
        let fullRange = NSRange(location: 0, length: ns.length)

        let kern = SettingsStore.shared.letterSpacing
        tv.textStorage?.beginEditing()
        var attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: theme.foreground,
        ]
        if kern != 0 { attrs[.kern] = kern }
        tv.textStorage?.setAttributes(attrs, range: fullRange)

        applyListMarkers(tv: tv, text: text, theme: theme)
        applyLinkHighlighting(tv: tv, text: text, theme: theme)
        applyHighlightMarkers(tv: tv, text: text, theme: theme)

        tv.textStorage?.endEditing()
        applyWrapIndent(to: tv, font: font)

        lastHighlightedText = text
        lastLanguage = language
        lastAppearance = appearanceKey
    }

    // Custom attribute key for clickable link URLs
    static let linkURLKey = NSAttributedString.Key("NibLinkURL")

    // Pre-compiled regex for URL highlighting
    private static let urlRegex = try! NSRegularExpression(
        pattern: "https?://\\S*[a-zA-Z0-9/\\-_~=#%&]", options: []
    )

    // Pre-compiled regex for list marker highlighting
    private static let bulletMarkerRegex = try! NSRegularExpression(
        pattern: "^[ \\t]*[-*](?= )", options: .anchorsMatchLines
    )
    private static let orderedMarkerRegex = try! NSRegularExpression(
        pattern: "^[ \\t]*\\d+\\.(?= )", options: .anchorsMatchLines
    )
    private static let checkboxRegex = try! NSRegularExpression(
        pattern: "^([ \\t]*[-*] )(\\[[ x]\\])( )(.*)",
        options: .anchorsMatchLines
    )

    // Pre-compiled regex for ==highlight== markers
    private static let highlightMarkerRegex = try! NSRegularExpression(
        pattern: "==[^=](?:[^=]|=[^=])*?==", options: []
    )

    /// `range` bounds the scan. For a large document it is the visible window,
    /// so these passes no longer walk the whole file on every keystroke.
    private func applyListMarkers(
        tv: EditorTextView, text: String, theme: EditorTheme, range: NSRange? = nil
    ) {
        guard language == "plain" || language == "markdown" else { return }

        let ns = text as NSString
        let fullRange = range ?? NSRange(location: 0, length: ns.length)
        let dashColor = theme.bulletDashColor
        let checkboxColor = theme.checkboxColor

        let store = SettingsStore.shared

        // Bullet dashes and asterisks
        if store.bulletListsEnabled {
            for match in Self.bulletMarkerRegex.matches(in: text, range: fullRange) {
                let r = match.range
                let markerRange = NSRange(location: r.location + r.length - 1, length: 1)
                tv.textStorage?.addAttribute(.foregroundColor, value: dashColor, range: markerRange)
            }
        }

        // Ordered numbers
        if store.numberedListsEnabled {
            for match in Self.orderedMarkerRegex.matches(in: text, range: fullRange) {
                let r = match.range
                tv.textStorage?.addAttribute(.foregroundColor, value: dashColor, range: r)
            }
        }

        // Checkbox styling
        guard store.checklistsEnabled else { return }
        for match in Self.checkboxRegex.matches(in: text, range: fullRange) {
            let bracketRange = match.range(at: 2)
            tv.textStorage?.addAttribute(.foregroundColor, value: checkboxColor, range: bracketRange)

            let bracketText = ns.substring(with: bracketRange)
            if bracketText == "[x]" {
                // Dim the entire line (prefix + content) for checked items
                let lineRange = match.range
                tv.textStorage?.addAttribute(.foregroundColor, value: theme.foreground.withAlphaComponent(0.4), range: lineRange)
                // Re-apply checkbox color on brackets so they stay visible
                tv.textStorage?.addAttribute(.foregroundColor, value: checkboxColor.withAlphaComponent(0.4), range: bracketRange)
                // Strikethrough on content
                let contentRange = match.range(at: 4)
                if contentRange.length > 0 {
                    tv.textStorage?.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: contentRange)
                    tv.textStorage?.addAttribute(.strikethroughColor, value: theme.foreground.withAlphaComponent(0.4), range: contentRange)
                }
            }
        }
    }

    private func applyHighlightMarkers(
        tv: EditorTextView, text: String, theme: EditorTheme, range: NSRange? = nil
    ) {
        guard language == "plain" || language == "markdown" else { return }

        let ns = text as NSString
        let fullRange = range ?? NSRange(location: 0, length: ns.length)
        let bgColor = theme.highlightMarkerBackground

        for match in Self.highlightMarkerRegex.matches(in: text, range: fullRange) {
            tv.textStorage?.addAttribute(.backgroundColor, value: bgColor, range: match.range)
        }
    }

    private func applyLinkHighlighting(
        tv: EditorTextView, text: String, theme: EditorTheme, range: NSRange? = nil
    ) {
        guard SettingsStore.shared.clickableLinks else { return }
        guard language == "plain" || language == "markdown" else { return }

        let ns = text as NSString
        let fullRange = range ?? NSRange(location: 0, length: ns.length)
        let linkColor = theme.linkColor

        for match in Self.urlRegex.matches(in: text, range: fullRange) {
            let r = match.range
            tv.textStorage?.addAttribute(.foregroundColor, value: linkColor, range: r)
            tv.textStorage?.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: r)
            tv.textStorage?.addAttribute(.underlineColor, value: linkColor, range: r)
            let urlString = ns.substring(with: r)
            tv.textStorage?.addAttribute(Self.linkURLKey, value: urlString, range: r)
        }
    }

    // MARK: - Visible-region highlighting

    /// Large documents are coloured window by window, so scrolling into an
    /// un-highlighted region has to trigger a new pass — otherwise the text
    /// below the fold stays flat. The observer is debounced: a scroll produces
    /// a notification per frame, and highlighting per frame would be worse than
    /// the stall this is fixing.
    func observeScrolling() {
        guard scrollObserver == nil, let tv = textView else { return }
        guard let scrollView = tv.enclosingScrollView else { return }
        scrollView.contentView.postsBoundsChangedNotifications = true
        scrollObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: scrollView.contentView,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.scheduleVisibleRegionRefresh()
            }
        }
    }

    private func scheduleVisibleRegionRefresh() {
        guard let tv = textView else { return }
        guard (tv.string as NSString).length > Self.fullHighlightLimit else { return }
        guard let visible = visibleCharacterRange(of: tv, in: tv.string) else { return }

        // Already coloured over this window — nothing to do.
        if let last = lastHighlightedRange, NSLocationInRange(visible.location, last),
           NSLocationInRange(NSMaxRange(visible) - 1, last) {
            return
        }

        scrollRefresh?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.rehighlight() }
        }
        scrollRefresh = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    /// Characters currently on screen, widened by `highlightMargin` lines at
    /// each end so a small scroll does not force another pass.
    ///
    /// Returns nil when the layout manager has no usable geometry yet (first
    /// layout), so the caller falls back to a full highlight instead of
    /// colouring nothing.
    func visibleCharacterRange(of tv: NSTextView, in text: String) -> NSRange? {
        guard let lm = tv.layoutManager, let container = tv.textContainer else { return nil }
        let glyphRange = lm.glyphRange(forBoundingRect: tv.visibleRect, in: container)
        guard glyphRange.length > 0 else { return nil }
        let charRange = lm.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
        let ns = text as NSString
        guard ns.length > 0 else { return nil }

        var start = min(charRange.location, ns.length - 1)
        var end = min(charRange.location + charRange.length, ns.length)

        // Widen by whole lines so the lexer never starts or ends mid-token.
        for _ in 0..<Self.highlightMargin {
            guard start > 0 else { break }
            start = ns.lineRange(for: NSRange(location: start - 1, length: 0)).location
        }
        for _ in 0..<Self.highlightMargin {
            guard end < ns.length else { break }
            end = NSMaxRange(ns.lineRange(for: NSRange(location: end, length: 0)))
        }

        guard end > start else { return nil }
        return NSRange(location: start, length: end - start)
    }

    /// Expands `range` to whole lines and returns the slice plus its offset, so
    /// attributes can be shifted back into document coordinates.
    func lineAlignedSlice(_ text: String, range: NSRange) -> (text: String, offset: Int) {
        let ns = text as NSString
        guard ns.length > 0 else { return ("", 0) }
        let clamped = NSIntersectionRange(range, NSRange(location: 0, length: ns.length))
        guard clamped.length > 0 else { return ("", 0) }
        let lineRange = ns.lineRange(for: clamped)
        return (ns.substring(with: lineRange), lineRange.location)
    }

    func applyWrapIndent(to textView: EditorTextView, font: NSFont) {
        guard let storage = textView.textStorage else { return }
        let ns = storage.string as NSString
        let totalLength = ns.length
        guard totalLength > 0 else { return }
        let wrapStart = CFAbsoluteTimeGetCurrent()

        let settings = SettingsStore.shared
        let tabWidth = settings.tabWidth
        let spaceWidth = (" " as NSString).size(withAttributes: [.font: font]).width
        let tabPixelWidth = spaceWidth * CGFloat(tabWidth)

        let lineSpacingMultiplier = settings.lineSpacing
        let naturalLineHeight = ceil(font.ascender - font.descender + font.leading)
        let extraLineSpacing = (lineSpacingMultiplier - 1.0) * naturalLineHeight

        // Set default paragraph style so newly typed lines inherit correct spacing
        let defaultPara = NSMutableParagraphStyle()
        if extraLineSpacing > 0 { defaultPara.lineSpacing = extraLineSpacing }
        textView.defaultParagraphStyle = defaultPara
        var typingAttrs = textView.typingAttributes
        typingAttrs[.paragraphStyle] = defaultPara
        textView.typingAttributes = typingAttrs

        storage.beginEditing()
        var pos = 0
        while pos < totalLength {
            let lineRange = ns.lineRange(for: NSRange(location: pos, length: 0))
            let lineText = ns.substring(with: lineRange)

            var indent: CGFloat = 0
            var i = lineRange.location
            let lineEnd = lineRange.location + lineRange.length
            while i < lineEnd {
                let ch = ns.character(at: i)
                if ch == 0x20 { indent += spaceWidth }
                else if ch == 0x09 { indent += tabPixelWidth }
                else { break }
                i += 1
            }

            // For list lines, indent wrapped text to content start (past the prefix)
            var headIndent = indent
            let cleanLine = lineText.hasSuffix("\n") ? String(lineText.dropLast()) : lineText
            if (language == "plain" || language == "markdown"),
               let match = ListHelper.parseLine(cleanLine), ListHelper.isKindEnabled(match.kind) {
                headIndent = CGFloat(match.contentStart) * spaceWidth
            }

            let para = NSMutableParagraphStyle()
            para.headIndent = headIndent
            if extraLineSpacing > 0 {
                para.lineSpacing = extraLineSpacing
            }
            storage.addAttribute(.paragraphStyle, value: para, range: lineRange)

            pos = lineRange.location + lineRange.length
        }
        storage.endEditing()
        let wrapElapsed = (CFAbsoluteTimeGetCurrent() - wrapStart) * 1000
        if wrapElapsed > 4 {
            dlog("[Perf] applyWrapIndent: %.1fms (%d chars)", wrapElapsed, totalLength)
        }
    }

    // MARK: - NSTextViewDelegate

    func textDidChange(_ notification: Notification) {
        guard let tv = notification.object as? EditorTextView else { return }
        let text = tv.string
        tv.onTextChange?(text)
        tv.updateLineHighlight()
        scheduleHighlightIfNeeded(text: text)
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        textView?.updateLineHighlight()
    }
}
