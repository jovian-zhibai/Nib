import Cocoa
import Combine
import SwiftUI

@MainActor @Observable
final class OutlineCoordinator {
    private(set) var outlineItems: [OutlineItem] = []
    var selection: OutlineItem.ID? {
        didSet {
            guard !isOwnSelectionChange else { return }
            selectItem(id: selection)
        }
    }

    private var isOwnSelectionChange = false
    private var selectionObserver: AnyCancellable?
    private var parseTask: Task<Void, Never>?
    private var textView: NSTextView?

    func updateContent(_ text: String, language: String?) {
        parseTask?.cancel()
        let parser = OutlineParser()
        parseTask = Task { [weak self] in
            let items = parser.parse(text, language: language)
            guard let self, !Task.isCancelled else { return }
            self.outlineItems = items
            self.updateSelectionFromTextView()
        }
    }

    func setTextView(_ textView: NSTextView?) {
        self.textView = textView
        observeTextView()
    }

    func clear() {
        parseTask?.cancel()
        outlineItems = []
        selection = nil
        setTextView(nil)
    }

    func selectItem(id: OutlineItem.ID?) {
        guard let id,
              let item = outlineItems.first(where: { $0.id == id }),
              let textView = self.textView,
              textView.string.utf16.count >= item.range.upperBound
        else { return }

        textView.setSelectedRange(item.range)
        // `scrollRangeToVisible` only guarantees visibility, so the target lands
        // wherever it happens to fall — usually the middle or the bottom. The
        // preview scrolls the same heading to the top of its viewport, so align
        // the source the same way or the two panes disagree.
        if let scrollView = textView.enclosingScrollView {
            MarkdownSyncBridge.scrollEditor(textView, in: scrollView, to: item.range.location)
        } else {
            textView.scrollRangeToVisible(item.range)
        }
        textView.window?.makeFirstResponder(textView)

        // Keep the Markdown preview in sync: scroll to the same heading.
        if item.kind?.isHeading == true {
            if let selectedIndex = outlineItems.firstIndex(where: { $0.id == id }) {
                let headingIndex = outlineItems[..<selectedIndex].filter { $0.kind?.isHeading == true }.count
                MarkdownPreviewScroller.shared.scrollToHeading(headingIndex)
            }
        }
    }

    private func observeTextView() {
        selectionObserver = nil
        guard let textView = self.textView else { return }

        selectionObserver = NotificationCenter.default.publisher(for: NSTextView.didChangeSelectionNotification, object: textView)
            .map { $0.object as! NSTextView }
            .filter { !$0.hasMarkedText() }
            .filter { $0.textStorage?.editedMask.contains(.editedCharacters) == false }
            .sink { [weak self] _ in
                self?.updateSelectionFromTextView()
            }
    }

    private func updateSelectionFromTextView() {
        guard let textView = self.textView,
              let item = outlineItems.item(at: textView.selectedRange.location)
        else { return }

        isOwnSelectionChange = true
        selection = item.id
        isOwnSelectionChange = false
    }
}