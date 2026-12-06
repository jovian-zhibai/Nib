import XCTest

/// Guards the localization catalogue itself.
///
/// The audit that produced these rules found real defects — outline labels that
/// were Chinese in every Latin locale, a whole welcome document that only
/// existed in Chinese, a key missing eleven languages. A one-off script caught
/// them; this keeps them caught.
///
/// The first version of this file could not catch the outline labels at all: it
/// skipped every entry whose `localizations` dictionary was absent, and those
/// seven entries were exactly `{}`. Nothing was asserted about a key that had
/// no translations, so "untranslated" and "not yet checked" looked identical.
/// The rules below now assert on the *key set*, not on whichever entries happen
/// to carry translations.
final class LocalizationCatalogTests: XCTestCase {

    private static let languages = [
        "de", "en", "es", "fr", "it", "ja", "ko", "pl", "pt-BR", "ru", "zh-Hans", "zh-Hant"
    ]

    /// Languages that may legitimately contain CJK characters.
    private static let cjkLanguages: Set<String> = ["ja", "ko", "zh-Hans", "zh-Hant"]

    private struct Catalog {
        /// Every key in the file, including the ones with no translations.
        let values: [String: [String: String]]
        /// Keys whose entry is not a well-formed catalogue object.
        let malformed: [String]
    }

    private var repoRoot: URL {
        // Tests run from the repo, so the source catalogue is the honest target:
        // it is what the build compiles into the app.
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func loadCatalog() throws -> Catalog {
        let url = repoRoot.appendingPathComponent("Sources/Resources/Localizable.xcstrings")
        let data = try Data(contentsOf: url)
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let strings = json?["strings"] as? [String: Any] ?? [:]

        var values: [String: [String: String]] = [:]
        var malformed: [String] = []
        for (key, raw) in strings {
            guard let entry = raw as? [String: Any] else {
                malformed.append(key)
                continue
            }
            guard let localizations = entry["localizations"] as? [String: Any] else {
                // An entry with no localizations used to be skipped silently.
                // Record it with an empty dictionary so the assertions below see
                // it and report it by name.
                values[key] = [:]
                continue
            }
            var perLanguage: [String: String] = [:]
            for (language, unitRaw) in localizations {
                guard let unit = unitRaw as? [String: Any],
                      let stringUnit = unit["stringUnit"] as? [String: Any],
                      let value = stringUnit["value"] as? String
                else { continue }
                perLanguage[language] = value
            }
            values[key] = perLanguage
        }
        return Catalog(values: values, malformed: malformed)
    }

    // MARK: - Key hygiene

    /// A key is an identifier, not copy. Chinese literals used as keys shipped
    /// as Chinese text in every Latin locale; an empty string shipped as a menu
    /// title with nothing to translate.
    func testEveryKeyIsANamespacedASCIIIdentifier() throws {
        let catalog = try loadCatalog()
        var offenders: [String] = []

        for key in catalog.values.keys {
            let isASCII = key.unicodeScalars.allSatisfy { $0.isASCII }
            let hasNamespace = key.contains(".")
            let charsetOK = key.unicodeScalars.allSatisfy {
                ($0.value >= 0x61 && $0.value <= 0x7A)      // a-z
                    || ($0.value >= 0x30 && $0.value <= 0x39) // 0-9
                    || $0.value == 0x5F                        // _
                    || $0.value == 0x2E                        // .
            }
            if !isASCII || !hasNamespace || !charsetOK {
                offenders.append("\"\(key)\"")
            }
        }

        XCTAssertTrue(
            offenders.isEmpty,
            "catalogue keys must be dotted ASCII identifiers:\n" + offenders.sorted().joined(separator: "\n")
        )
    }

    // MARK: - Coverage

    func testEveryKeyIsTranslatedIntoEveryLanguage() throws {
        let catalog = try loadCatalog()
        var gaps: [String] = []

        for (key, perLanguage) in catalog.values {
            if perLanguage.isEmpty {
                gaps.append("\(key) → no localizations at all")
                continue
            }
            for language in Self.languages where (perLanguage[language] ?? "").isEmpty {
                gaps.append("\(key) → \(language)")
            }
        }

        XCTAssertTrue(
            gaps.isEmpty,
            "missing translations:\n" + gaps.sorted().joined(separator: "\n")
        )
    }

    func testNoLatinLanguageContainsCJK() throws {
        let catalog = try loadCatalog()
        var leaks: [String] = []

        for (key, perLanguage) in catalog.values {
            for (language, value) in perLanguage where !Self.cjkLanguages.contains(language) {
                if value.unicodeScalars.contains(where: { (0x3400...0x4DBF).contains($0.value)
                    || (0x4E00...0x9FFF).contains($0.value)
                    || (0x3040...0x30FF).contains($0.value)
                    || (0xAC00...0xD7AF).contains($0.value) }) {
                    leaks.append("\(key) → \(language): \(value.prefix(40))")
                }
            }
        }

        XCTAssertTrue(leaks.isEmpty, "CJK leaked into a Latin locale:\n" + leaks.sorted().joined(separator: "\n"))
    }

    /// A `%@`/`%lld` that one language keeps and another drops will render a
    /// stray placeholder or lose the value.
    func testPlaceholdersMatchAcrossLanguages() throws {
        let catalog = try loadCatalog()
        var mismatches: [String] = []

        for (key, perLanguage) in catalog.values {
            guard let reference = perLanguage["en"] else { continue }
            let expected = placeholders(in: reference)
            for (language, value) in perLanguage where language != "en" {
                if placeholders(in: value) != expected {
                    mismatches.append("\(key) → \(language): \(expected) vs \(placeholders(in: value))")
                }
            }
        }

        XCTAssertTrue(mismatches.isEmpty, "placeholder mismatch:\n" + mismatches.sorted().joined(separator: "\n"))
    }

    // MARK: - Call sites

    /// A key that no longer exists resolves to its `defaultValue`, so a typo in
    /// `String(localized:)` degrades to English in every locale while the
    /// catalogue above stays perfectly valid. This is the other direction: every
    /// key the code asks for must be there.
    func testEveryKeyUsedInSourceExistsInTheCatalogue() throws {
        let catalog = try loadCatalog()
        var missing: [String] = []

        for (key, name) in try localizedKeyLiterals() where catalog.values[key] == nil {
            missing.append("\(key) — used in \(name)")
        }

        XCTAssertTrue(
            missing.isEmpty,
            "keys used in code but absent from the catalogue:\n" + missing.sorted().joined(separator: "\n")
        )
    }

    /// SwiftUI and AppKit both render a plain string literal happily, so the
    /// catalogue can be perfect while a view still shows untranslated text. This
    /// scans the call sites for literals that carry words but never reach the
    /// catalogue.
    ///
    /// Matched over the whole file rather than line by line: a call wrapped onto
    /// the next line is exactly the shape a line scan cannot see.
    func testNoUserFacingLiteralBypassesTheCatalogue() throws {
        // Diagnostic-only instrumentation, gated behind NIB_SELFCHECK, never
        // shown to a user.
        let exempt = ["SelfCheck.swift"]

        let controls = try NSRegularExpression(
            pattern: #"(Text|Label|Toggle|Button|Section|Menu|Picker)\(\s*\"([^\"\\]+)\""#
        )
        let properties = try NSRegularExpression(
            pattern: #"\.(stringValue|title|toolTip|messageText|informativeText)\s*=\s*\"([^\"\\]+)\""#
        )
        let labelWithString = try NSRegularExpression(
            pattern: #"labelWithString:\s*\"([^\"\\]+)\""#
        )

        var offenders: [String] = []
        for file in sourceFiles() {
            guard !exempt.contains(file.lastPathComponent) else { continue }
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            let name = file.path.replacingOccurrences(of: repoRoot.path + "/", with: "")
            let lines = text.components(separatedBy: .newlines)
            let ns = text as NSString

            func inspect(_ regex: NSRegularExpression, literalIndex: Int) {
                for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
                where match.numberOfRanges > literalIndex {
                    let literal = ns.substring(with: match.range(at: literalIndex))
                    if literal.isEmpty || !Self.containsWord(literal) { continue }

                    let index = ns.substring(to: match.range.location)
                        .components(separatedBy: .newlines).count - 1
                    let source = index < lines.count ? lines[index] : ""
                    // Lines that go through the catalogue are the point of the rule.
                    if source.contains("localized") || source.contains("verbatim") { continue }
                    offenders.append("\(name):\(index + 1): \(literal)")
                }
            }

            inspect(controls, literalIndex: 2)
            inspect(properties, literalIndex: 2)
            inspect(labelWithString, literalIndex: 1)
        }

        XCTAssertTrue(
            offenders.isEmpty,
            "user-facing literals that skip the catalogue:\n" + offenders.sorted().joined(separator: "\n")
        )
    }

    /// Everything above reads the source catalogue. This reads what the app
    /// actually ships: a key that never reaches a compiled `.strings` file falls
    /// back to its `defaultValue` in every locale, and no amount of source
    /// inspection would notice.
    func testTheBuiltAppShipsTheTranslations() throws {
        guard let url = Bundle.main.url(
            forResource: "Localizable",
            withExtension: "strings",
            subdirectory: "ja.lproj"
        ) else {
            throw XCTSkip("not running inside the built app bundle")
        }

        let strings = NSDictionary(contentsOf: url) as? [String: String] ?? [:]
        XCTAssertEqual(strings["outline.title"], "アウトライン")
        XCTAssertEqual(strings["outline.filter_placeholder"], "絞り込み")
        XCTAssertEqual(strings["file_browser.empty_hint"], "⇧⌘O またはフォルダをドラッグ")
    }

    // MARK: - Helpers

    private func sourceFiles() -> [URL] {
        let root = repoRoot.appendingPathComponent("Sources")
        return FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }
            .filter { $0.pathExtension == "swift" }
            .sorted { $0.path < $1.path } ?? []
    }

    private func localizedKeyLiterals() throws -> [(key: String, where_: String)] {
        let regex = try NSRegularExpression(pattern: #"localized:\s*\"([^\"\\]+)\""#)
        var found: [(String, String)] = []

        for file in sourceFiles() {
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            let name = file.path.replacingOccurrences(of: repoRoot.path + "/", with: "")
            let ns = text as NSString
            for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
            where match.numberOfRanges >= 2 {
                found.append((ns.substring(with: match.range(at: 1)), name))
            }
        }
        return found
    }

    /// True when a literal carries words — Latin letters or CJK — as opposed to
    /// punctuation, digits or bare symbols such as a shortcut glyph.
    private static func containsWord(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            (0x41...0x5A).contains(scalar.value)
                || (0x61...0x7A).contains(scalar.value)
                || (0x4E00...0x9FFF).contains(scalar.value)
                || (0x3040...0x30FF).contains(scalar.value)
                || (0xAC00...0xD7AF).contains(scalar.value)
        }
    }

    private func placeholders(in value: String) -> [String] {
        // `%@`, `%d`, `%s`, `%lld`, `%ld`, and the numbered `%1$@` form.
        let pattern = "%(?:\\d+\\$)?(?:lld|ld|d|@|s)"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(value.startIndex..., in: value)
        return regex.matches(in: value, range: range)
            .compactMap { Range($0.range, in: value).map { String(value[$0]) } }
            .sorted()
    }
}