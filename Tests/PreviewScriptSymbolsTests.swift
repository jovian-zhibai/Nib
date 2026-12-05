import XCTest

/// Guards the globals the preview page's scripts share.
///
/// The scripts live in Swift string literals, so the compiler never sees the
/// JavaScript. A rename that misses one reference fails silently at runtime: the
/// call is guarded with `if (window.__x)`, so it simply never fires. That is how
/// the scroll anchors stopped refreshing after an in-preview edit — the restamp
/// handed offsets to a name that no longer existed.
///
/// Every `window.__name` that is referenced must therefore be assigned somewhere
/// in `Sources/`.
final class PreviewScriptSymbolsTests: XCTestCase {

    private static let referencePattern = try! NSRegularExpression(
        pattern: #"window\.(__[A-Za-z0-9_]+)"#
    )
    private static let definitionPattern = try! NSRegularExpression(
        pattern: #"window\.(__[A-Za-z0-9_]+)\s*=(?!=)"#
    )

    private struct Scripts {
        let references: Set<String>
        let definitions: Set<String>
    }

    private func loadScripts() throws -> Scripts {
        let here = URL(fileURLWithPath: #filePath)
        let root = here.deletingLastPathComponent().deletingLastPathComponent()
        let sources = root.appendingPathComponent("Sources")

        var files: [URL] = []
        let walker = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)
        while let url = walker?.nextObject() as? URL {
            if url.pathExtension == "swift" { files.append(url) }
        }

        var references: Set<String> = []
        var definitions: Set<String> = []
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            let range = NSRange(text.startIndex..., in: text)
            for match in Self.referencePattern.matches(in: text, range: range) {
                if let capture = Range(match.range(at: 1), in: text) {
                    references.insert(String(text[capture]))
                }
            }
            for match in Self.definitionPattern.matches(in: text, range: range) {
                if let capture = Range(match.range(at: 1), in: text) {
                    definitions.insert(String(text[capture]))
                }
            }
        }
        return Scripts(references: references, definitions: definitions)
    }

    func testEveryGlobalTheScriptsCallIsAlsoDefined() throws {
        let scripts = try loadScripts()
        XCTAssertFalse(scripts.references.isEmpty, "没有扫描到任何脚本全局名，正则或路径已经失效")

        let orphans = scripts.references.subtracting(scripts.definitions).sorted()
        XCTAssertTrue(
            orphans.isEmpty,
            "这些全局名被调用却从未定义，调用会静默失效：\(orphans.joined(separator: ", "))"
        )
    }
}
