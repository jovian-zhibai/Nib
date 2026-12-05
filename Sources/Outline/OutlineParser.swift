import Foundation

struct OutlineParser {
    private static let languageParsers: [String: LanguageParser] = [
        "markdown": .markdown,
        "swift": .swift,
        "objectivec": .objc,
        "objc": .objc,
        "c": .cFamily,
        "cpp": .cFamily,
        "c++": .cFamily,
        "python": .python,
        "javascript": .jsTs,
        "typescript": .jsTs,
        "jsx": .jsTs,
        "tsx": .jsTs,
        "java": .java,
        "kotlin": .kotlin,
        "rust": .rust,
        "ruby": .ruby,
        "php": .php,
        "go": .go,
        "yaml": .yaml,
        "json": .json,
        "xml": .xml,
        "html": .html,
        "sql": .sql,
    ]

    func parse(_ text: String, language: String?) -> [OutlineItem] {
        let parser = language.flatMap { Self.languageParsers[$0.lowercased()] } ?? .generic
        return parser.parse(text)
    }
}

private struct LanguageParser {
    let patterns: [OutlinePattern]
    /// Markdown-like sources need fenced code blocks and YAML front matter
    /// removed first: a `# comment` inside a code fence must not become an
    /// outline heading, or every heading after it shifts by one and the
    /// outline jumps to the wrong place in the preview.
    var skipsMarkdownBlocks: Bool = false

    func parse(_ text: String) -> [OutlineItem] {
        var items: [OutlineItem] = []
        let ns = text as NSString
        let fullRange = NSRange(location: 0, length: ns.length)

        for pattern in patterns {
            pattern.extract(text: text, ns: ns, range: fullRange, items: &items)
        }

        var result = items
        if skipsMarkdownBlocks {
            let excluded = MarkdownBlockScanner.excludedRanges(in: ns)
            if !excluded.isEmpty {
                result = result.filter { item in
                    !excluded.contains { NSLocationInRange(item.range.location, $0) }
                }
            }
        }

        result.sort { $0.range.location < $1.range.location || ($0.range.location == $1.range.location && $0.range.length < $1.range.length) }
        return result.removingDuplicateIDs
    }
}

/// Finds the UTF-16 ranges of YAML front matter and fenced code blocks so the
/// markdown outline can ignore anything written inside them.
private enum MarkdownBlockScanner {
    static func excludedRanges(in ns: NSString) -> [NSRange] {
        var ranges: [NSRange] = []
        let length = ns.length
        guard length > 0 else { return ranges }

        var cursor = 0
        var lineNumber = 0
        var frontmatterStart: Int?
        var fenceChar: Character?
        var fenceStart = 0

        while cursor < length {
            let lineRange = ns.lineRange(for: NSRange(location: cursor, length: 0))
            let rawLine = ns.substring(with: lineRange)
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)

            if let start = frontmatterStart {
                // Front matter ends at the closing `---` / `...` line.
                if lineNumber > 0 && (line == "---" || line == "...") {
                    ranges.append(NSRange(
                        location: start,
                        length: lineRange.location + lineRange.length - start
                    ))
                    frontmatterStart = nil
                }
            } else if lineNumber == 0 && line == "---" {
                frontmatterStart = 0
            } else if let open = fenceChar {
                if let (char, rest) = fenceMarker(line), char == open, rest.isEmpty {
                    ranges.append(NSRange(
                        location: fenceStart,
                        length: lineRange.location + lineRange.length - fenceStart
                    ))
                    fenceChar = nil
                }
            } else if let (char, _) = fenceMarker(line) {
                fenceChar = char
                fenceStart = lineRange.location
            }

            cursor = lineRange.location + lineRange.length
            lineNumber += 1
        }

        // Unclosed front matter / fence runs to the end of the document.
        if let start = frontmatterStart {
            ranges.append(NSRange(location: start, length: length - start))
        }
        if fenceChar != nil {
            ranges.append(NSRange(location: fenceStart, length: length - fenceStart))
        }
        return ranges
    }

    /// Returns the fence character and the trimmed info string, or nil when the
    /// line is not a fence. Only backtick and tilde fences count as code.
    private static func fenceMarker(_ line: String) -> (Character, String)? {
        guard let first = line.first, first == "`" || first == "~" else { return nil }
        var count = 0
        for ch in line {
            if ch == first { count += 1 } else { break }
        }
        guard count >= 3 else { return nil }
        let info = String(line.dropFirst(count)).trimmingCharacters(in: .whitespaces)
        return (first, info)
    }
}

private struct OutlinePattern {
    let regex: NSRegularExpression
    let kind: OutlineItem.Kind?
    let indentLevel: Int
    let titleGroup: Int
    let isSeparator: Bool
    let isMark: Bool

    func extract(text: String, ns: NSString, range: NSRange, items: inout [OutlineItem]) {
        for match in regex.matches(in: text, range: range) {
            if isSeparator {
                items.append(.separator(range: match.range))
                continue
            }

            let titleRange = match.range(at: titleGroup)
            guard titleRange.location != NSNotFound else { continue }
            let title = ns.substring(with: titleRange).trimmingCharacters(in: .whitespaces)
            guard !title.isEmpty else { continue }

            let itemKind: OutlineItem.Kind? = isMark ? .mark : kind
            let indent = OutlineItem.Indent.level(indentLevel)
            items.append(OutlineItem(title: title, range: match.range, kind: itemKind, indent: indent))
        }
    }
}

private extension LanguageParser {
    static func regex(_ pattern: String, options: NSRegularExpression.Options = .anchorsMatchLines) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: options)
    }

    static func pattern(regex: String, kind: OutlineItem.Kind? = nil, titleGroup: Int = 1, indentLevel: Int = 0, isSeparator: Bool = false, isMark: Bool = false) -> OutlinePattern {
        OutlinePattern(
            regex: Self.regex(regex),
            kind: kind,
            indentLevel: indentLevel,
            titleGroup: titleGroup,
            isSeparator: isSeparator,
            isMark: isMark
        )
    }

    // MARK: - Markdown

    static let markdown: LanguageParser = LanguageParser(patterns: [
        pattern(regex: "^#{6}\\s+(.+)", kind: .heading(6), indentLevel: 5),
        pattern(regex: "^#{5}\\s+(.+)", kind: .heading(5), indentLevel: 4),
        pattern(regex: "^#{4}\\s+(.+)", kind: .heading(4), indentLevel: 3),
        pattern(regex: "^#{3}\\s+(.+)", kind: .heading(3), indentLevel: 2),
        pattern(regex: "^#{2}\\s+(.+)", kind: .heading(2), indentLevel: 1),
        pattern(regex: "^#{1}\\s+(.+)", kind: .heading(1), indentLevel: 0),
        // Setext headings (`Title` underlined with === or ---). marked renders
        // these as <h1>/<h2> too, so the outline has to count them or the
        // numbering diverges from the preview.
        pattern(regex: "^([^#\\s][^\\n]*)\\n=+[ \\t]*$", kind: .heading(1), indentLevel: 0),
        pattern(regex: "^([^#\\s][^\\n]*)\\n-+[ \\t]*$", kind: .heading(2), indentLevel: 1),
        ], skipsMarkdownBlocks: true)

    // MARK: - Swift

    static let swift: LanguageParser = LanguageParser(patterns: [
        pattern(regex: "^(?:public|private|fileprivate|internal|open|package)?\\s*(?:class|struct|enum|actor)\\s+(\\w+)", kind: .container, indentLevel: 0),
        pattern(regex: "^(?:extension|protocol)\\s+(\\w+)", kind: .container, indentLevel: 0),
        pattern(regex: "^(?:public|private|fileprivate|internal|open|package)?\\s*(?:static|class)?\\s*func\\s+(\\w+)", kind: .function, indentLevel: 1),
        pattern(regex: "^(?:public|private|fileprivate|internal|open|package)?\\s*(?:static|class)?\\s*(?:var|let)\\s+(\\w+)", kind: .value, indentLevel: 1),
        pattern(regex: "^(?:public|private|fileprivate|internal|open|package)?\\s*(?:static|class)?\\s*(?:typealias|associatedtype)\\s+(\\w+)", kind: .value, indentLevel: 1),
        pattern(regex: "^\\s*init", kind: .function, titleGroup: 0, indentLevel: 1),
        pattern(regex: "^\\s*deinit", kind: .function, titleGroup: 0, indentLevel: 1),
        pattern(regex: "^\\s*subscript", kind: .function, titleGroup: 0, indentLevel: 1),
        markPattern,
        todoPattern,
        pattern(regex: "^(?:public|private|fileprivate|internal|open|package)?\\s*(?:enum|struct)\\s+(\\w+)\\s*:\\s*", kind: .container, indentLevel: 0),
    ])

    // MARK: - Objective-C

    static let objc: LanguageParser = LanguageParser(patterns: [
        pattern(regex: "^@(interface|implementation|protocol)\\s+(\\w+)", kind: .container, titleGroup: 2, indentLevel: 0),
        pattern(regex: "^@(property|dynamic|synthesize)", kind: .value, titleGroup: 0, indentLevel: 1),
        pattern(regex: "^-\\s*\\(.*\\)(\\w+)", kind: .function, titleGroup: 1, indentLevel: 1),
        pattern(regex: "^\\+\\s*\\(.*\\)(\\w+)", kind: .function, titleGroup: 1, indentLevel: 1),
        pragmaMarkPattern,
        todoPattern,
    ])

    // MARK: - C / C++

    static let cFamily: LanguageParser = LanguageParser(patterns: [
        pattern(regex: "^(?:class|struct|enum)\\s+(\\w+)", kind: .container, indentLevel: 0),
        pattern(regex: "^(?:typedef|using)\\s+", kind: .value, titleGroup: 0, indentLevel: 1),
        pattern(regex: "^(?:void|int|float|double|char|bool|long|short|unsigned|signed|size_t|ssize_t|auto|const|static|inline|virtual|override|final)\\s+[\\w*&]+\\s+(\\w+)\\s*\\(", kind: .function, indentLevel: 1),
        pragmaMarkPattern,
        todoPattern,
    ])

    // MARK: - Python

    static let python: LanguageParser = LanguageParser(patterns: [
        pattern(regex: "^class\\s+(\\w+)", kind: .container, indentLevel: 0),
        pattern(regex: "^def\\s+(\\w+)", kind: .function, indentLevel: 1),
        pattern(regex: "^async\\s+def\\s+(\\w+)", kind: .function, indentLevel: 1),
        pattern(regex: "^@\\w+", kind: .mark, titleGroup: 0, indentLevel: 0),
        todoPattern,
    ])

    // MARK: - JavaScript / TypeScript

    static let jsTs: LanguageParser = LanguageParser(patterns: [
        pattern(regex: "^class\\s+(\\w+)", kind: .container, indentLevel: 0),
        pattern(regex: "^function\\s+(\\w+)", kind: .function, indentLevel: 1),
        pattern(regex: "^async\\s+function\\s+(\\w+)", kind: .function, indentLevel: 1),
        pattern(regex: "^(?:export\\s+)?(?:const|let|var)\\s+(\\w+)", kind: .value, indentLevel: 1),
        pattern(regex: "^interface\\s+(\\w+)", kind: .container, indentLevel: 0),
        pattern(regex: "^type\\s+(\\w+)", kind: .container, indentLevel: 0),
        pattern(regex: "^enum\\s+(\\w+)", kind: .container, indentLevel: 0),
        pattern(regex: "^(?:export\\s+)?default\\s+(?:function|class)", kind: .function, titleGroup: 0, indentLevel: 1),
        todoPattern,
    ])

    // MARK: - Java

    static let java: LanguageParser = LanguageParser(patterns: [
        pattern(regex: "^(?:public|private|protected|static|final|abstract|sealed|non-sealed)?\\s*(?:class|interface|enum|@interface|record)\\s+(\\w+)", kind: .container, indentLevel: 0),
        pattern(regex: "^(?:public|private|protected|static|final|abstract|synchronized|native)?\\s*(?:\\w+[\\[\\]]*\\s+)?(\\w+)\\s*\\(", kind: .function, indentLevel: 1),
        pattern(regex: "^(?:public|private|protected|static|final|volatile|transient)?\\s*(?:\\w+[\\[\\]]*\\s+)(\\w+)\\s*(?:=|;)", kind: .value, indentLevel: 1),
        todoPattern,
    ])

    // MARK: - Kotlin

    static let kotlin: LanguageParser = LanguageParser(patterns: [
        pattern(regex: "^(?:public|private|protected|internal|data|sealed|open|abstract|inner|companion|value)?\\s*(?:class|interface|enum|object|sealed class|data class)\\s+(\\w+)", kind: .container, indentLevel: 0),
        pattern(regex: "^(?:public|private|protected|internal|override|open|suspend|inline|tailrec|operator|infix|external)?\\s*fun\\s+(\\w+)", kind: .function, indentLevel: 1),
        pattern(regex: "^(?:public|private|protected|internal)?\\s*(?:val|var)\\s+(\\w+)", kind: .value, indentLevel: 1),
        todoPattern,
    ])

    // MARK: - Rust

    static let rust: LanguageParser = LanguageParser(patterns: [
        pattern(regex: "^(?:pub\\s+)?(?:struct|enum|trait|impl|mod|union)\\s+(\\w+)", kind: .container, indentLevel: 0),
        pattern(regex: "^fn\\s+(\\w+)", kind: .function, indentLevel: 1),
        pattern(regex: "^const\\s+(\\w+)", kind: .value, indentLevel: 1),
        pattern(regex: "^static\\s+(?:mut\\s+)?(\\w+)", kind: .value, indentLevel: 1),
        pattern(regex: "^type\\s+(\\w+)", kind: .container, indentLevel: 0),
        pattern(regex: "^unsafe\\s+", kind: .mark, titleGroup: 0, indentLevel: 0),
        todoPattern,
    ])

    // MARK: - Ruby

    static let ruby: LanguageParser = LanguageParser(patterns: [
        pattern(regex: "^(?:class|module)\\s+(\\S+)", kind: .container, indentLevel: 0),
        pattern(regex: "^def\\s+(\\S+)", kind: .function, indentLevel: 1),
        pattern(regex: "^attr_(?:reader|writer|accessor)\\s+(:\\w+)", kind: .value, indentLevel: 1),
        todoPattern,
    ])

    // MARK: - PHP

    static let php: LanguageParser = LanguageParser(patterns: [
        pattern(regex: "^(?:abstract|final|readonly)?\\s*(?:class|interface|trait|enum)\\s+(\\w+)", kind: .container, indentLevel: 0),
        pattern(regex: "^(?:public|private|protected|static|abstract|final)?\\s*function\\s+(\\w+)", kind: .function, indentLevel: 1),
        pattern(regex: "^(?:public|private|protected|static|readonly)?\\s*(?:string|int|float|bool|array|void|mixed|\\w+)\\s+\\$(\\w+)", kind: .value, indentLevel: 1),
        todoPattern,
    ])

    // MARK: - Go

    static let go: LanguageParser = LanguageParser(patterns: [
        pattern(regex: "^type\\s+(\\w+)\\s+(?:struct|interface)", kind: .container, indentLevel: 0),
        pattern(regex: "^func\\s+(?:\\([^)]*\\)\\s+)?(\\w+)", kind: .function, indentLevel: 1),
        pattern(regex: "^type\\s+(\\w+)\\s", kind: .container, indentLevel: 0),
        pattern(regex: "^const\\s+(\\w+)", kind: .value, indentLevel: 1),
        pattern(regex: "^var\\s+(\\w+)", kind: .value, indentLevel: 1),
        todoPattern,
    ])

    // MARK: - YAML

    static let yaml: LanguageParser = LanguageParser(patterns: [
        pattern(regex: "^#{1,6}\\s+(.+)", kind: .heading(nil), indentLevel: 0),
        pattern(regex: "^([a-zA-Z_][a-zA-Z0-9_-]*)\\s*:", kind: .container, indentLevel: 0),
    ])

    // MARK: - JSON

    static let json: LanguageParser = LanguageParser(patterns: [
        pattern(regex: "^\\s*\"(\\w+)\"\\s*:", kind: .value, indentLevel: 0),
    ])

    // MARK: - XML / HTML

    static let xml: LanguageParser = LanguageParser(patterns: [
        pattern(regex: "<(\\w+)[^>]*>", kind: .container, indentLevel: 0),
    ])

    static let html: LanguageParser = LanguageParser(patterns: [
        pattern(regex: "<(h[1-6]|section|article|nav|aside|header|footer|main|div|table|form)[^>]*>", kind: .heading(nil), indentLevel: 0),
        pattern(regex: "<(\\w+)[^>]*id=\"(\\w+)\"[^>]*>", kind: .container, titleGroup: 2, indentLevel: 0),
    ])

    // MARK: - SQL

    static let sql: LanguageParser = LanguageParser(patterns: [
        pattern(regex: "^(?:CREATE|ALTER|DROP)\\s+(?:TABLE|VIEW|INDEX|FUNCTION|PROCEDURE|TRIGGER|EVENT)\\s+(?:IF\\s+NOT\\s+EXISTS\\s+)?(?:`?\\w+`?\\.)?`?(\\w+)`?", kind: .container, indentLevel: 0, options: [.anchorsMatchLines, .caseInsensitive]),
        pattern(regex: "^(?:SELECT|INSERT|UPDATE|DELETE|REPLACE|MERGE)\\s", kind: .function, titleGroup: 0, indentLevel: 1, options: [.anchorsMatchLines, .caseInsensitive]),
    ])

    // MARK: - Generic (plain text, unknown languages)

    static let generic: LanguageParser = LanguageParser(patterns: [
        pattern(regex: "^#{1,6}\\s+(.+)", kind: .heading(nil), indentLevel: 0),
        markPattern,
        todoPattern,
    ], skipsMarkdownBlocks: true)

    // MARK: - Shared patterns

    static let markPattern = pattern(
        regex: "^(?:\\/{2,}|#)\\s*MARK:\\s*(?:-\\s*)?(.+)$",
        indentLevel: 0,
        isMark: true
    )

    static let todoPattern = pattern(
        regex: "^(?:\\/{2,}|#|--|%)\\s*(TODO|FIXME|HACK|XXX|NOTE|BUG|OPTIMIZE|REVIEW):\\s*(.+)$",
        kind: .mark,
        titleGroup: 2,
        indentLevel: 0
    )

    static let pragmaMarkPattern = pattern(
        regex: "^#pragma\\s+mark\\s+(?:-\\s*)?(.+)$",
        indentLevel: 0,
        isMark: true,
        options: .anchorsMatchLines
    )
}

private extension LanguageParser {
    static func pattern(regex: String, kind: OutlineItem.Kind? = nil, titleGroup: Int = 1, indentLevel: Int = 0, isSeparator: Bool = false, isMark: Bool = false, options: NSRegularExpression.Options = .anchorsMatchLines) -> OutlinePattern {
        OutlinePattern(
            regex: try! NSRegularExpression(pattern: regex, options: options),
            kind: kind,
            indentLevel: indentLevel,
            titleGroup: titleGroup,
            isSeparator: isSeparator,
            isMark: isMark
        )
    }
}