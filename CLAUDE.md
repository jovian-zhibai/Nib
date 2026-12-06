# Nib

macOS 轻量写作工作台：文件树 / Markdown 预览 / 大纲 / 剪贴板。Swift, AppKit, SwiftUI.

## Build

```bash
xcodegen generate
xcodebuild -scheme Nib -configuration Debug build
xcodebuild -scheme Nib -configuration Debug test
```

Always run `xcodegen generate` after changing `project.yml` or adding/removing source files.

## Project structure

- `Sources/` – app code (App, Editor, Clipboard, Settings, Hotkey, Resources)
- `Tests/` – unit tests (489 tests); keep the count in step with `xcodebuild test`
- `Packages/Bonsplit/` – local Swift package for split panes and tab bar
- `scripts/` – build scripts
- `project.yml` – XcodeGen project definition

## Localization

All user-facing strings use `String(localized:defaultValue:)` with structured keys:

```swift
String(localized: "menu.file.new_tab", defaultValue: "New tab")
```

Key format: `{area}.{context}.{name}` – e.g. `menu.file.*`, `alert.save_changes.*`, `settings.general.*`, `clipboard.*`, `toolbar.*`, `tab.context.*`, `time.*`, `update.*`, `accessibility.*`.

After adding new strings:
1. Build (Xcode populates `Sources/Resources/Localizable.xcstrings`)
2. Claude translates the new keys into all 12 languages (de, en, es, fr, it, ja, ko, pl, pt-BR, ru, zh-Hans, zh-Hant) directly in `Localizable.xcstrings`, with `state: "translated"` on each non-English unit

## Distribution

Two schemes from one codebase:
- `Nib` (Debug/Release) – direct/DMG with `nib-direct.entitlements`
- `NibAppStore` (Debug-AppStore/Release-AppStore) – App Store with `nib.entitlements`, sets `APPSTORE` compilation condition

## Conventions

- Version in `project.yml`: `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION`
- European-style titles, not American Title Case
- En dashes (–), not em dashes (—)

## Layout diagnostics

`open --env NIB_SELFCHECK=1 -a Nib.app` renders the window's views to
`/tmp/nib-selfcheck/*.png`, dumps the resolved view geometry to `report.json`,
walks the clipboard workspace, opens the palette, then quits. Use it to check
that a layout change actually landed; it needs no Screen Recording permission.
