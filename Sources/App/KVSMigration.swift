import Cocoa
import Security

// Shared scaffolding for one-shot NSUbiquitousKeyValueStore import.
//
// An earlier generation of this app synced tabs and clipboard entries through
// iCloud's key-value store. Sync has since moved to CloudKit, and the KVS code
// was removed — but an installation that once ran the older build still has
// data sitting in the shared store. CloudKit cannot see those keys, and the
// sandboxed build cannot read the older unrestricted build's local session
// file, so without this import those users would silently start empty.
//
// Only binaries that carry the iCloud KVS entitlement can read the store at all
// (`hasKVS` below). The direct download ships without it, so this is a no-op
// there; for the sandboxed build it is the difference between "your notes came
// across" and "they are gone".
//
// This class handles: check flag, synchronize KVS, try immediate import,
// register one-shot observer fallback. The actual data import logic is provided
// by the caller via the `importData` closure.
//
// It can be retired once enough time has passed that no installation plausibly
// predates the CloudKit sync.

final class KVSMigration {
    private let flagKey: String
    private var observer: NSObjectProtocol?

    /// - Parameters:
    ///   - flagKey: UserDefaults key used to track whether migration has completed.
    ///   - importData: Called with the KVS store. Return `true` if data was found and imported.
    /// `true` when the binary carries the iCloud KVS entitlement. The direct/DMG
    /// build is deliberately not App Sandboxed and ships without iCloud
    /// entitlements; touching `NSUbiquitousKeyValueStore.default` then triggers
    /// "BUG IN CLIENT OF KVS" and is a no-op, so skip the migration entirely.
    /// Tests can override this to simulate the App Store environment.
    static var hasKVSEntitlement: Bool {
        get { _hasKVSEntitlementOverride ?? _hasKVSEntitlementActual }
        set { _hasKVSEntitlementOverride = newValue }
    }
    private static var _hasKVSEntitlementOverride: Bool?
    private static var _hasKVSEntitlementActual: Bool = {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        let value = SecTaskCopyValueForEntitlement(task, "com.apple.developer.ubiquity-kvstore-identifier" as CFString, nil)
        return value != nil
    }()

    init(flagKey: String, importData: @escaping (NSUbiquitousKeyValueStore) -> Bool) {
        self.flagKey = flagKey

        guard !UserDefaults.standard.bool(forKey: flagKey) else { return }

        guard Self.hasKVSEntitlement else {
            // No KVS entitlement (direct build) – nothing to migrate. Mark done
            // once so we don't re-check every launch.
            UserDefaults.standard.set(true, forKey: flagKey)
            return
        }

        let kvs = NSUbiquitousKeyValueStore.default
        kvs.synchronize()

        if importData(kvs) { return }

        // synchronize() only hints the system to pull data -- KVS might not be
        // available yet on first launch (e.g. slow network, fresh iCloud login).
        // Register a one-shot observer: didChangeExternallyNotification fires
        // once initial sync completes, at which point the data is either there
        // or genuinely doesn't exist.
        observer = NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
            object: kvs, queue: .main
        ) { [weak self] _ in
            guard let self, !UserDefaults.standard.bool(forKey: self.flagKey) else { return }
            _ = importData(kvs)
            // Mark done after first notification regardless -- if no data was found,
            // initial sync has completed and the KVS store is genuinely empty.
            UserDefaults.standard.set(true, forKey: self.flagKey)
            if let observer = self.observer {
                NotificationCenter.default.removeObserver(observer)
                self.observer = nil
            }
        }
    }

    deinit {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
    }
}
