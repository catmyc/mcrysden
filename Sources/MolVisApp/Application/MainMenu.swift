import AppKit

/// Builds the menu bar.
///
/// No item has a target. Commands of a viewer reach the viewer in the key window, and commands of
/// the app reach its delegate at the end of the responder chain. Whoever carries out a command
/// also decides whether its item is enabled and checked.
enum MainMenu {
    private typealias Viewer = MainWindowController

    static func make(recentFiles: NSMenuDelegate) -> NSMenu {
        let bar = NSMenu()
        for menu in [application, file(recentFiles: recentFiles), edit, view, analysis, window, help] {
            let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
            item.submenu = menu
            bar.addItem(item)
        }
        return bar
    }

    /// Shows the menu bar, and tells AppKit which menus it completes itself.
    static func install(_ bar: NSMenu) {
        NSApp.servicesMenu = bar.items.first?.submenu?.item(withTitle: "Services")?.submenu
        NSApp.windowsMenu = bar.item(withTitle: "Window")?.submenu
        NSApp.helpMenu = bar.item(withTitle: "Help")?.submenu
        NSApp.mainMenu = bar
    }

    // MARK: - Menus

    private static var application: NSMenu {
        menu("mcrysden", [
            [item("About mcrysden", #selector(App.showAbout(_:)))],
            [submenu("Services", [])],
            [item("Hide mcrysden", #selector(NSApplication.hide(_:)), key: "h"),
             item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), key: "h", [.command, .option]),
             item("Show All", #selector(NSApplication.unhideAllApplications(_:)))],
            [item("Quit mcrysden", #selector(NSApplication.terminate(_:)), key: "q")]
        ])
    }

    private static func file(recentFiles: NSMenuDelegate) -> NSMenu {
        let recent = submenu("Open Recent", [])
        recent.submenu?.delegate = recentFiles
        return menu("File", [
            [item("New Window", #selector(App.newDocument(_:)), key: "n"),
             item("Open…", #selector(App.openDocument(_:)), key: "o"),
             recent],
            [item("Close", #selector(NSWindow.performClose(_:)), key: "w"),
             item("Save State", #selector(Viewer.saveCommand(_:)), key: "s"),
             item("Save State As…", #selector(Viewer.saveStateAsCommand(_:)), key: "s", [.command, .shift]),
             item("Save Project As…", #selector(Viewer.saveProjectCommand(_:))),
             item("Revert to Saved", #selector(Viewer.revertCommand(_:)))],
            [item("Export Image…", #selector(Viewer.exportImageCommand(_:)), key: "e"),
             item("Export Structure…", #selector(Viewer.exportStructureCommand(_:)), key: "e", [.command, .shift]),
             item("Save XCrySDen Script…", #selector(Viewer.saveXcrysdenScript(_:)))],
            [item("Page Setup…", #selector(NSApplication.runPageLayout(_:))),
             item("Print…", #selector(Viewer.printDocument(_:)), key: "p")]
        ])
    }

    private static var edit: NSMenu {
        // The window handles these two with its undo manager. No header declares them.
        let undo = NSSelectorFromString("undo:")
        let redo = NSSelectorFromString("redo:")
        return menu("Edit", [
            [item("Undo", undo, key: "z"),
             item("Redo", redo, key: "z", [.command, .shift])],
            [item("Cut", #selector(NSText.cut(_:)), key: "x"),
             item("Copy", #selector(NSText.copy(_:)), key: "c"),
             item("Paste", #selector(NSText.paste(_:)), key: "v"),
             item("Delete", #selector(NSText.delete(_:))),
             item("Select All", #selector(NSText.selectAll(_:)), key: "a")],
            [item("Copy Image of View", #selector(Viewer.copyImageCommand(_:)), key: "c", [.command, .shift]),
             item("Clear Selection", #selector(Viewer.clearSelectionCommand(_:)), key: "d", [.command, .shift])]
        ])
    }

    private static var view: NSMenu {
        let zoomIn = #selector(Viewer.zoomInCommand(_:))
        return menu("View", [
            [submenu("Style", [CommandMenus.styles()]),
             submenu("Direction", [CommandMenus.directions()]),
             submenu("Show", [CommandMenus.visibility()]),
             item("Orthographic Projection", #selector(Viewer.toggleOrthographicCommand(_:)), key: "o", [.command, .option])],
            [item("Reset View", #selector(Viewer.resetViewCommand(_:)), key: "0"),
             item("Zoom In", zoomIn, key: "+"),
             withoutShift(item("Zoom In", zoomIn, key: "=")),
             item("Zoom Out", #selector(Viewer.zoomOutCommand(_:)), key: "-")],
            [submenu("Animation", animation)],
            [submenu("Inspector", [CommandMenus.inspectorTabs()]),
             item("Show Sidebar", #selector(NSSplitViewController.toggleSidebar(_:)), key: "s", [.command, .control]),
             item("Show Toolbar", #selector(NSWindow.toggleToolbarShown(_:)), key: "t", [.command, .option]),
             item("Customize Toolbar…", #selector(NSWindow.runToolbarCustomizationPalette(_:)))],
            [item("Command Palette…", #selector(App.showCommandPalette(_:)), key: "p", [.command, .shift]),
             item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), key: "f", [.command, .control])]
        ])
    }

    private static var animation: [[NSMenuItem]] {
        [[item("Play", #selector(Viewer.togglePlaybackCommand(_:)), key: "\r"),
          item("Repeat", #selector(Viewer.toggleRepeatCommand(_:)))],
         [item("First Frame", #selector(Viewer.firstFrameCommand(_:))),
          item("Previous Frame", #selector(Viewer.previousFrameCommand(_:)), key: "["),
          item("Next Frame", #selector(Viewer.nextFrameCommand(_:)), key: "]"),
          item("Last Frame", #selector(Viewer.lastFrameCommand(_:)))]]
    }

    private static var analysis: NSMenu {
        menu("Analysis", [
            CommandMenus.measurements(),
            [item("Atom Table", #selector(Viewer.showAtomTableCommand(_:)), key: "t", [.command, .shift]),
             item("Neighbor Table", #selector(Viewer.showNeighborTableCommand(_:))),
             item("Polyhedron Table", #selector(Viewer.showPolyhedronTableCommand(_:)))],
            [item("Compare with a File…", #selector(Viewer.compareStructuresCommand(_:))),
             item("Powder Diffraction Pattern", #selector(Viewer.showPowderPatternCommand(_:))),
             item("Frame Plots", #selector(Viewer.showFramePlotsCommand(_:)))]
        ])
    }

    /// AppKit adds the open windows here, and its commands to arrange them.
    private static var window: NSMenu {
        menu("Window", [
            [item("Minimize", #selector(NSWindow.performMiniaturize(_:)), key: "m"),
             item("Zoom", #selector(NSWindow.performZoom(_:)))],
            [item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:)))]
        ])
    }

    private static var help: NSMenu {
        let topics = HelpTopic.allCases.map { topic in
            item(topic.title, #selector(App.showHelpTopic(_:)), key: topic == .controls ? "?" : "", tag: topic.rawValue)
        }
        // Only a copy that is run from its source folder has the file.
        let readMe: [[NSMenuItem]] = App.readMe == nil ? [] : [[item("Read Me", #selector(App.openReadMe(_:)))]]
        return menu("Help", [topics] + readMe)
    }

    // MARK: - Building blocks

    private static func menu(_ title: String, _ groups: [[NSMenuItem]]) -> NSMenu {
        let menu = NSMenu(title: title)
        for (index, group) in groups.enumerated() {
            if index > 0 { menu.addItem(.separator()) }
            group.forEach(menu.addItem)
        }
        return menu
    }

    private static func submenu(_ title: String, _ groups: [[NSMenuItem]]) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = menu(title, groups)
        return item
    }

    private static func item(_ title: String, _ action: Selector?, key: String = "",
                             _ modifiers: NSEvent.ModifierFlags = .command, tag: Int = 0) -> NSMenuItem {
        CommandMenus.item(title, action, key: key, modifiers, tag: tag)
    }

    /// A second shortcut for the item before it: "+" needs Shift on many keyboards, "=" does not.
    private static func withoutShift(_ item: NSMenuItem) -> NSMenuItem {
        item.isHidden = true
        item.allowsKeyEquivalentWhenHidden = true
        return item
    }
}
