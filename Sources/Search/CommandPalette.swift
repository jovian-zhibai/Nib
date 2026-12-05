import AppKit
import Foundation

/// One row in the command palette.
struct CommandPaletteItem: Identifiable {
    enum Kind {
        case tab
        case clipboard
        case command
    }

    let id: String
    let title: String
    let subtitle: String?
    /// SF Symbol name.
    let symbol: String
    let kind: Kind
    let run: () -> Void
}

struct CommandPaletteGroup: Identifiable {
    let id: String
    let title: String
    let items: [CommandPaletteItem]
}

/// Holds the palette's query, the filtered groups, and the keyboard selection.
///
/// The groups are rebuilt from `providers` every time the query changes, so the
/// palette always reflects the window it was opened over instead of a snapshot
/// taken at launch.
@MainActor
final class CommandPaletteModel: ObservableObject {
    @Published var query: String = "" {
        didSet {
            rebuild()
            scheduleContentSearch()
        }
    }
    @Published var selection: Int = 0
    @Published private(set) var groups: [CommandPaletteGroup] = []

    /// Supplies the groups in display order. Injected by the window controller.
    var providers: [() -> [CommandPaletteGroup]] = []

    /// Matches found inside unopened files, filled in asynchronously.
    private var contentHits: [CommandPaletteItem] = []
    private var lastSearchedQuery = ""

    var flatItems: [CommandPaletteItem] {
        groups.flatMap(\.items)
    }

    func refresh() {
        rebuild()
    }

    /// Reads unopened files off the main thread; the result is merged into the
    /// list only if the query has not moved on.
    private func scheduleContentSearch() {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard needle.count >= 2 else {
            contentHits = []
            lastSearchedQuery = ""
            return
        }
        guard needle != lastSearchedQuery else { return }
        lastSearchedQuery = needle

        FolderContentSearch.shared.search(query: needle) { [weak self] hits in
            guard let self, self.query.trimmingCharacters(in: .whitespacesAndNewlines) == needle else { return }
            self.contentHits = hits.map { hit in
                CommandPaletteItem(
                    id: "content-\(hit.relativePath)",
                    title: hit.relativePath,
                    subtitle: hit.snippet,
                    symbol: "text.magnifyingglass",
                    kind: .command,
                    run: { NSWorkspace.shared.open(hit.url) }
                )
            }
            self.rebuild()
        }
    }

    func moveSelection(by delta: Int) {
        let count = flatItems.count
        guard count > 0 else {
            selection = 0
            return
        }
        selection = min(max(0, selection + delta), count - 1)
    }

    /// Diagnostics only: the group titles the palette would render.
    static func previewGroupTitles(providers: [() -> [CommandPaletteGroup]]) -> [String] {
        providers.flatMap { $0() }.map(\.title)
    }

    private func rebuild() {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var built: [CommandPaletteGroup] = []

        for provider in providers {
            for group in provider() {
                let items: [CommandPaletteItem]
                if needle.isEmpty {
                    items = group.items
                } else {
                    items = group.items.filter { item in
                        item.title.lowercased().contains(needle)
                            || (item.subtitle ?? "").lowercased().contains(needle)
                    }
                }
                if !items.isEmpty {
                    built.append(CommandPaletteGroup(id: group.id, title: group.title, items: items))
                }
            }
        }

        // Full-text hits are appended last: they are the slowest and the least
        // certain, so they never push a file or command out of the top rows.
        if !contentHits.isEmpty {
            built.append(CommandPaletteGroup(
                id: "contents",
                title: String(localized: "palette.group.contents", defaultValue: "文件内容"),
                items: contentHits
            ))
        }

        groups = built
        let count = flatItems.count
        if count == 0 {
            selection = 0
        } else if selection >= count {
            selection = count - 1
        }
    }
}
