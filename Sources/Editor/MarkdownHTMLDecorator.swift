import Foundation

/// Stamps source positions onto rendered Markdown HTML.
///
/// The preview needs to know which part of the *document* each block came from,
/// otherwise the editor and the preview cannot scroll in step. Everything here
/// is deliberately dependency-free so it can be exercised on its own.
enum MarkdownHTMLDecorator {

    struct BlockAnchor {
        let offset: Int
        let kind: String
    }

    private static let blockTags: Set<String> = [
        "p", "h1", "h2", "h3", "h4", "h5", "h6",
        "ul", "ol", "pre", "blockquote", "table", "hr",
        "div", "dl", "figure", "details", "section", "aside",
        "header", "footer", "main", "nav", "address",
    ]

    private static let voidTags: Set<String> = [
        "hr", "img", "br", "input", "meta", "link", "source",
        "track", "wbr", "area", "base", "col", "embed", "param",
    ]

    private static let headingTags: Set<String> = ["h1", "h2", "h3", "h4", "h5", "h6"]

    /// Walks the HTML once, adding `data-src` to every top-level block and
    /// `id="hN"` to every top-level heading.
    static func decorate(html: String, anchors: [BlockAnchor]) -> String {
        let ns = html as NSString
        let length = ns.length
        guard length > 0 else { return html }

        var result = ""
        var cursor = 0
        var depth = 0
        var anchorIndex = 0
        var headingIndex = 0

        while cursor < length {
            let searchRange = NSRange(location: cursor, length: length - cursor)
            let lt = ns.range(of: "<", options: [], range: searchRange)
            if lt.location == NSNotFound { break }

            // Find the closing bracket, ignoring `>` inside attribute values.
            var j = lt.location + 1
            var quote: unichar = 0
            var closed = false
            while j < length {
                let c = ns.character(at: j)
                if quote != 0 {
                    if c == quote { quote = 0 }
                } else if c == 0x22 || c == 0x27 {
                    quote = c
                } else if c == 0x3E {
                    closed = true
                    break
                }
                j += 1
            }
            guard closed else { break }

            let inner = ns.substring(with: NSRange(location: lt.location + 1, length: j - lt.location - 1))

            if inner.hasPrefix("!") {
                result += ns.substring(with: NSRange(location: cursor, length: j + 1 - cursor))
                cursor = j + 1
                continue
            }

            if inner.hasPrefix("/") {
                depth = max(0, depth - 1)
                result += ns.substring(with: NSRange(location: cursor, length: j + 1 - cursor))
                cursor = j + 1
                continue
            }

            let tag = tagName(from: inner)
            let isSelfClosing = inner.hasSuffix("/") || voidTags.contains(tag)

            if depth == 0, blockTags.contains(tag) {
                var attributes = ""
                if let offset = consumeAnchor(for: tag, anchors: anchors, index: &anchorIndex) {
                    attributes += " data-src=\"\(offset)\""
                }
                if headingTags.contains(tag) {
                    attributes += " id=\"h\(headingIndex)\""
                    headingIndex += 1
                }

                result += ns.substring(with: NSRange(location: cursor, length: lt.location - cursor))
                var innerBody = removingIDAttribute(from: inner)
                var trailingSlash = ""
                if innerBody.hasSuffix("/") {
                    innerBody.removeLast()
                    trailingSlash = "/"
                }
                result += "<" + innerBody + attributes + trailingSlash + ">"
                cursor = j + 1
            } else {
                result += ns.substring(with: NSRange(location: cursor, length: j + 1 - cursor))
                cursor = j + 1
            }

            if !isSelfClosing {
                depth += 1
            }
        }

        if cursor < length {
            result += ns.substring(with: NSRange(location: cursor, length: length - cursor))
        }
        return result
    }

    /// Returns the source offset for the block that produced `tag`, advancing
    /// past any token that renders to something else.
    private static func consumeAnchor(for tag: String, anchors: [BlockAnchor], index: inout Int) -> Int? {
        var probes = 0
        while index < anchors.count, probes < 8 {
            let anchor = anchors[index]
            // A raw HTML token produces whatever its author wrote; take the
            // first element it yields and let the rest fend for themselves.
            if anchor.kind == "html" {
                index += 1
                return anchor.offset
            }
            if let expected = expectedTags(for: anchor.kind), expected.contains(tag) {
                index += 1
                return anchor.offset
            }
            index += 1
            probes += 1
        }
        return nil
    }

    private static func expectedTags(for kind: String) -> Set<String>? {
        switch kind {
        case "paragraph": return ["p"]
        case "heading": return ["h1", "h2", "h3", "h4", "h5", "h6"]
        case "lheading": return ["h1", "h2"]
        case "code": return ["pre"]
        case "blockquote": return ["blockquote"]
        case "list": return ["ul", "ol"]
        case "table": return ["table"]
        case "hr": return ["hr"]
        default: return nil
        }
    }

    private static func tagName(from inner: String) -> String {
        var name = ""
        for ch in inner {
            if ch.isLetter || ch.isNumber {
                name.append(ch)
            } else {
                break
            }
        }
        return name.lowercased()
    }

    private static func removingIDAttribute(from attributes: String) -> String {
        guard let regex = try? NSRegularExpression(
            pattern: "\\s+id\\s*=\\s*(\"[^\"]*\"|'[^']*'|[^\\s>]+)",
            options: [.caseInsensitive]
        ) else { return attributes }
        let range = NSRange(location: 0, length: (attributes as NSString).length)
        return regex.stringByReplacingMatches(in: attributes, range: range, withTemplate: "")
    }
}
