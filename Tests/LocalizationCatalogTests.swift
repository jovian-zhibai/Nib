import XCTest

/// Guards the localization catalogue itself.
///
/// The audit that produced these rules found real defects — outline labels that
/// were Chinese in every Latin locale, a whole welcome document that only
/// existed in Chinese, a key missing eleven languages. A one-off script caught
/// them; this keeps them caught.
final class LocalizationCatalogTests: XCTestCase {

    private static let languages = [
        "de", "en", "es", "fr", "it", "ja", "ko", "pl", "pt-BR", "ru", "zh-Hans", "zh-Hant"
    ]

    /// Languages that may legitimately contain CJK characters.
    private static let cjkLanguages: Set<String> = ["ja", "ko", "zh-Hans", "zh-Hant"]

    private struct Catalog {
        let values: [String: [String: String]]
    }

    private func loadCatalog() throws -> Catalog {
        // Tests run from the repo, so the source catalogue is the honest target:
        // it is what the build compiles into the app.
        let here = URL(fileURLWithPath: #filePath)
        let root = here.deletingLastPathComponent().deletingLastPathComponent()
        let url = root.appendingPathComponent("Sources/Resources/Localizable.xcstrings")
        let data = try Data(contentsOf: url)
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let strings = json?["strings"] as? [String: Any] ?? [:]

        var values: [String: [String: String]] = [:]
        for (key, raw) in strings {
            guard let entry = raw as? [String: Any],
                  let localizations = entry["localizations"] as? [String: Any]
            else { continue }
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
        return Catalog(values: values)
    }

    func testEveryTranslatedKeyExistsInEveryLanguage() throws {
        let catalog = try loadCatalog()
        var gaps: [String] = []

        for (key, perLanguage) in catalog.values {
            guard perLanguage["en"]?.isEmpty == false else { continue }
            for language in Self.languages where (perLanguage[language] ?? "").isEmpty {
                gaps.append("\(key) → \(language)")
            }
        }

        XCTAssertTrue(gaps.isEmpty, "missing translations:\n" + gaps.sorted().joined(separator: "\n"))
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