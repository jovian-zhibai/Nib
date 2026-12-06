import Foundation

/// What a window would have to redraw if these settings changed.
///
/// `.settingsChanged` is a single broadcast for every preference, so a listener
/// cannot tell "the editor looks different now" from "the user toggled the dock
/// icon". Guarding on this snapshot is not the same question as "did anything
/// change" — several preferences reach the editor through the highlight pass,
/// which keeps running — it only answers "is the expensive part due":
/// re-rendering markdown previews, recolouring window chrome, and reloading the
/// clipboard grid.
///
/// Deliberately narrow: every field here must be one whose change actually
/// requires the work its predicate gates. A field that is missed costs nothing,
/// because the caller still runs its normal pass.
struct SettingsSnapshot: Equatable {
    var appearance: String
    var syntaxTheme: String
    var fontName: String
    var fontSize: Double
    var wordWrap: Bool
    var showLineNumbers: Bool
    var clipboardViewMode: String
    var clipboardPreviewLines: Int
    var clipboardFontSize: Double

    @MainActor
    init(_ settings: SettingsStore = .shared) {
        appearance = settings.appearanceOverride
        syntaxTheme = settings.syntaxTheme
        fontName = settings.editorFontName
        fontSize = settings.editorFontSize
        wordWrap = settings.wordWrap
        showLineNumbers = settings.showLineNumbers
        clipboardViewMode = settings.clipboardViewMode
        clipboardPreviewLines = settings.clipboardPreviewLines
        clipboardFontSize = settings.clipboardFontSize
    }

    /// Palette or syntax theme changed: editor colours, window chrome and any
    /// rendered preview all need a repaint. A `nil` previous snapshot means
    /// nothing has been applied yet, so everything is due.
    func requiresThemeRefresh(from previous: SettingsSnapshot?) -> Bool {
        guard let previous else { return true }
        return appearance != previous.appearance || syntaxTheme != previous.syntaxTheme
    }

    /// Font, wrap and gutter changed: the editor has to be re-measured. A theme
    /// switch does not need any of it, and the re-measure was the expensive half
    /// of the pass on a long document.
    func requiresLayoutRefresh(from previous: SettingsSnapshot?) -> Bool {
        guard let previous else { return true }
        return fontName != previous.fontName
            || fontSize != previous.fontSize
            || wordWrap != previous.wordWrap
            || showLineNumbers != previous.showLineNumbers
    }

    /// The clipboard grid lays out its cards from these, so a change has to
    /// reload the collection view — a theme change repaints it.
    func requiresClipboardReload(from previous: SettingsSnapshot?) -> Bool {
        guard let previous else { return true }
        return requiresThemeRefresh(from: previous)
            || clipboardViewMode != previous.clipboardViewMode
            || clipboardPreviewLines != previous.clipboardPreviewLines
            || clipboardFontSize != previous.clipboardFontSize
    }
}
