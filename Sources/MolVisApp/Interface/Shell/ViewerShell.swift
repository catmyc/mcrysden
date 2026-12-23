import AppKit

/// The content of a viewer window: the sidebar on the left, the stage with the viewport on the right.
final class ViewerShell: NSSplitViewController {
    private static let standardSidebarWidth: CGFloat = 280

    let stage: ViewerStage
    let model = ShellModel()
    private let sidebarItem: NSSplitViewItem

    init(sidebar: NSView, viewport: NSView) {
        let sidebarController = NSViewController()
        sidebarController.view = sidebar
        sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebarController)
        sidebarItem.minimumThickness = 240
        sidebarItem.maximumThickness = 420
        stage = ViewerStage(viewport: viewport)
        super.init(nibName: nil, bundle: nil)
        let stageItem = NSSplitViewItem(viewController: stage)
        stageItem.minimumThickness = 400
        addSplitViewItem(sidebarItem)
        addSplitViewItem(stageItem)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("ViewerShell is built in code") }

    override func viewDidLoad() {
        super.viewDidLoad()
        splitView.dividerStyle = .thin
    }

    /// Lays out the panes once the window has its size.
    func settle() {
        view.layoutSubtreeIfNeeded()
        splitView.setPosition(Self.standardSidebarWidth, ofDividerAt: 0)
        view.layoutSubtreeIfNeeded()
    }

    /// Restores the width the user chose, and remembers it from now on. Windows that are never
    /// shown leave the stored width alone.
    func rememberSidebarWidth() { splitView.autosaveName = "ViewerSidebar" }

    var isSidebarHidden: Bool { sidebarItem.isCollapsed }

    func showSidebar() {
        guard sidebarItem.isCollapsed else { return }
        toggleSidebar(nil)
    }
}
