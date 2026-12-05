import SwiftUI

/// Bottom status bar: save state, format, and live document counts.
///
/// Counts come from `TabStore`, which is refreshed on every text change, so the
/// numbers track typing without a timer. The bar hides itself while the
/// clipboard workspace is in front, because none of these numbers describe it.
struct EditorStatusBarView: View {
    let coordinator: EditorCoordinator
    @ObservedObject private var store = TabStore.shared
    @Environment(\.colorScheme) private var colorScheme
    @State private var isClipboardActive = false
    /// Counting a large document is linear, so it is done after typing pauses
    /// rather than inside `body` on every keystroke.
    @State private var counts = TabStats.Counts.zero
    @State private var countWork: DispatchWorkItem?

    private var tab: TabData? {
        store.tabs.first { $0.id == store.selectedTabID }
    }

    private var wordCount: Int { counts.words }
    private var lineCount: Int { counts.lines }
    private var readingMinutes: Int {
        max(1, Int((Double(counts.words) / 300.0).rounded()))
    }

    private func scheduleCount(_ content: String?) {
        countWork?.cancel()
        let text = content ?? ""
        let work = DispatchWorkItem { counts = TabStats.counts(of: text) }
        countWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
    }

    var body: some View {
        HStack(spacing: 10) {
            if let tab, !isClipboardActive {
                Circle()
                    .fill(tab.isDirty ? Color(nsColor: .systemOrange) : Color(nsColor: .systemGreen))
                    .frame(width: 6, height: 6)
                Text(tab.isDirty
                     ? String(localized: "status.unsaved", defaultValue: "未保存")
                     : String(localized: "status.saved", defaultValue: "已保存"))
                Text(TabStats.displayName(forLanguage: tab.language))
                    .foregroundStyle(.tertiary)
            }

            Spacer(minLength: 8)

            if tab != nil, !isClipboardActive {
                // Numbers are appended rather than interpolated into the key so
                // every locale gets a plain string with no plural/format rules.
                Text(String(localized: "status.words", defaultValue: "字数") + " \(wordCount)")
                Text(String(localized: "status.lines", defaultValue: "行") + " \(lineCount)")
                Text(String(localized: "status.reading", defaultValue: "阅读")
                     + " \(readingMinutes) "
                     + String(localized: "status.minutes_unit", defaultValue: "分钟"))
                    .foregroundStyle(.tertiary)
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        // An explicit token, not `.windowBackgroundColor`: that resolves to the
        // same white as the editor and the bar disappears into it.
        .background(Color(nsColor: NibTheme.palette(dark: colorScheme == .dark).statusBar))
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Color(nsColor: NibTheme.palette(dark: colorScheme == .dark).separator))
                .frame(height: 1)
        }
        .onAppear {
            refresh()
            countWork?.cancel()
            counts = TabStats.counts(of: tab?.content ?? "")
        }
        .onChange(of: tab?.content) { _, newValue in
            scheduleCount(newValue)
        }
        .onReceive(NotificationCenter.default.publisher(for: EditorCoordinator.activeTabChanged)) { _ in
            refresh()
        }
    }

    private func refresh() {
        isClipboardActive = coordinator.isClipboardActive
    }
}
