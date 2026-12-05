import SwiftUI

/// The ⌘K palette: one search field over grouped tabs, clipboard entries and
/// commands. Replaces the second search entry point the app used to have in the
/// toolbar — the in-tab find overlay (⇧⌘F) stays, because it answers a different
/// question ("where in this text").
struct CommandPaletteView: View {
    @ObservedObject var model: CommandPaletteModel
    var onRun: (CommandPaletteItem) -> Void
    var onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var searchFocused: Bool

    private var theme: NibTheme.Palette {
        NibTheme.palette(dark: colorScheme == .dark)
    }

    private var accent: Color { Color(nsColor: theme.accent) }

    private let width: CGFloat = 560
    private let height: CGFloat = 420

    var body: some View {
        VStack(spacing: 0) {
            searchRow
            Divider()
            results
            Divider()
            footer
        }
        .frame(width: width, height: height)
        .background(Color(nsColor: theme.window), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color(nsColor: theme.separator), lineWidth: 1)
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onAppear { searchFocused = true }
    }

    private var searchRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField(
                String(localized: "palette.placeholder", defaultValue: "搜索标签页、剪贴板与命令"),
                text: $model.query
            )
            .textFieldStyle(.plain)
            .font(.system(size: 15))
            .focused($searchFocused)
            .onSubmit(runSelected)
            .onKeyPress(.upArrow) { model.moveSelection(by: -1); return .handled }
            .onKeyPress(.downArrow) { model.moveSelection(by: 1); return .handled }
            .onKeyPress(.escape) { onClose(); return .handled }
            Kbd("esc")
        }
        .padding(.horizontal, 16)
        .frame(height: 48)
    }

    private var results: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if model.groups.isEmpty {
                        Text(String(localized: "palette.empty", defaultValue: "没有匹配的结果"))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 24)
                    } else {
                        ForEach(model.groups) { group in
                            Text(group.title)
                                .font(.system(size: 10.5, weight: .semibold))
                                .tracking(0.6)
                                .foregroundStyle(.tertiary)
                                .padding(.horizontal, 16)
                                .padding(.top, 10)
                                .padding(.bottom, 2)

                            ForEach(group.items) { item in
                                row(item, index: index(of: item))
                                    .id(item.id)
                            }
                        }
                    }
                }
                .padding(.bottom, 8)
            }
            .onChange(of: model.selection) { _, _ in
                let items = model.flatItems
                guard items.indices.contains(model.selection) else { return }
                withAnimation(.easeOut(duration: 0.12)) {
                    proxy.scrollTo(items[model.selection].id, anchor: .center)
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func index(of item: CommandPaletteItem) -> Int {
        model.flatItems.firstIndex(where: { $0.id == item.id }) ?? 0
    }

    private func row(_ item: CommandPaletteItem, index: Int) -> some View {
        let selected = index == model.selection
        return Button {
            onRun(item)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: item.symbol)
                    .frame(width: 18)
                    .foregroundStyle(selected ? AnyShapeStyle(accent) : AnyShapeStyle(.secondary))
                Text(item.title)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                if let subtitle = item.subtitle {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(selected ? AnyShapeStyle(accent.opacity(0.85)) : AnyShapeStyle(.tertiary))
                        .lineLimit(1)
                }
            }
            .font(.system(size: 13))
            .padding(.horizontal, 10)
            .frame(height: 30)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(selected ? accent.opacity(0.16) : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8)
        .onHover { hovering in
            if hovering { model.selection = index }
        }
    }

    private var footer: some View {
        HStack(spacing: 14) {
            hint("↑↓", String(localized: "palette.hint_move", defaultValue: "选择"))
            hint("⏎", String(localized: "palette.hint_run", defaultValue: "执行"))
            Spacer()
        }
        .font(.system(size: 10.5))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 16)
        .frame(height: 28)
    }

    private func hint(_ key: String, _ label: String) -> some View {
        HStack(spacing: 4) {
            Kbd(key)
            Text(label)
        }
    }

    private func runSelected() {
        let items = model.flatItems
        guard items.indices.contains(model.selection) else { return }
        onRun(items[model.selection])
    }
}

/// Small keyboard-cap chip used in the palette's footer and search row.
private struct Kbd: View {
    let text: String
    @Environment(\.colorScheme) private var scheme

    init(_ text: String) { self.text = text }

    private var isDark: Bool { scheme == .dark }

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color(nsColor: NibTheme.palette(dark: isDark).tabBar))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(Color(nsColor: NibTheme.palette(dark: isDark).separator), lineWidth: 1)
            )
    }
}
