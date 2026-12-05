import AppKit

/// Checks GitHub Releases for a newer build.
///
/// Deliberately not Sparkle: in-place updates need a Developer ID certificate to
/// verify what was downloaded, and this project has none. So the app asks GitHub
/// what the latest tag is and offers the release page — honest, and it cannot
/// install anything unverified.
@MainActor
final class UpdateChecker {
    static let shared = UpdateChecker()

    private let releasesAPI = URL(string: "https://api.github.com/repos/jovian-zhibai/Nib/releases/latest")!
    private let lastCheckKey = "updateLastCheckedAt"
    private let skipVersionKey = "updateSkippedVersion"
    private let day: TimeInterval = 24 * 60 * 60

    private var isChecking = false

    private init() {}

    var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    /// Quiet background check, at most once a day, only when the user left it on.
    func checkIfDue() {
        guard SettingsStore.shared.checkForUpdates else { return }
        let last = UserDefaults.standard.double(forKey: lastCheckKey)
        guard Date().timeIntervalSince1970 - last > day else { return }
        check(userInitiated: false)
    }

    func check(userInitiated: Bool) {
        guard !isChecking else { return }
        isChecking = true

        var request = URLRequest(url: releasesAPI)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 15

        URLSession.shared.dataTask(with: request) { [weak self] data, _, error in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.isChecking = false
                    UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: self.lastCheckKey)

                    guard let data,
                          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                          let tag = json["tag_name"] as? String
                    else {
                        if userInitiated {
                            self.reportFailure(error: error)
                        }
                        return
                    }

                    let latest = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
                    guard Self.isNewer(latest, than: self.currentVersion) else {
                        if userInitiated { self.reportUpToDate() }
                        return
                    }
                    // A background check respects "skip this version".
                    if !userInitiated,
                       UserDefaults.standard.string(forKey: self.skipVersionKey) == latest {
                        return
                    }
                    self.present(latest: latest, url: (json["html_url"] as? String).flatMap(URL.init(string:)))
                }
            }
        }.resume()
    }

    // MARK: - Presentation

    private func present(latest: String, url: URL?) {
        let alert = NSAlert()
        alert.messageText = String(localized: "update.available.title", defaultValue: "有可用的新版本")
        alert.informativeText = String(localized: "update.available.current", defaultValue: "当前版本")
            + " \(currentVersion) → \(latest)"
        alert.addButton(withTitle: String(localized: "update.available.download", defaultValue: "前往下载"))
        alert.addButton(withTitle: String(localized: "update.available.later", defaultValue: "稍后"))
        alert.addButton(withTitle: String(localized: "update.available.skip", defaultValue: "跳过此版本"))

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            if let url { NSWorkspace.shared.open(url) }
        case .alertThirdButtonReturn:
            UserDefaults.standard.set(latest, forKey: skipVersionKey)
        default:
            break
        }
    }

    private func reportUpToDate() {
        let alert = NSAlert()
        alert.messageText = String(localized: "update.up_to_date.title", defaultValue: "已经是最新版本")
        alert.informativeText = "\(currentVersion)"
        alert.addButton(withTitle: String(localized: "update.ok", defaultValue: "好"))
        alert.runModal()
    }

    private func reportFailure(error: Error?) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "update.failed.title", defaultValue: "无法检查更新")
        alert.informativeText = String(localized: "update.failed.message", defaultValue: "请检查网络连接，或直接打开 GitHub 仓库的 Releases 页面。")
        alert.addButton(withTitle: String(localized: "update.ok", defaultValue: "好"))
        alert.runModal()
    }

    // MARK: - Version comparison

    /// Comparable numeric version, so 1.10 > 1.9 and a trailing "-beta" does not
    /// silently win.
    nonisolated static func isNewer(_ candidate: String, than current: String) -> Bool {
        let a = numbers(in: candidate)
        let b = numbers(in: current)
        for index in 0..<max(a.count, b.count) {
            let left = index < a.count ? a[index] : 0
            let right = index < b.count ? b[index] : 0
            if left != right { return left > right }
        }
        return false
    }

    nonisolated private static func numbers(in version: String) -> [Int] {
        version.split(separator: ".").map { part in
            Int(part.prefix { $0.isNumber }) ?? 0
        }
    }
}