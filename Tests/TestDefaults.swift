import Foundation
import XCTest

/// `UserDefaults(suiteName:)` + `removePersistentDomain` clears the in-memory
/// domain but leaves the backing plist on disk: macOS writes
/// `~/Library/Preferences/<suite>.plist` and never unlinks it. With a UUID suite
/// per test that leaks a file per test — hundreds of them after a few runs, all
/// sitting in the user's Preferences folder.
///
/// This removes the file too, so a test run leaves the machine as it found it.
enum TestDefaults {

    /// A throwaway suite name, namespaced so a stray file is recognisable.
    static func makeSuiteName() -> String {
        "com.jovianzhibai.nib.test.\(UUID().uuidString)"
    }

    /// Deletes both the domain and the plist `cfprefsd` wrote for it.
    static func destroy(suiteName: String) {
        UserDefaults.standard.removePersistentDomain(forName: suiteName)
        let url = preferencesFileURL(for: suiteName)
        try? FileManager.default.removeItem(at: url)
    }

    static func preferencesFileURL(for suiteName: String) -> URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return home.appendingPathComponent("Library/Preferences/\(suiteName).plist")
    }
}

/// Shared teardown assertion: after a suite is destroyed its plist must be gone.
/// Kept here rather than duplicated so the leak cannot come back quietly.
func XCTAssertPreferencesFileRemoved(_ suiteName: String, file: StaticString = #filePath, line: UInt = #line) {
    let url = TestDefaults.preferencesFileURL(for: suiteName)
    XCTAssertFalse(
        FileManager.default.fileExists(atPath: url.path),
        "Leaked preferences file: \(url.path)",
        file: file,
        line: line
    )
}
