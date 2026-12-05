import AppKit

/// Copy and button order for the "you have unsaved work" prompts.
///
/// Split out from the modal itself so the wording and the response mapping can be
/// tested without blocking a run loop. Building the sentence here also avoids the
/// trap the old code fell into: a `%@` inside a localized *value* is not
/// substituted by `String(localized:)`, so the dialog showed a literal "%@"
/// instead of the file name.
enum UnsavedChangesPrompt {
    enum Choice {
        case save
        case discard
        case cancel
    }

    struct Content: Equatable {
        let title: String
        let message: String
        let buttons: [String]
    }

    // MARK: - Single file (closing a tab)

    static func closeTab(named name: String) -> Content {
        Content(
            title: String(localized: "alert.save_changes.title", defaultValue: "要保存更改吗？"),
            message: name + "\n\n" + String(localized: "alert.save_changes.message", defaultValue: "如果不保存，你的更改将会丢失。"),
            buttons: [
                String(localized: "alert.save_changes.save", defaultValue: "保存"),
                String(localized: "alert.save_changes.dont_save", defaultValue: "不保存"),
                String(localized: "alert.save_changes.cancel", defaultValue: "取消")
            ]
        )
    }

    // MARK: - Quitting

    static func quit(names: [String]) -> Content {
        let shown = names.prefix(5).joined(separator: nameSeparator)
        // A bare count in brackets needs no grammar to agree with, which keeps
        // the sentence correct in all twelve languages without extra strings.
        let rest = names.count > 5 ? " …(\(names.count))" : ""

        return Content(
            title: String(localized: "quit.unsaved.title", defaultValue: "有文件还没保存"),
            message: shown + rest + "\n\n" + String(localized: "quit.unsaved.message", defaultValue: "这些改动还没写回磁盘，退出前要保存吗？"),
            buttons: [
                String(localized: "quit.unsaved.save", defaultValue: "保存并退出"),
                String(localized: "quit.unsaved.discard", defaultValue: "不保存"),
                String(localized: "quit.unsaved.cancel", defaultValue: "取消")
            ]
        )
    }

    /// Only used to join file names in the quit message; a comma reads wrong in
    /// Chinese, so it follows the app language.
    private static var nameSeparator: String {
        if Locale.current.language.languageCode?.identifier == "zh" { return "、" }
        return ", "
    }

    // MARK: - Alert

    static func makeAlert(_ content: Content) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = content.title
        alert.informativeText = content.message
        for title in content.buttons {
            alert.addButton(withTitle: title)
        }

        // A modal alert is its own window, so it does not inherit the editor's
        // forced appearance: a dark app used to pop a bright white dialog.
        if let appearance = NSApp.keyWindow?.effectiveAppearance
            ?? NSApp.windows.first(where: { $0.isVisible })?.effectiveAppearance {
            alert.window.appearance = appearance
        }
        return alert
    }

    /// Anything that is not the first or second button means "stop": closing the
    /// dialog with Escape must never discard work.
    static func choice(for response: NSApplication.ModalResponse) -> Choice {
        switch response {
        case .alertFirstButtonReturn: return .save
        case .alertSecondButtonReturn: return .discard
        default: return .cancel
        }
    }
}