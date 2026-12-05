import AppKit
import SwiftUI
import Bonsplit

/// Window chrome palette.
///
/// One source of truth for the window, the tab bar, the sidebar and the status
/// bar. Before this existed, the window background was derived by blending the
/// editor theme colour 6% toward black or white while the tab bar used system
/// surfaces, so the chrome and the document could end up on different
/// temperature scales.
enum NibTheme {

    struct Palette {
        /// Behind everything: what the translucent tab bar samples.
        let window: NSColor
        /// Tab strip background.
        let tabBar: NSColor
        /// Selected tab pill.
        let tabActive: NSColor
        /// Sidebar (file browser / clipboard filters).
        let sidebar: NSColor
        /// Hairline separators.
        let separator: NSColor
        /// Bottom status bar.
        let statusBar: NSColor
        /// Selection / focus / links. One accent for the whole product.
        let accent: NSColor
    }

    static func palette(dark: Bool) -> Palette {
        if dark {
            return Palette(
                window: hex(0x1B1B1F),
                tabBar: hex(0x212127),
                tabActive: hex(0x2A2A32),
                sidebar: hex(0x17171A),
                separator: hex(0x2E2E36),
                statusBar: hex(0x1B1B1F),
                accent: hex(0x8FB0FF)
            )
        }
        return Palette(
            window: hex(0xFFFFFF),
            tabBar: hex(0xECECEF),
            tabActive: hex(0xFFFFFF),
            sidebar: hex(0xF2F2F4),
            separator: hex(0xE1E1E5),
            statusBar: hex(0xF7F7F9),
            accent: hex(0x2B52B8)
        )
    }

    /// Resolves the palette for the user's appearance setting. `NSApp` is nil in
    /// a bare test process, so fall back to the ambient appearance.
    static func palette(for appearance: String) -> Palette {
        switch appearance {
        case "light": return palette(dark: false)
        case "dark": return palette(dark: true)
        default:
            let resolved = NSApp?.effectiveAppearance ?? NSAppearance.currentDrawing()
            return palette(dark: resolved.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
        }
    }

    /// Pushes the chrome colours into the split-view package, which cannot
    /// import the app module and therefore exposes plain colour overrides.
    static func applyChrome(_ palette: Palette) {
        BonsplitTheme.shared.barBackground = palette.tabBar
        BonsplitTheme.shared.activeTabBackground = palette.tabActive
        BonsplitTheme.shared.separator = palette.separator
    }

    /// SwiftUI-side accent that follows the palette instead of the system
    /// accent colour, so the palette, settings and window chrome agree.
    static func accentColor(_ scheme: ColorScheme) -> Color {
        Color(nsColor: palette(dark: scheme == .dark).accent)
    }

    private static func hex(_ value: UInt32) -> NSColor {
        let r = CGFloat((value >> 16) & 0xFF) / 255.0
        let g = CGFloat((value >> 8) & 0xFF) / 255.0
        let b = CGFloat(value & 0xFF) / 255.0
        return NSColor(srgbRed: r, green: g, blue: b, alpha: 1.0)
    }
}
