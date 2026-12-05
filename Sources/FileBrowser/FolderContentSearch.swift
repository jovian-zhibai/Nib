import Foundation

/// Full-text search across the files under the open folder, including ones that
/// are not open in a tab.
///
/// Reading every file on each keystroke would be far too slow, so the search is
/// bounded (file count and per-file size), runs off the main thread, and drops
/// results whose query is no longer current.
@MainActor
final class FolderContentSearch {
    static let shared = FolderContentSearch()

    struct Hit {
        let relativePath: String
        let url: URL
        /// One line of context, trimmed around the match.
        let snippet: String
    }

    private var generation = 0

    private let maxFiles = 200
    private let maxFileBytes = 512 * 1024
    private let maxHits = 6
    private let snippetRadius = 40

    private init() {}

    /// Returns matching files for `query`, or an empty list when the query is too
    /// short, no folder is open, or a newer query has superseded this one.
    func search(query: String, completion: @escaping ([Hit]) -> Void) {
        generation += 1
        let token = generation

        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard needle.count >= 2 else {
            completion([])
            return
        }

        let files = FolderIndex.shared.entries()
        guard !files.isEmpty else {
            completion([])
            return
        }

        DispatchQueue.global(qos: .userInitiated).async {
            var hits: [Hit] = []

            for file in files.prefix(self.maxFiles) {
                if hits.count >= self.maxHits { break }

                guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.url.path),
                      let size = attributes[.size] as? Int,
                      size > 0, size <= self.maxFileBytes,
                      let text = try? String(contentsOf: file.url, encoding: .utf8)
                else { continue }

                guard let range = text.lowercased().range(of: needle) else { continue }

                let lower = text.index(range.lowerBound, offsetBy: -self.snippetRadius, limitedBy: text.startIndex) ?? text.startIndex
                let upper = text.index(range.upperBound, offsetBy: self.snippetRadius, limitedBy: text.endIndex) ?? text.endIndex
                var snippet = String(text[lower..<upper])
                    .replacingOccurrences(of: "\n", with: " ")
                    .trimmingCharacters(in: .whitespaces)
                if lower > text.startIndex { snippet = "…" + snippet }
                if upper < text.endIndex { snippet += "…" }

                hits.append(Hit(relativePath: file.relativePath, url: file.url, snippet: snippet))
            }

            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard token == self.generation else { return }
                    completion(hits)
                }
            }
        }
    }
}