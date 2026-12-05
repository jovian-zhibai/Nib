import Foundation

struct LanguageDetector {
    static let shared = LanguageDetector()
    private init() {}

    /// Dedicated HighlightJS instance for auto-detection (separate from the shared
    /// instance used by SyntaxHighlightCoordinator, since JSContext isn't thread-safe).
    private static let hljs = HighlightJS()

    private let extensionMap: [String: String] = [
        "swift": "swift",
        "py": "python",
        "js": "javascript",
        "jsx": "javascript",
        "ts": "typescript",
        "tsx": "typescript",
        "html": "html",
        "htm": "html",
        "css": "css",
        "c": "c",
        "cpp": "cpp",
        "cc": "cpp",
        "hpp": "cpp",
        "h": "c",
        "cs": "csharp",
        "json": "json",
        "md": "markdown",
        "markdown": "markdown",
        "sh": "bash",
        "bash": "bash",
        "zsh": "zsh",
        "java": "java",
        "kt": "kotlin",
        "kts": "kotlin",
        "go": "go",
        "rb": "ruby",
        "rs": "rust",
        "sql": "sql",
        "xml": "xml",
        "yaml": "yaml",
        "yml": "yaml",
        "toml": "toml",
        "m": "objective-c",
        "mm": "objective-c",
        "php": "php",
        "ps1": "powershell",
        "txt": "plain",
    ]

    static let allLanguages: [String] = [
        "plain", "swift", "python", "javascript", "typescript", "html", "css",
        "c", "cpp", "csharp", "json", "markdown", "bash", "zsh", "java",
        "kotlin", "go", "ruby", "rust", "sql", "xml", "yaml", "toml",
        "objective-c", "php", "powershell",
    ]

    /// highlight.js names for auto-detect subset — maps back to our canonical names.
    /// Most are identical; only list exceptions here.
    private static let hljsToCanonical: [String: String] = [
        "objectivec": "objective-c",
    ]

    /// Languages excluded from auto-detect (too many false positives on plain text).
    /// These are still detected by file extension.
    private static let autoDetectExcluded: Set<String> = ["plain", "zsh", "sql", "css", "markdown", "kotlin", "csharp"]

    /// Minimum relevance score from highlight.js auto-detect to accept a result.
    ///
    /// highlight.js relevance is an unbounded integer that accumulates as the
    /// highlighter matches language-specific keywords and modes.  Rough guide:
    ///   0–4   very low confidence, almost certainly a false positive
    ///   5–7   moderate, unreliable for short or mixed text
    ///   8+    decent confidence, multiple distinctive features matched
    ///   15+   high confidence
    ///
    /// Default threshold is 8.  Per-language overrides below for languages that
    /// need a higher (or could tolerate a lower) bar.
    private static let defaultRelevanceThreshold = 8

    private static let relevanceThreshold: [String: Int] = [
        "swift": 10,     // common English words overlap Swift keywords
    ]

    /// Languages to pass as subset to highlightAuto (using highlight.js identifiers).
    private static let autoDetectSubset: [String] = {
        allLanguages.compactMap { lang in
            if autoDetectExcluded.contains(lang) { return nil }
            return hljsToCanonical.first(where: { $0.value == lang })?.key ?? lang
        }
    }()

    struct Result {
        let lang: String
        let confidence: Int
    }

    func detect(text: String, name: String?, fileURL: URL?) -> Result {
        // Extension-based detection (strong signal)
        let ext: String? = {
            if let url = fileURL { return url.pathExtension.lowercased() }
            if let name = name {
                let parts = name.split(separator: ".")
                return parts.count > 1 ? String(parts.last!).lowercased() : nil
            }
            return nil
        }()

        if let ext, let lang = extensionMap[ext] {
            return Result(lang: lang, confidence: 100)
        }

        // Delegate to highlight.js auto-detection (restricted to our supported languages).
        // Cap the input: this runs synchronously on the main thread and hljs
        // auto-detection over a large pasted document hangs the UI for seconds –
        // the first 20k characters carry all the signal detection needs.
        let sample = text.count > 20_000 ? String(text.prefix(20_000)) : text
        let isMarkdown = Self.looksLikeMarkdown(sample)
        let hasStrongMD = Self.hasStrongMarkdownEvidence(sample)

        // Strong markdown signals (blockquote, bold, link, checklist, table,
        // fenced code, ==highlight==) override generic auto-detection. Without
        // this, CJK markdown gets mis-detected as a code language – e.g. "# "
        // headings are read as Python comments by hljs, and Chinese prose has few
        // ASCII spaces so looksLikeProse() can't flag it as prose to block that.
        if isMarkdown, hasStrongMD {
            return Result(lang: "markdown", confidence: 10)
        }

        let detectionSample = isMarkdown
            ? Self.removingMarkdownCodeBlocks(from: sample, removeIndentedCode: hasStrongMD)
            : sample
        if let auto = Self.hljs.highlightAuto(detectionSample, subset: Self.autoDetectSubset) {
            let isProse = Self.looksLikeProse(detectionSample)
            let canonical = Self.hljsToCanonical[auto.language] ?? auto.language
            let preview = String(text.prefix(80)).replacingOccurrences(of: "\n", with: "\\n")
            dlog("[AutoDetect] lang=%@ relevance=%d prose=%d ext=%@ text=\"%@\"",
                  canonical, auto.relevance, isProse ? 1 : 0, ext ?? "(none)", preview)
            let threshold = Self.relevanceThreshold[canonical] ?? Self.defaultRelevanceThreshold
            if auto.relevance >= threshold && !isProse {
                return Result(lang: canonical, confidence: auto.relevance)
            }
        }

        // Markdown content detection — excluded from highlight.js auto-detect
        // because it produces false positives, but targeted patterns are reliable.
        if isMarkdown {
            return Result(lang: "markdown", confidence: 10)
        }

        return Result(lang: "plain", confidence: 0)
    }

    /// Markdown patterns that do not commonly overlap source-code comments.
    private static let strongMarkdownPatternSources = [
        "(?:^|\\n) {0,3}(?:`{3,}|~{3,})[^\\n]*", // fenced code block
        "\\*\\*[^*]+\\*\\*",                   // **bold**
        "(?:^|\\n)- \\[[ xX]\\] ",             // - [ ] checklist
        "\\[[^\\]]+\\]\\([^)]+\\)",             // [link](url)
        "==[^=]+==",                              // ==highlight==
        "(?:^|\\n)> ",                           // > blockquote
        "(?:^|\\n)[ \\t]*\\|?[ \\t]*:?-{3,}:?[ \\t]*(?:\\|[ \\t]*:?-{3,}:?[ \\t]*)+\\|?", // table separator
    ]

    private static let markdownHeadingPatternSource = "(?:^|\\n)#{1,6} \\S"
    private static let markdownHeadingPattern = try! NSRegularExpression(pattern: markdownHeadingPatternSource)
    private static let strongMarkdownPatterns = strongMarkdownPatternSources.map {
        try! NSRegularExpression(pattern: $0)
    }

    /// Returns true when text contains distinctive markdown syntax.
    private static let markdownPatterns = (strongMarkdownPatternSources + [markdownHeadingPatternSource]).map {
        try! NSRegularExpression(pattern: $0)
    }

    private static func looksLikeMarkdown(_ text: String) -> Bool {
        let range = NSRange(location: 0, length: min((text as NSString).length, 4000))
        for pattern in markdownPatterns {
            if pattern.firstMatch(in: text, range: range) != nil {
                return true
            }
        }
        return false
    }

    private static func hasStrongMarkdownEvidence(_ text: String) -> Bool {
        let range = NSRange(location: 0, length: min((text as NSString).length, 4000))
        if strongMarkdownPatterns.contains(where: { $0.firstMatch(in: text, range: range) != nil }) {
            return true
        }

        guard markdownHeadingPattern.firstMatch(in: text, range: range) != nil else { return false }
        return text.components(separatedBy: "\n").contains { rawLine in
            guard !rawLine.hasPrefix("\t"), !rawLine.hasPrefix("    ") else { return false }
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.hasPrefix("#"), line.split(separator: " ").count >= 2 else { return false }
            // ASCII and CJK full-width sentence endings (Chinese prose has no spaces)
            return line.last.map { ".!?。！？".contains($0) } ?? false
        }
    }

    /// Removes code embedded in a Markdown document before generic language
    /// auto-detection. Embedded code can otherwise outweigh the surrounding
    /// Markdown and make the preview disappear as the block grows.
    private static func removingMarkdownCodeBlocks(from text: String, removeIndentedCode: Bool) -> String {
        var openFence: (character: Character, length: Int)?

        return text.components(separatedBy: "\n").map { line in
            if let fence = fence(in: line) {
                if let activeFence = openFence {
                    if fence.character == activeFence.character,
                       fence.length >= activeFence.length,
                       fence.remainder.allSatisfy({ $0.isWhitespace }) {
                        openFence = nil
                    }
                } else {
                    openFence = (fence.character, fence.length)
                }
                return ""
            }

            if openFence != nil
                || (removeIndentedCode && (line.hasPrefix("\t") || line.hasPrefix("    "))) {
                return ""
            }
            return line
        }.joined(separator: "\n")
    }

    private static func fence(in line: String) -> (character: Character, length: Int, remainder: Substring)? {
        let leadingSpaces = line.prefix { $0 == " " }.count
        guard leadingSpaces <= 3 else { return nil }

        let content = line.dropFirst(leadingSpaces)
        guard let character = content.first, character == "`" || character == "~" else { return nil }
        let length = content.prefix { $0 == character }.count
        guard length >= 3 else { return nil }
        return (character, length, content.dropFirst(length))
    }

    /// Returns true when text is predominantly natural-language prose.
    /// Prose lines tend to have many space-separated words (8+), while code lines
    /// are short and punctuation-heavy.  If ≥ 30 % of non-empty lines are "long"
    /// (8+ words), we treat the text as prose and skip highlight.js auto-detection.
    private static func looksLikeProse(_ text: String) -> Bool {
        let lines = text.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard lines.count >= 3 else {
            dlog("[AutoDetect] prose=NO (only %d non-empty lines, need 3+)", lines.count)
            return false
        }
        let longLines = lines.filter { isLongProseLine($0) }.count
        let ratio = Double(longLines) / Double(lines.count)
        let result = ratio >= 0.3
        dlog("[AutoDetect] prose=%@ lines=%d longLines=%d ratio=%.1f%% wordCounts=%@",
              result ? "YES" : "NO", lines.count, longLines, ratio * 100,
              lines.prefix(10).map { "\($0.split(separator: " ").count)" }.joined(separator: ","))
        return result
    }

    /// Treats a line as "long prose" when it has ≥ 8 ASCII space-separated words,
    /// OR ≥ 3 "words" and ≥ 12 CJK characters (Chinese text rarely uses spaces).
    private static func isLongProseLine(_ line: String) -> Bool {
        let asciiWords = line.split(separator: " ").count
        if asciiWords >= 8 { return true }

        let cjkCount = line.unicodeScalars.filter { scalar in
            (0x4E00...0x9FFF).contains(scalar.value)      // CJK Unified Ideographs
                || (0x3400...0x4DBF).contains(scalar.value) // CJK Extension A
        }.count
        return asciiWords >= 3 && cjkCount >= 12
    }

    func detectFromExtension(name: String) -> String? {
        let parts = name.split(separator: ".")
        guard parts.count > 1, let ext = parts.last else { return nil }
        return extensionMap[String(ext).lowercased()]
    }

    // MARK: - Highlightr language mapping

    private static let highlightrMap: [String: String] = [
        "objective-c": "objectivec",
        "zsh": "bash",
        "plain": "",
    ]

    func highlightrLanguage(for lang: String) -> String? {
        if lang == "plain" { return nil }
        return Self.highlightrMap[lang] ?? lang
    }
}
