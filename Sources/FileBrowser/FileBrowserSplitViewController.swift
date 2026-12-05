import AppKit

final class FileBrowserSplitViewController: NSSplitViewController {
    private let sidebarItem: NSSplitViewItem
    private let contentItem: NSSplitViewItem
    private let inspectorItem: NSSplitViewItem
    private let fileBrowserContainer = FileBrowserContainerView()
    let outlineViewController = OutlineSidebarViewController()

    init(contentView: NSView) {
        let sidebarVC = NSViewController()
        sidebarVC.view = fileBrowserContainer

        let contentVC = NSViewController()
        contentVC.view = contentView

        sidebarItem = NSSplitViewItem(viewController: sidebarVC)
        sidebarItem.canCollapse = true
        sidebarItem.minimumThickness = 120
        sidebarItem.maximumThickness = 400
        sidebarItem.preferredThicknessFraction = 0.2

        contentItem = NSSplitViewItem(viewController: contentVC)
        contentItem.minimumThickness = 320

        inspectorItem = NSSplitViewItem(inspectorWithViewController: outlineViewController)
        inspectorItem.canCollapse = true
        inspectorItem.minimumThickness = 180
        inspectorItem.maximumThickness = 400
        inspectorItem.isCollapsed = true

        super.init(nibName: nil, bundle: nil)

        addSplitViewItem(sidebarItem)
        addSplitViewItem(contentItem)
        addSplitViewItem(inspectorItem)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError()
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        splitView.autosaveName = "FileBrowserSplit"
        splitView.dividerStyle = .thin

        fileBrowserContainer.onClose = { [weak self] in
            self?.toggleSidebar()
        }

        // Restore sidebar state
        let visible = UserDefaults.standard.object(forKey: "fileBrowserSidebarVisible") as? Bool ?? false
        sidebarItem.isCollapsed = !visible

        // Restore the outline too. A restored session should look like the
        // window that was quit, not like a fresh install.
        let outlineVisible = UserDefaults.standard.object(forKey: "outlineVisible") as? Bool ?? false
        inspectorItem.isCollapsed = !outlineVisible

        // Restore folder
        if visible {
            FileTreeStore.shared.restoreFolder()
        }
    }

    // MARK: - Public

    var onFileSelected: ((URL) -> Void)? {
        get { fileBrowserContainer.onFileSelected }
        set { fileBrowserContainer.onFileSelected = newValue }
    }

    func toggleSidebar() {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            sidebarItem.animator().isCollapsed.toggle()
        }

        let visible = !sidebarItem.isCollapsed
        UserDefaults.standard.set(visible, forKey: "fileBrowserSidebarVisible")

        // Restore folder on first open if not yet loaded
        if visible, FileTreeStore.shared.rootURL == nil {
            FileTreeStore.shared.restoreFolder()
        }
    }

    func openFolder() {
        FileTreeStore.shared.openFolder()
        if sidebarItem.isCollapsed, FileTreeStore.shared.rootURL != nil {
            toggleSidebar()
        }
    }

    var isSidebarVisible: Bool {
        !sidebarItem.isCollapsed
    }

    func toggleOutline() {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            inspectorItem.animator().isCollapsed.toggle()
        }
        UserDefaults.standard.set(!inspectorItem.isCollapsed, forKey: "outlineVisible")
    }

    var isOutlineVisible: Bool {
        !inspectorItem.isCollapsed
    }
}
