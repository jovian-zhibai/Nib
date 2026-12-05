import Cocoa

public func launchApp() {
    // Renaming the bundle identifier moves both Application Support and
    // UserDefaults; carry the old install over before any store reads them.
    NibMigration.runIfNeeded()

    let app = NSApplication.shared
    let delegate = MainActor.assumeIsolated { AppDelegate() }
    app.delegate = delegate
    app.run()
}
