# Changelog

## 1.0.2

No user-facing changes — a maintenance release that keeps the repository honest.

Under the hood:
- Removed `OutlineItem.label`, an unused property that still carried six hard-coded Chinese strings
- Removed an unused `clipboardIcon` image asset and a stray copy of the app icon that no build step read
- Corrected the developer notes: the test count and the two scheme names had drifted from the project

## 1.0.1

Fixes:
- The outline panel's labels, its font menu and its filter placeholder were hard-coded Chinese and stayed Chinese in every locale; they are now translated into all 12 languages, and so are the source/preview toolbar labels that were missing from the catalogue
- The file browser's empty-folder hint was hard-coded English and stayed English in every other locale
- Switching appearance or syntax theme in Settings no longer stalls: the theme is loaded once per window instead of once per tab, and a large document repaints its visible window instead of the entire buffer
- Turning the clipboard manager off now removes the Documents/Clipboard switch from the toolbar, the clipboard history and command from ⌘K, and the global clipboard hotkey, instead of leaving an empty workspace behind
- The CI failure notifier no longer fails the run when the Feishu webhook is not configured, which used to bury the test failure it was reporting
- The About panel shows the copyright line

## 1.0.0

Features:
- Tabs and split panes – horizontal or vertical splits (⇧⌘D / ⇧⌃⌘D), tab bar overflow scrolling, restore the exact pane layout on relaunch
- Markdown live preview (⇧⌘P) with scroll sync, fold the source pane away (⌥⌘P), and edit blocks in place from the preview
- Local images render inline as data URIs, including relative and `../` paths
- Document outline (⇧⌘O) built from headings, functions and `MARK` comments, with filtering and click-to-jump
- File browser sidebar (⌘B) with folder search, plus cross-tab search over open documents (⇧⌘F)
- Command palette (⌘K) for tabs, folders, file contents, clipboard entries and commands
- Syntax highlighting for 20+ languages with automatic detection and nine light/dark themes
- Clipboard manager with 1 000-entry history, grid and list views, ⌘/⌥ copy and paste, and image filtering
- Pasting a screenshot saves it under `images/` and inserts the Markdown for it
- Lists and checklists continue automatically, toggle on click, and cross out when done
- Session persistence for tabs, content and caret positions; iCloud sync for sessions and clipboard history (App Store build only – the direct download has no iCloud entitlement)
- Line numbers, soft wrap, bracket completion, ⌘-click links, always on top, and per-tab statistics
- In-app update check against GitHub Releases – notifies and links, never installs
- 12 localisations: en, es, fr, de, ru, ja, zh-Hans, zh-Hant, ko, pt-BR, it, pl
- Two schemes from one codebase – direct/DMG download and an App Store build
