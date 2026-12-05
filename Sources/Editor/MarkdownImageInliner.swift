import Foundation

/// Rewrites `<img src="relative/path.png">` into a `data:` URI before the HTML
/// reaches the web view.
///
/// The preview used to be handed the document's folder as `baseURL` and loaded
/// from a hidden `.nib-preview-<id>.html` written next to the document.
/// That worked, but it had two costs: every preview needed *write* access to a
/// user folder (which is what makes macOS throw a Desktop/Downloads permission
/// prompt), and a force-quit left those hidden files behind for good.
///
/// Inlining removes both: the web view never touches the filesystem, so it can
/// be fed with `loadHTMLString(_:baseURL: nil)`. It also fixes images that live
/// outside the document's folder (`../assets/x.png`), which the old
/// `allowingReadAccessTo` scope rejected.
enum MarkdownImageInliner {
    /// Images larger than this are left as-is; base64 inflates them by a third
    /// and a 20 MB photo would stall the render on every keystroke.
    private static let maxBytes = 12 * 1024 * 1024

    private static let mimeTypes: [String: String] = [
        "png": "image/png",
        "jpg": "image/jpeg",
        "jpeg": "image/jpeg",
        "gif": "image/gif",
        "webp": "image/webp",
        "svg": "image/svg+xml",
        "bmp": "image/bmp",
        "tif": "image/tiff",
        "tiff": "image/tiff",
        "heic": "image/heic",
        "avif": "image/avif",
    ]

    private static let imgTag = try! NSRegularExpression(
        pattern: #"<img\b[^>]*>"#,
        options: [.caseInsensitive]
    )
    private static let srcAttr = try! NSRegularExpression(
        pattern: #"\bsrc\s*=\s*("([^"]*)"|'([^']*)')"#,
        options: [.caseInsensitive]
    )

    /// One entry per file, keyed by path + size + mtime so an edited image is
    /// picked up while repeated renders of the same document stay cheap.
    private final class Cache {
        static let shared = Cache()
        private let storage = NSCache<NSString, NSString>()

        init() {
            storage.countLimit = 64
        }

        func value(for key: String) -> String? {
            storage.object(forKey: key as NSString) as String?
        }

        func store(_ value: String, for key: String) {
            storage.setObject(value as NSString, forKey: key as NSString)
        }
    }

    static func inline(html: String, baseDirectory: URL?) -> String {
        let full = NSRange(html.startIndex..<html.endIndex, in: html)
        let tags = imgTag.matches(in: html, options: [], range: full)
        guard !tags.isEmpty else { return html }

        var result = html
        // Replace back to front so earlier offsets stay valid.
        for tag in tags.reversed() {
            guard let tagRange = Range(tag.range, in: result) else { continue }
            let tagText = String(result[tagRange])
            guard let rewritten = rewriteSrc(in: tagText, baseDirectory: baseDirectory),
                  rewritten != tagText
            else { continue }
            result.replaceSubrange(tagRange, with: rewritten)
        }
        return result
    }

    private static func rewriteSrc(in tag: String, baseDirectory: URL?) -> String? {
        let full = NSRange(tag.startIndex..<tag.endIndex, in: tag)
        guard let match = srcAttr.firstMatch(in: tag, options: [], range: full) else { return nil }

        // Group 2 is the double-quoted value, group 3 the single-quoted one.
        let valueRange = Range(match.range(at: 2), in: tag) ?? Range(match.range(at: 3), in: tag)
        guard let valueRange else { return nil }

        let rawSrc = String(tag[valueRange])
        guard let dataURI = dataURI(for: rawSrc, baseDirectory: baseDirectory) else { return nil }

        var rewritten = tag
        if let replaceRange = Range(match.range, in: rewritten) {
            rewritten.replaceSubrange(replaceRange, with: "src=\"\(dataURI)\"")
        }
        return rewritten
    }

    private static func dataURI(for src: String, baseDirectory: URL?) -> String? {
        let trimmed = src.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let lowered = trimmed.lowercased()
        // Already inline, or remote: nothing to do.
        if lowered.hasPrefix("data:") || lowered.hasPrefix("http://")
            || lowered.hasPrefix("https://") || lowered.hasPrefix("//") {
            return nil
        }

        let path: String
        if lowered.hasPrefix("file://") {
            guard let url = URL(string: trimmed) else { return nil }
            path = url.path
        } else {
            // Markdown escapes spaces and non-ASCII as %XX.
            path = trimmed.removingPercentEncoding ?? trimmed
        }

        let url: URL
        if path.hasPrefix("/") {
            url = URL(fileURLWithPath: path)
        } else {
            // A relative path needs a document folder. An unsaved buffer has none,
            // which is fine — leave the src alone and let it show as broken.
            guard let baseDirectory else { return nil }
            url = baseDirectory.appendingPathComponent(path)
        }

        let resolved = url.standardizedFileURL
        let ext = resolved.pathExtension.lowercased()
        guard let mime = mimeTypes[ext] else { return nil }

        guard let attrs = try? FileManager.default.attributesOfItem(atPath: resolved.path),
              let size = attrs[.size] as? Int,
              size > 0, size <= maxBytes
        else { return nil }

        let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let key = "\(resolved.path)|\(size)|\(mtime)"

        if let cached = Cache.shared.value(for: key) { return cached }

        guard let data = try? Data(contentsOf: resolved) else { return nil }
        // SVG stays readable in the data URI and compresses better than base64;
        // bitmaps are binary and need the encoding.
        let uri = mime == "image/svg+xml"
            ? "data:\(mime);utf8,\(svgEscaped(data))"
            : "data:\(mime);base64,\(data.base64EncodedString())"
        Cache.shared.store(uri, for: key)
        return uri
    }

    private static func svgEscaped(_ data: Data) -> String {
        guard let text = String(data: data, encoding: .utf8) else {
            return data.base64EncodedString()
        }
        var escaped = ""
        escaped.reserveCapacity(text.count)
        for ch in text {
            switch ch {
            case "%": escaped += "%25"
            case "#": escaped += "%23"
            case "\"": escaped += "%22"
            case "\n": escaped += "%0A"
            case "\r": escaped += "%0D"
            case "<": escaped += "%3C"
            case ">": escaped += "%3E"
            case "?": escaped += "%3F"
            case "&": escaped += "%26"
            case " ": escaped += "%20"
            default: escaped.append(ch)
            }
        }
        return escaped
    }
}
