import AppKit

/// The toolbar of a viewer window. Its items use the commands of the menus with a nil target, so
/// they act on the key window and are enabled by the same rules.
final class ViewerToolbar: NSObject, NSToolbarDelegate {
    let toolbar = NSToolbar(identifier: "Viewer")

    override init() {
        super.init()
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = true
    }

    // The choices that items show. Setting an image redraws the item, so do it on changes only.
    private var style = DisplayMode.ballStick
    private var isOrthographic = false
    private var measuring = MeasurementMode.none

    func update(style: DisplayMode, isOrthographic: Bool, measuring: MeasurementMode) {
        guard (style, isOrthographic, measuring) != (self.style, self.isOrthographic, self.measuring) else { return }
        self.style = style
        self.isOrthographic = isOrthographic
        self.measuring = measuring
        toolbar.items.forEach(showChoice)
    }

    private func showChoice(on item: NSToolbarItem) {
        switch item.itemIdentifier {
        case .displayStyle: item.image = Self.symbol(style.symbolName, item.label)
        case .measure: item.image = Self.symbol(measuring.symbolName, item.label)
        case .projection: (item as? NSToolbarItemGroup)?.selectedIndex = isOrthographic ? 1 : 0
        default: break
        }
    }

    private static func symbol(_ name: String, _ description: String) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: description)
    }

    // MARK: - NSToolbarDelegate

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, .open, .flexibleSpace,
         .displayStyle, .direction, .projection, .resetView, .space, .measure, .show, .space,
         .exportImage, .commands]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar) + [.saveState, .copyImage, .printView, .atomTable]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = makeItem(identifier)
        if let item { showChoice(on: item) }
        return item
    }

    private func makeItem(_ identifier: NSToolbarItem.Identifier) -> NSToolbarItem? {
        switch identifier {
        case .open:
            return button(identifier, "Open", "folder", "Open a file", #selector(App.openDocument(_:)))
        case .displayStyle:
            return menu(identifier, "Style", style.symbolName, "How atoms and bonds are drawn",
                        CommandMenus.styles())
        case .direction:
            return menu(identifier, "Direction", "move.3d", "Look along a crystal direction",
                        CommandMenus.directions())
        case .projection:
            return projectionItem(identifier)
        case .resetView:
            return button(identifier, "Reset View", "arrow.counterclockwise", "Show the whole structure again",
                          #selector(MainWindowController.resetViewCommand(_:)))
        case .measure:
            return menu(identifier, "Measure", measuring.symbolName, "Measure distances and angles",
                        CommandMenus.measurements())
        case .show:
            return menu(identifier, "Show", "eye", "Show or hide the cell, axes, labels and scale",
                        CommandMenus.visibility())
        case .exportImage:
            return button(identifier, "Export", "square.and.arrow.up", "Export an image",
                          #selector(MainWindowController.exportImageCommand(_:)))
        case .commands:
            return button(identifier, "Commands", "command", "Find any command by name",
                          #selector(App.showCommandPalette(_:)))
        case .saveState:
            return button(identifier, "Save State", "square.and.arrow.down", "Save the view and its settings",
                          #selector(MainWindowController.saveCommand(_:)))
        case .copyImage:
            return button(identifier, "Copy Image", "doc.on.doc", "Copy the view as an image",
                          #selector(MainWindowController.copyImageCommand(_:)))
        case .printView:
            return button(identifier, "Print", "printer", "Print the view",
                          #selector(MainWindowController.printDocument(_:)))
        case .atomTable:
            return button(identifier, "Atom Table", "tablecells", "List all atoms in a table",
                          #selector(MainWindowController.showAtomTableCommand(_:)))
        default:
            return nil
        }
    }

    // MARK: - Items

    private func button(_ identifier: NSToolbarItem.Identifier, _ label: String, _ symbol: String,
                        _ help: String, _ action: Selector) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: identifier)
        describe(item, label, help)
        item.image = Self.symbol(symbol, label)
        item.isBordered = true
        item.action = action
        return item
    }

    private func menu(_ identifier: NSToolbarItem.Identifier, _ label: String, _ symbol: String,
                      _ help: String, _ items: [NSMenuItem]) -> NSToolbarItem {
        let item = NSMenuToolbarItem(itemIdentifier: identifier)
        describe(item, label, help)
        item.image = Self.symbol(symbol, label)
        item.isBordered = true
        item.menu.title = label
        items.forEach(item.menu.addItem)
        return item
    }

    private func projectionItem(_ identifier: NSToolbarItem.Identifier) -> NSToolbarItem {
        let labels = ["Perspective", "Orthographic"]
        let images = zip(["perspective", "cube"], labels).compactMap { Self.symbol($0, $1) }
        let group = NSToolbarItemGroup(itemIdentifier: identifier, images: images, selectionMode: .selectOne,
                                       labels: labels, target: nil,
                                       action: #selector(MainWindowController.setProjectionCommand(_:)))
        describe(group, "Projection", "Perspective or orthographic projection")
        return group
    }

    private func describe(_ item: NSToolbarItem, _ label: String, _ help: String) {
        item.label = label
        item.paletteLabel = label
        item.toolTip = help
    }
}

private extension NSToolbarItem.Identifier {
    static let open = NSToolbarItem.Identifier("open")
    static let displayStyle = NSToolbarItem.Identifier("displayStyle")
    static let direction = NSToolbarItem.Identifier("direction")
    static let projection = NSToolbarItem.Identifier("projection")
    static let resetView = NSToolbarItem.Identifier("resetView")
    static let measure = NSToolbarItem.Identifier("measure")
    static let show = NSToolbarItem.Identifier("show")
    static let exportImage = NSToolbarItem.Identifier("exportImage")
    static let commands = NSToolbarItem.Identifier("commands")
    static let saveState = NSToolbarItem.Identifier("saveState")
    static let copyImage = NSToolbarItem.Identifier("copyImage")
    static let printView = NSToolbarItem.Identifier("printView")
    static let atomTable = NSToolbarItem.Identifier("atomTable")
}
