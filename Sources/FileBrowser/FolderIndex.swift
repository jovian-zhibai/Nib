import Foundation

/// The files under the folder the user opened, flattened for search.
///
/// The file browser only loads the levels the user expands, so it cannot answer
/// "is there a file called X somewhere in here". This walks the tree once per
/// folder and keeps the list, which lets the palette reach documents that are
/// not open yet.
@MainActor
final class FolderIndex {
    static let shared = FolderIndex()

    struct Entry {
        let name: String
        let relativePath: String
        let url: URL
    }

    private var cachedRoot: URL?
    private var cachedEntries: [Entry] = []
    private let maxFiles = 4000
    private let skippedDirectories: Set<String> = [
        ".git", ".build", "build", "DerivedData", "node_modules", ".swiftpm", ".od-skills"
    ]

    private init() {}

    func invalidate() {
        cachedRoot = nil
        cachedEntries = []
    }

    /// Every file under the open folder, cached per root. Returns an empty list
    /// when no folder is open.
    func entries() -> [Entry] {
        guard let root = FileTreeStore.shared.rootURL else {
            invalidate()
            return []
        }
        if cachedRoot == root, !cachedEntries.isEmpty {
            return cachedEntries
        }

        var found: [Entry] = []
        let keys: [URLResourceKey] = [.isDirectoryKey, .nameKey]
        guard let walker = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return [] }

        for case let url as URL in walker {
            if found.count >= maxFiles { break }
            let values = try? url.resourceValues(forKeys: Set(keys))
            if values?.isDirectory == true {
                if let name = values?.name, skippedDirectories.contains(name) {
                    walker.skipDescendants()
                }
                continue
            }
            let name = values?.name ?? url.lastPathComponent
            let relative = url.path.replacingOccurrences(of: root.path + "/", with: "")
            found.append(Entry(name: name, relativePath: relative, url: url))
        }

        found.sort { $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending }
        cachedRoot = root
        cachedEntries = found
        return found
    }
}