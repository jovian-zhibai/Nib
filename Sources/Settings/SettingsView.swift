import SwiftUI

enum SettingsTab: String, CaseIterable, Identifiable {
    case general
    case editor
    case appearance
    case clipboard
    case shortcuts

    var id: String { rawValue }

    var label: String {
        switch self {
        case .general: return String(localized: "settings.tab.general", defaultValue: "General")
        case .editor: return String(localized: "settings.tab.editor", defaultValue: "Editor")
        case .appearance: return String(localized: "settings.tab.appearance", defaultValue: "Appearance")
        case .clipboard: return String(localized: "settings.tab.clipboard", defaultValue: "Clipboard")
        case .shortcuts: return String(localized: "settings.tab.shortcuts", defaultValue: "快捷键")
        }
    }

    var icon: String {
        switch self {
        case .general: return "gearshape"
        case .editor: return "square.and.pencil"
        case .appearance: return "paintbrush"
        case .clipboard: return "paperclip"
        case .shortcuts: return "keyboard"
        }
    }
}

struct SettingsView: View {
    @ObservedObject private var store = SettingsStore.shared
    @State private var selectedTab: SettingsTab = .general

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            Group {
                switch selectedTab {
                case .general:
                    GeneralSettingsView(store: store)
                case .editor:
                    EditorSettingsView(store: store)
                case .appearance:
                    AppearanceSettingsView(store: store)
                case .clipboard:
                    ClipboardSettingsView(store: store)
                case .shortcuts:
                    ShortcutsSettingsView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 760, minHeight: 520)
        .onAppear {
            store.syncLaunchAtLoginStatus()
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(SettingsTab.allCases) { tab in
                let isSelected = selectedTab == tab
                Button {
                    selectedTab = tab
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: tab.icon)
                            .frame(width: 16)
                            .foregroundStyle(isSelected
                                             ? AnyShapeStyle(NibTheme.accentColor(colorScheme))
                                             : AnyShapeStyle(.secondary))
                        Text(tab.label)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .font(.system(size: 12.5))
                    .padding(.vertical, 6)
                    .padding(.horizontal, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(isSelected
                                  ? NibTheme.accentColor(colorScheme).opacity(0.15)
                                  : Color.clear)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(width: 186)
        .background(Color.primary.opacity(0.03))
    }
}

struct GeneralSettingsView: View {
    @ObservedObject var store: SettingsStore
    @ObservedObject private var tabStore = TabStore.shared
    @State private var now = Date()
    private let timer = Timer.publish(every: 30, on: .main, in: .common).autoconnect()

    var body: some View {
        Form {
            Section {
                Toggle(String(localized: "settings.general.open_at_login", defaultValue: "Open at login"), isOn: $store.launchAtLogin)
                ShortcutRecorderView(
                    label: String(localized: "settings.general.show_nib", defaultValue: "Show Nib"),
                    shortcut: $store.shortcut,
                    shortcutKeys: Binding(
                        get: { store.shortcutKeys },
                        set: { store.shortcutKeys = $0 }
                    )
                )
                Toggle(String(localized: "settings.general.show_in_dock", defaultValue: "Show in dock"), isOn: $store.showInDock)
                    .disabled(!store.showInMenuBar)
                Toggle(String(localized: "settings.general.show_in_menu_bar", defaultValue: "Show in menu bar"), isOn: $store.showInMenuBar)
                    .disabled(!store.showInDock)
                VStack(alignment: .leading, spacing: 4) {
                    VStack(alignment: .leading, spacing: 4) {
                    Toggle(String(localized: "settings.general.check_updates", defaultValue: "自动检查更新"), isOn: $store.checkForUpdates)
                    Text(String(localized: "settings.general.check_updates_description", defaultValue: "每天最多向 GitHub 查询一次最新版本，不会自动下载或安装。"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Toggle(String(localized: "settings.general.new_tab_on_launch", defaultValue: "New tab on launch"), isOn: $store.newTabOnLaunch)
                    Text(String(localized: "settings.general.new_tab_on_launch_description", defaultValue: "Creates an empty tab on launch if none exists."))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Toggle(String(localized: "settings.general.icloud_sync", defaultValue: "iCloud sync"), isOn: Binding(
                        get: { store.icloudSync },
                        set: { store.setICloudSync($0) }
                    ))
                    Text(String(localized: "settings.general.icloud_sync_description", defaultValue: "Syncs scratch tabs and clipboard history (text only) across devices. File-backed tabs are not synced."))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if store.icloudSync {
                        Text(lastSyncLabel)
                            .font(.footnote)
                            .foregroundStyle(.tertiary)
                            .onReceive(timer) { now = $0 }
                    }
                }
            }

            Section(String(localized: "settings.general.about", defaultValue: "About")) {
                HStack {
                    Text(String(localized: "settings.general.version", defaultValue: "Version"))
                    Spacer()
                    Text(appVersion)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var lastSyncLabel: String {
        guard let date = tabStore.lastICloudSync else {
            return String(localized: "settings.general.sync_not_yet", defaultValue: "Not yet synced")
        }
        let seconds = Int(now.timeIntervalSince(date))
        if seconds < 5 {
            return String(localized: "settings.general.sync_just_now", defaultValue: "Last synced: just now")
        } else if seconds < 60 {
            return String(localized: "settings.general.sync_seconds_ago", defaultValue: "Last synced: \(seconds)s ago")
        } else {
            let minutes = seconds / 60
            return String(localized: "settings.general.sync_minutes_ago", defaultValue: "Last synced: \(minutes) min ago")
        }
    }
}

struct EditorSettingsView: View {
    @ObservedObject var store: SettingsStore

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle(String(localized: "settings.editor.auto_save", defaultValue: "自动保存"), isOn: $store.autoSave)
                    Text(String(localized: "settings.editor.auto_save_description", defaultValue: "改动停顿 1 秒后写回磁盘。只对有文件位置的标签生效。"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Toggle(String(localized: "settings.editor.word_wrap", defaultValue: "Word wrap"), isOn: $store.wordWrap)
                Toggle(String(localized: "settings.editor.show_line_numbers", defaultValue: "Show line numbers"), isOn: $store.showLineNumbers)
                Toggle(String(localized: "settings.editor.highlight_current_line", defaultValue: "Highlight current line"), isOn: $store.highlightCurrentLine)
                Toggle(String(localized: "settings.editor.clickable_links", defaultValue: "Clickable links"), isOn: $store.clickableLinks)
                VStack(alignment: .leading, spacing: 4) {
                    Toggle(String(localized: "settings.editor.spell_checking", defaultValue: "Spell checking"), isOn: $store.spellChecking)
                    Text(String(localized: "settings.editor.spell_checking_description", defaultValue: "Enabled for plain text and markdown only."))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            Section(String(localized: "settings.editor.indentation", defaultValue: "Indentation")) {
                Toggle(String(localized: "settings.editor.indent_using_spaces", defaultValue: "Indent using spaces"), isOn: $store.indentUsingSpaces)
                Picker(String(localized: "settings.editor.tab_width", defaultValue: "Tab width"), selection: $store.tabWidth) {
                    ForEach(1...8, id: \.self) { n in
                        // A bare numeral is not copy: routing it through
                        // `Text("…")` extracts a `%lld` catalogue key that no
                        // translator can act on.
                        Text(verbatim: "\(n)").tag(n)
                    }
                }
            }

            Section(String(localized: "settings.editor.spacing", defaultValue: "Spacing")) {
                HStack {
                    Text(String(localized: "settings.editor.line_spacing", defaultValue: "Line spacing"))
                    Spacer()
                    TextField("", value: $store.lineSpacing, format: .number.precision(.fractionLength(1)))
                        .frame(width: 60)
                        .multilineTextAlignment(.trailing)
                        .textFieldStyle(.roundedBorder)
                    Stepper("", value: $store.lineSpacing, in: 1.0...2.0, step: 0.1)
                        .labelsHidden()
                        .controlSize(.small)
                }
                HStack {
                    Text(String(localized: "settings.editor.letter_spacing", defaultValue: "Letter spacing"))
                    Spacer()
                    TextField("", value: $store.letterSpacing, format: .number.precision(.fractionLength(1)))
                        .frame(width: 60)
                        .multilineTextAlignment(.trailing)
                        .textFieldStyle(.roundedBorder)
                    Stepper("", value: $store.letterSpacing, in: 0.0...5.0, step: 0.5)
                        .labelsHidden()
                        .controlSize(.small)
                }
            }

            Section(String(localized: "settings.editor.lists", defaultValue: "Lists")) {
                Toggle(String(localized: "settings.editor.bullet_lists", defaultValue: "Bullet lists"), isOn: $store.bulletListsEnabled)
                Toggle(String(localized: "settings.editor.numbered_lists", defaultValue: "Numbered lists"), isOn: $store.numberedListsEnabled)
                Toggle(String(localized: "settings.editor.checklists", defaultValue: "Checklists"), isOn: $store.checklistsEnabled)
            }

        }
        .formStyle(.grouped)
    }
}

struct AppearanceSettingsView: View {
    @ObservedObject var store: SettingsStore

    var body: some View {
        Form {
            Section(String(localized: "settings.appearance.theme", defaultValue: "Theme")) {
                Picker(String(localized: "settings.appearance.appearance", defaultValue: "Appearance"), selection: $store.appearanceOverride) {
                    Text(String(localized: "settings.appearance.system", defaultValue: "System")).tag("system")
                    Text(String(localized: "settings.appearance.light", defaultValue: "Light")).tag("light")
                    Text(String(localized: "settings.appearance.dark", defaultValue: "Dark")).tag("dark")
                }
                Picker(String(localized: "settings.appearance.syntax_theme", defaultValue: "Syntax theme"), selection: $store.syntaxTheme) {
                    ForEach(SyntaxThemeRegistry.themes, id: \.id) { theme in
                        Text(theme.displayName).tag(theme.id)
                    }
                }
            }

            Section(String(localized: "settings.appearance.font", defaultValue: "Font")) {
                Picker(String(localized: "settings.appearance.font", defaultValue: "Font"), selection: $store.editorFontName) {
                    ForEach(SettingsStore.availableFonts, id: \.name) { font in
                        Text(font.displayName).tag(font.name)
                    }
                }

                HStack {
                    Text(String(localized: "settings.appearance.size", defaultValue: "Size"))
                    Spacer()
                    TextField("", value: $store.editorFontSize, format: .number)
                        .frame(width: 50)
                        .textFieldStyle(.roundedBorder)
                    Stepper("", value: $store.editorFontSize, in: 8...36, step: 1)
                        .labelsHidden()
                        .controlSize(.small)
                }
            }
        }
        .formStyle(.grouped)
    }
}

struct ClipboardSettingsView: View {
    @ObservedObject var store: SettingsStore

    var body: some View {
        Form {
            Section {
                Toggle(String(localized: "settings.clipboard.enable", defaultValue: "Enable clipboard manager"), isOn: $store.clipboardEnabled)
                if store.clipboardEnabled {
                    ShortcutRecorderView(
                        label: String(localized: "settings.clipboard.show_clipboard", defaultValue: "Show clipboard"),
                        shortcut: $store.clipboardShortcut,
                        shortcutKeys: Binding(
                            get: { store.clipboardShortcutKeys },
                            set: { store.clipboardShortcutKeys = $0 }
                        )
                    )
                }
            }

            if store.clipboardEnabled {
                Section(String(localized: "settings.clipboard.behaviour", defaultValue: "Behaviour")) {
                    Picker(String(localized: "settings.clipboard.default_action", defaultValue: "Default action"), selection: $store.clipboardClickAction) {
                        Text(String(localized: "settings.clipboard.copy_to_clipboard", defaultValue: "Copy to clipboard")).tag("copy")
                        Text(String(localized: "settings.clipboard.paste_into_app", defaultValue: "Paste into active app")).tag("paste")
                    }
                }

                Section(String(localized: "settings.clipboard.history", defaultValue: "History")) {
                    VStack(alignment: .leading, spacing: 4) {
                        Picker(String(localized: "settings.clipboard.auto_delete", defaultValue: "Auto-delete entries older than"), selection: $store.clipboardAutoDelete) {
                            Text(String(localized: "settings.clipboard.never", defaultValue: "Never")).tag("never")
                            Text(String(localized: "settings.clipboard.1_hour", defaultValue: "1 hour")).tag("1h")
                            Text(String(localized: "settings.clipboard.12_hours", defaultValue: "12 hours")).tag("12h")
                            Text(String(localized: "settings.clipboard.1_day", defaultValue: "1 day")).tag("1d")
                            Text(String(localized: "settings.clipboard.7_days", defaultValue: "7 days")).tag("7d")
                            Text(String(localized: "settings.clipboard.14_days", defaultValue: "14 days")).tag("14d")
                            Text(String(localized: "settings.clipboard.30_days", defaultValue: "30 days")).tag("30d")
                        }
                        Text(String(localized: "settings.clipboard.max_entries", defaultValue: "Clipboard history stores up to 1,000 entries maximum."))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                Section(String(localized: "settings.clipboard.display", defaultValue: "Display")) {
                    Picker(String(localized: "settings.clipboard.view_mode", defaultValue: "View mode"), selection: $store.clipboardViewMode) {
                        Text(String(localized: "settings.clipboard.grid", defaultValue: "Grid")).tag("grid")
                        Text(String(localized: "settings.clipboard.panels", defaultValue: "Panels")).tag("panels")
                    }
                    HStack {
                        Text(String(localized: "settings.clipboard.preview_lines", defaultValue: "Preview lines"))
                        Spacer()
                        TextField("", value: $store.clipboardPreviewLines, format: .number)
                            .frame(width: 50)
                            .textFieldStyle(.roundedBorder)
                        Stepper("", value: $store.clipboardPreviewLines, in: 1...20)
                            .labelsHidden()
                            .controlSize(.small)
                    }
                    HStack {
                        Text(String(localized: "settings.clipboard.font_size", defaultValue: "Font size"))
                        Spacer()
                        TextField("", value: $store.clipboardFontSize, format: .number)
                            .frame(width: 50)
                            .textFieldStyle(.roundedBorder)
                        Stepper("", value: $store.clipboardFontSize, in: 8...24, step: 1)
                            .labelsHidden()
                            .controlSize(.small)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onChange(of: store.clipboardAutoDelete) {
            ClipboardStore.shared.pruneExpiredEntries()
        }
    }
}


// MARK: - Shortcuts

/// One place that answers "what can I press". The menu shows the same keys, but
/// nobody opens nine menus to learn an app.
struct ShortcutsSettingsView: View {
    private struct Shortcut: Identifiable {
        let id: String
        let action: String
        let keys: String
    }

    private var groups: [(title: String, items: [Shortcut])] {
        [
            (String(localized: "settings.shortcuts.group.general", defaultValue: "通用"), [
                Shortcut(id: "palette", action: String(localized: "menu.view.command_palette", defaultValue: "命令面板"), keys: "⌘K"),
                Shortcut(id: "settings", action: String(localized: "menu.app.settings", defaultValue: "设置"), keys: "⌘,"),
                Shortcut(id: "search", action: String(localized: "menu.edit.search_all_tabs", defaultValue: "搜索所有标签页"), keys: "⇧⌘F")
            ]),
            (String(localized: "settings.shortcuts.group.file", defaultValue: "文件"), [
                Shortcut(id: "new", action: String(localized: "menu.file.new_tab", defaultValue: "新建标签页"), keys: "⌘T"),
                Shortcut(id: "open", action: String(localized: "menu.file.open", defaultValue: "打开文件"), keys: "⌘O"),
                Shortcut(id: "save", action: String(localized: "menu.file.save", defaultValue: "保存"), keys: "⌘S"),
                Shortcut(id: "close", action: String(localized: "menu.file.close_tab", defaultValue: "关闭标签页"), keys: "⌘W")
            ]),
            (String(localized: "settings.shortcuts.group.view", defaultValue: "视图"), [
                Shortcut(id: "sidebar", action: String(localized: "menu.view.toggle_sidebar", defaultValue: "文件树"), keys: "⌘B"),
                Shortcut(id: "outline", action: String(localized: "menu.view.toggle_outline", defaultValue: "大纲"), keys: "⇧⌘O"),
                Shortcut(id: "preview", action: String(localized: "toolbar.preview", defaultValue: "预览"), keys: "⇧⌘P"),
                Shortcut(id: "previewedit", action: String(localized: "toolbar.edit_preview", defaultValue: "在预览中编辑"), keys: "⌥⌘E")
            ])
        ]
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                ForEach(groups, id: \.title) { group in
                    VStack(alignment: .leading, spacing: 0) {
                        Text(group.title)
                            .font(.system(size: 10.5, weight: .semibold))
                            .tracking(0.6)
                            .foregroundStyle(.tertiary)
                            .padding(.bottom, 6)
                        ForEach(group.items) { item in
                            HStack {
                                Text(item.action)
                                    .font(.system(size: 12.5))
                                Spacer(minLength: 12)
                                Text(item.keys)
                                    .font(.system(size: 11.5, design: .rounded))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(
                                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                                            .fill(Color.primary.opacity(0.06))
                                    )
                            }
                            .padding(.vertical, 7)
                            Divider()
                        }
                    }
                }
            }
            .padding(24)
        }
    }
}
