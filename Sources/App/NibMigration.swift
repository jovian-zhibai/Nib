import Foundation

/// One-time rename migration.
///
/// The bundle identifier decides where macOS keeps Application Support and
/// UserDefaults, so renaming the product without this would look like every tab,
/// every clipboard entry and every setting had been wiped.
///
/// Previous installs are found by their **data signature** rather than by their
/// name: a sibling folder that holds both `session.json` and `clipboard.json` is
/// this app's old data whatever it was called. That keeps the old product name
/// out of the source entirely, and still works for anyone upgrading.
enum NibMigration {
    private static let folder = "Nib"

    /// Must run before any store singleton touches Application Support or defaults.
    static func runIfNeeded() {
        migrateApplicationSupport()
        migrateDefaults()
        refreshStoredWelcome()
    }

    // MARK: - Application Support

    private static func migrateApplicationSupport() {
        let fm = FileManager.default
        guard let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return
        }
        let newDir = appSupport.appendingPathComponent(folder)
        // Anything already in the new location wins; never overwrite a live install.
        guard !fm.fileExists(atPath: newDir.path) else { return }

        guard let candidates = try? fm.contentsOfDirectory(
            at: appSupport,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants]
        ) else { return }

        for candidate in candidates where candidate.lastPathComponent != folder {
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: candidate.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                continue
            }
            // Two file names only this app writes, in the same place: that is the
            // signature of a previous install.
            let hasSession = fm.fileExists(atPath: candidate.appendingPathComponent("session.json").path)
            let hasClipboard = fm.fileExists(atPath: candidate.appendingPathComponent("clipboard.json").path)
            guard hasSession, hasClipboard else { continue }

            do {
                try fm.copyItem(at: candidate, to: newDir)
                dlog("[Rename] Migrated application support from %@", candidate.lastPathComponent)
            } catch {
                dlog("[Rename] Application Support migration failed: %@", "\(error)")
            }
            return
        }
    }

    // MARK: - Preferences

    private static func migrateDefaults() {
        guard let currentBundleID = Bundle.main.bundleIdentifier else { return }
        let standard = UserDefaults.standard
        let existing = standard.persistentDomain(forName: currentBundleID) ?? [:]
        guard existing.isEmpty else { return }

        let preferences = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Preferences")

        guard let files = try? FileManager.default.contentsOfDirectory(
            at: preferences,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants]
        ) else { return }

        for file in files where file.pathExtension == "plist" {
            let domain = file.deletingPathExtension().lastPathComponent
            guard domain != currentBundleID else { continue }
            guard let dict = NSDictionary(contentsOf: file) as? [String: Any] else { continue }
            // Three settings only this app writes: enough to tell it apart from an
            // unrelated preference file without knowing its bundle identifier.
            guard dict["editorFontName"] != nil,
                  dict["syntaxTheme"] != nil,
                  dict["showLineNumbers"] != nil
            else { continue }

            for (key, value) in dict {
                standard.set(value, forKey: key)
            }
            standard.synchronize()
            dlog("[Rename] Migrated %d preference keys", dict.count)
            return
        }
    }

    // MARK: - Stored welcome tab

    /// The welcome tab lives inside the session file, so a restored session keeps
    /// showing the previous product name. Only a single-tab session whose content
    /// opens with the welcome heading is touched — never a user's own document.
    private static func refreshStoredWelcome() {
        let fm = FileManager.default
        guard let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return
        }
        let sessionURL = appSupport.appendingPathComponent(folder).appendingPathComponent("session.json")
        guard let data = try? Data(contentsOf: sessionURL),
              var root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let tabs = root["tabs"] as? [[String: Any]],
              tabs.count == 1,
              var tab = tabs.first,
              let content = tab["content"] as? String
        else { return }

        let chineseHeading = "# 欢迎使用 "
        let englishHeading = "# Welcome to "
        let isChinese = content.hasPrefix(chineseHeading)
        guard isChinese || content.hasPrefix(englishHeading) else { return }

        let heading = isChinese ? "# 欢迎使用 Nib" : "# Welcome to Nib"
        let rest = content.firstIndex(of: "\n").map { String(content[$0...]) } ?? ""
        let updated = heading + rest

        guard updated != content else { return }
        tab["content"] = updated
        tab["name"] = isChinese ? "欢迎使用 Nib" : "Welcome to Nib"
        root["tabs"] = [tab]

        if let encoded = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys]) {
            try? encoded.write(to: sessionURL, options: .atomic)
            dlog("[Rename] Refreshed stored welcome tab")
        }
    }
}
