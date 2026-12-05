import Cocoa
import SwiftUI

final class OutlineSidebarViewController: NSViewController {
    let coordinator = OutlineCoordinator()
    private var hostingView: NSHostingView<OutlineSidebarView>?

    init() {
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError()
    }

    override func loadView() {
        view = NSView()
        view.wantsLayer = true
        view.translatesAutoresizingMaskIntoConstraints = false
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        let outlineView = OutlineSidebarView(coordinator: coordinator)
        let hosting = NSHostingView(rootView: outlineView)
        hosting.translatesAutoresizingMaskIntoConstraints = false
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = .clear
        view.addSubview(hosting)
        hostingView = hosting

        NSLayoutConstraint.activate([
            hosting.topAnchor.constraint(equalTo: view.topAnchor),
            hosting.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            hosting.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        NotificationCenter.default.addObserver(self, selector: #selector(applyTheme), name: .settingsChanged, object: nil)
        applyTheme()
    }

    @objc private func applyTheme() {
        let theme = EditorTheme.current(for: SettingsStore.shared.appearanceOverride)
        view.layer?.backgroundColor = theme.background.cgColor
        hostingView?.appearance = NSAppearance(named: theme.isDark ? .darkAqua : .aqua)
    }

    func updateOutline(text: String, language: String?) {
        coordinator.updateContent(text, language: language)
    }

    func clearOutline() {
        coordinator.clear()
    }

    func setTextView(_ textView: NSTextView?) {
        coordinator.setTextView(textView)
    }
}