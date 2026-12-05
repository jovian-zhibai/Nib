import Foundation

/// Lightweight, testable statistics for a tab's content.
struct TabStats: Equatable {
    let words: Int
    let charactersWithSpaces: Int
    let charactersWithoutSpaces: Int
    let sentences: Int
    let paragraphs: Int
    let lines: Int
    /// Estimated reading time in whole seconds.
    let readingSeconds: Int

    static let wordsPerMinute = 200

    static func compute(content: String) -> TabStats {
        let charactersWithSpaces = content.count
        let charactersWithoutSpaces = content.filter { !$0.isWhitespace }.count
        let words = content.split(whereSeparator: { $0.isWhitespace }).count
        let lines = content.isEmpty ? 0 : content.reduce(1) { $0 + ($1 == "\n" ? 1 : 0) }
        let paragraphs = content
            .split(whereSeparator: { $0.isNewline })
            .filter { !$0.allSatisfy(\.isWhitespace) }
            .count

        var sentences = 0
        content.enumerateSubstrings(in: content.startIndex..<content.endIndex, options: .bySentences) { substring, _, _, _ in
            if let substring, !substring.allSatisfy(\.isWhitespace) { sentences += 1 }
        }

        let readingSeconds = Int((Double(words) / Double(wordsPerMinute) * 60).rounded())

        return TabStats(
            words: words,
            charactersWithSpaces: charactersWithSpaces,
            charactersWithoutSpaces: charactersWithoutSpaces,
            sentences: sentences,
            paragraphs: paragraphs,
            lines: lines,
            readingSeconds: readingSeconds
        )
    }

    /// The three numbers the status bar shows, computed once per pause.
    struct Counts: Equatable {
        let words: Int
        let chars: Int
        let lines: Int
        let minutes: Int

        static let zero = Counts(words: 0, chars: 0, lines: 0, minutes: 1)
    }

    static func counts(of text: String) -> Counts {
        let words = displayWordCount(text)
        let lines = text.isEmpty ? 0 : text.reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
        return Counts(
            words: words,
            chars: text.count,
            lines: lines,
            minutes: max(1, Int((Double(words) / 300.0).rounded()))
        )
    }

    /// Word count for display: every CJK ideograph / kana counts as one word,
    /// consecutive Latin characters count as one word. The plain `words` split
    /// on whitespace, which turns a whole Chinese paragraph into a single word —
    /// fine for reading-time math on English, misleading in a status bar.
    static func displayWordCount(_ text: String) -> Int {
        var count = 0
        var inLatinRun = false
        for scalar in text.unicodeScalars {
            let v = scalar.value
            let isCJK = (0x3040...0x30FF).contains(v)
                || (0x3400...0x4DBF).contains(v)
                || (0x4E00...0x9FFF).contains(v)
                || (0xF900...0xFAFF).contains(v)
            if isCJK {
                count += 1
                inLatinRun = false
            } else if Self.isLatinWordCharacter(v) {
                if !inLatinRun {
                    count += 1
                    inLatinRun = true
                }
            } else {
                inLatinRun = false
            }
        }
        return count
    }

    /// Hot path: the status bar recounts the whole document on every keystroke,
    /// so this avoids `CharacterSet` per scalar.
    static func isLatinWordCharacter(_ v: UInt32) -> Bool {
        if v < 128 {
            let isDigit = v >= 48 && v <= 57
            let isUpper = v >= 65 && v <= 90
            let isLower = v >= 97 && v <= 122
            return isDigit || isUpper || isLower || v == 95 || v == 39
        }
        guard let scalar = Unicode.Scalar(v) else { return false }
        return CharacterSet.alphanumerics.contains(scalar)
    }

    /// Reading time formatted as "Xm Ys".
    var readingTimeText: String {
        "\(readingSeconds / 60)m \(readingSeconds % 60)s"
    }

    /// Maps a highlight.js language id to a human-readable format name.
    static func displayName(forLanguage id: String) -> String {
        languageNames[id] ?? id.capitalized
    }

    private static let languageNames: [String: String] = [
        "plain": "Plain text",
        "markdown": "Markdown",
        "javascript": "JavaScript",
        "typescript": "TypeScript",
        "python": "Python",
        "swift": "Swift",
        "java": "Java",
        "kotlin": "Kotlin",
        "c": "C",
        "cpp": "C++",
        "csharp": "C#",
        "objectivec": "Objective-C",
        "go": "Go",
        "rust": "Rust",
        "ruby": "Ruby",
        "php": "PHP",
        "css": "CSS",
        "scss": "SCSS",
        "html": "HTML",
        "xml": "XML",
        "json": "JSON",
        "yaml": "YAML",
        "toml": "TOML",
        "ini": "INI",
        "sql": "SQL",
        "bash": "Shell",
        "shell": "Shell",
    ]
}
