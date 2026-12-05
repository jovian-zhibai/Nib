import XCTest
@testable import NibCore

final class MarkdownImageInlinerTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        folder = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("inliner-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let folder { try? FileManager.default.removeItem(at: folder) }
        try super.tearDownWithError()
    }

    private let png = Data(base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="
    )!

    private func write(_ name: String, _ data: Data? = nil) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try (data ?? png).write(to: url)
        return url
    }

    func testInlinesRelativeImage() throws {
        _ = try write("a.png")
        let html = #"<p><img src="./a.png" alt="x"></p>"#
        let out = MarkdownImageInliner.inline(html: html, baseDirectory: folder)
        XCTAssertTrue(out.contains("data:image/png;base64,"))
        XCTAssertFalse(out.contains("./a.png"))
        XCTAssertTrue(out.contains(#"alt="x""#), "other attributes must survive")
    }

    func testInlinesSingleQuotedSrc() throws {
        _ = try write("a.png")
        let html = "<img src='a.png'>"
        let out = MarkdownImageInliner.inline(html: html, baseDirectory: folder)
        XCTAssertTrue(out.contains("data:image/png;base64,"))
    }

    func testInlinesAbsolutePath() throws {
        let url = try write("a.png")
        let html = "<img src=\"\(url.path)\">"
        let out = MarkdownImageInliner.inline(html: html, baseDirectory: nil)
        XCTAssertTrue(out.contains("data:image/png;base64,"))
    }

    func testInlinesFileURL() throws {
        let url = try write("a.png")
        let html = "<img src=\"\(url.absoluteString)\">"
        let out = MarkdownImageInliner.inline(html: html, baseDirectory: nil)
        XCTAssertTrue(out.contains("data:image/png;base64,"))
    }

    func testLeavesRemoteAndDataURLsUntouched() {
        let html = #"<img src="https://x/a.png"><img src="http://x/b.png"><img src="data:image/png;base64,AAA">"#
        let out = MarkdownImageInliner.inline(html: html, baseDirectory: folder)
        XCTAssertEqual(out, html)
    }

    func testLeavesMissingFileUntouched() {
        let html = #"<img src="./nope.png">"#
        let out = MarkdownImageInliner.inline(html: html, baseDirectory: folder)
        XCTAssertEqual(out, html)
    }

    func testLeavesUnknownExtensionUntouched() throws {
        _ = try write("a.xyz")
        let html = #"<img src="./a.xyz">"#
        let out = MarkdownImageInliner.inline(html: html, baseDirectory: folder)
        XCTAssertEqual(out, html)
    }

    func testInlinesSeveralImagesIndependently() throws {
        _ = try write("a.png")
        _ = try write("b.svg", Data("<svg xmlns='http://www.w3.org/2000/svg'/>".utf8))
        let html = #"<img src="./a.png"><img src="./b.svg"><img src="https://x/c.png">"#
        let out = MarkdownImageInliner.inline(html: html, baseDirectory: folder)
        XCTAssertTrue(out.contains("data:image/png;base64,"))
        XCTAssertTrue(out.contains("data:image/svg+xml"))
        XCTAssertTrue(out.contains("https://x/c.png"))
    }

    func testPercentEncodedPathIsDecoded() throws {
        _ = try write("my shot.png")
        let html = #"<img src="./my%20shot.png">"#
        let out = MarkdownImageInliner.inline(html: html, baseDirectory: folder)
        XCTAssertTrue(out.contains("data:image/png;base64,"))
    }

    func testSameFileIsServedFromCache() throws {
        _ = try write("a.png")
        let html = #"<img src="./a.png">"#
        let first = MarkdownImageInliner.inline(html: html, baseDirectory: folder)
        let second = MarkdownImageInliner.inline(html: html, baseDirectory: folder)
        XCTAssertEqual(first, second)
    }

    func testNoImagesIsAPassthrough() {
        let html = "<h1>Title</h1><p>body</p>"
        XCTAssertEqual(MarkdownImageInliner.inline(html: html, baseDirectory: folder), html)
    }
}
