import AppKit
import SwiftUI
import UniformTypeIdentifiers
import simd

/// Menu bar construction and menu validation.
extension App {
    // MARK: - Menu bar

    func buildMenu() -> NSMenu {
        let main = NSMenu()
        // macOS reserves the first top-level item for the application menu. Keep
        // Quit there so the following item is displayed as an actual File menu.
        let appItem = NSMenuItem(); main.addItem(appItem)
        let appMenu = NSMenu(title: "mcrysden")
        appItem.submenu = appMenu
        appMenu.addItem(withTitle: "Quit mcrysden", action: #selector(NSApp.terminate), keyEquivalent: "q")
        // File
        let fileItem = NSMenuItem(title: "File", action: nil, keyEquivalent: ""); main.addItem(fileItem)
        let file = NSMenu(title: "File")
        file.delegate = self
        fileItem.submenu = file
        let openItem = file.addItem(withTitle: "Open\u{2026}", action: #selector(openDocument), keyEquivalent: "o")
        openItem.target = self
        let recentItem = file.addItem(withTitle: "Open Recent", action: nil, keyEquivalent: "")
        let recentMenu = NSMenu(title: "Open Recent")
        recentItem.submenu = recentMenu
        self.recentItem = recentItem
        let revertItem = file.addItem(withTitle: "Revert To Saved", action: #selector(revertToSaved), keyEquivalent: "")
        revertItem.target = self
        self.revertItem = revertItem
        let saveStateAsItem = file.addItem(withTitle: "Save State As\u{2026}", action: #selector(saveStateAs), keyEquivalent: "S")
        saveStateAsItem.target = self
        let exportItem = file.addItem(withTitle: "Export\u{2026}", action: #selector(exportDocument), keyEquivalent: "e")
        exportItem.target = self
        let exportStructureItem = file.addItem(withTitle: "Export Structure\u{2026}", action: #selector(exportStructureDocument), keyEquivalent: "")
        exportStructureItem.target = self
        let saveScriptItem = file.addItem(withTitle: "Save XCrySDen Script\u{2026}", action: #selector(MainWindowController.saveXcrysdenScript(_:)), keyEquivalent: "")
        saveScriptItem.target = nil
        let exportOptionsItem = file.addItem(withTitle: "Export Options\u{2026}", action: #selector(showExportOptions), keyEquivalent: "")
        exportOptionsItem.target = self
        let newWindowItem = file.addItem(withTitle: "New Window", action: #selector(newDocument), keyEquivalent: "N")
        newWindowItem.keyEquivalentModifierMask = [.command, .shift]
        newWindowItem.target = self
        // File > Print… (Cmd-P) reaches the key window's controller through the
        // responder chain (target nil); MainWindowController.printDocument handles
        // the currently visible layer (Metal scene or graph).
        let printItem = file.addItem(withTitle: "Print\u{2026}", action: #selector(MainWindowController.printDocument(_:)), keyEquivalent: "p")
        printItem.target = nil
        // Edit — must precede View in the standard macOS menu ordering.
        let editItem = NSMenuItem(); main.addItem(editItem)
        let edit = NSMenu(title: "Edit")
        editItem.submenu = edit
        let undoItem = edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redoItem = edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        undoItem.target = nil; redoItem.target = nil
        let sep1 = NSMenuItem.separator(); edit.addItem(sep1)
        let cutItem = edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        let copyItem = edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        let pasteItem = edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        let selectAllItem = edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        cutItem.target = nil; copyItem.target = nil; pasteItem.target = nil; selectAllItem.target = nil
        let sep2 = NSMenuItem.separator(); edit.addItem(sep2)
        let copyViewItem = edit.addItem(withTitle: "Copy Current View", action: #selector(copyCurrentView), keyEquivalent: "C")
        copyViewItem.target = self
        // Command palette
        let paletteItem = edit.addItem(withTitle: "Command Palette", action: #selector(showCommandPalette), keyEquivalent: "P")
        paletteItem.target = self
        // View
        let viewItem = NSMenuItem(); main.addItem(viewItem)
        let view = NSMenu(title: "View")
        viewItem.submenu = view
        let lbl = view.addItem(withTitle: "Toggle Element Labels", action: #selector(toggleLabelsFromMenu), keyEquivalent: "l")
        lbl.target = self
        // Window
        let windowItem = NSMenuItem(); main.addItem(windowItem)
        let windowMenu = NSMenu(title: "Window")
        windowMenu.delegate = self
        windowItem.submenu = windowMenu
        let minimizeItem = windowMenu.addItem(withTitle: "Minimize", action: Selector(("miniaturize:")), keyEquivalent: "m")
        minimizeItem.target = nil   // route to first responder
        let zoomItem = windowMenu.addItem(withTitle: "Zoom", action: Selector(("zoom:")), keyEquivalent: "")
        zoomItem.target = nil
        windowMenu.addItem(NSMenuItem.separator())
        let bringAllItem = windowMenu.addItem(withTitle: "Bring All to Front", action: #selector(NSApp.arrangeInFront(_:)), keyEquivalent: "")
        bringAllItem.target = NSApp
        // Analysis
        let analysisItem = NSMenuItem(); main.addItem(analysisItem)
        let analysis = NSMenu(title: "Analysis")
        analysis.delegate = self
        analysisItem.submenu = analysis
        self.analysisMenu = analysis
        // Build the menu with a stable tag per item (1..4) so we can update
        // the checkmark without matching titles.
        let modeList: [(String, Int)] = [
            ("Selection", 1),
            ("Distance", 2),
            ("Angle", 3),
            ("Dihedral", 4),
        ]
        for (title, tag) in modeList {
            let it = analysis.addItem(withTitle: title, action: #selector(selectAnalysisMode(_:)), keyEquivalent: "")
            it.target = self
            it.tag = tag
        }
        return main
    }

    // MARK: - NSMenuDelegate

    /// Enable/disable Revert and rebuild Open Recent each time the File menu opens.
    /// Also rebuilds the per-window list in the Window menu and refreshes the
    /// Analysis checkmarks so they always reflect the active viewer's mode.
    @MainActor
    func menuWillOpen(_ menu: NSMenu) {
        if menu.title == "Analysis" {
            updateAnalysisCheckmarks()
        }
        if menu.title == "File" {
        revertItem?.isEnabled = (mainWC?.currentSourceURL != nil)
        guard let recentItem else { return }
        let submenu = NSMenu(title: "Open Recent")
        for url in NSDocumentController.shared.recentDocumentURLs {
            let item = submenu.addItem(withTitle: url.lastPathComponent, action: #selector(openRecentFile(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = url
        }
        if !NSDocumentController.shared.recentDocumentURLs.isEmpty {
            submenu.addItem(NSMenuItem.separator())
        }
        let clearItem = submenu.addItem(withTitle: "Clear Menu", action: #selector(clearRecentDocuments(_:)), keyEquivalent: "")
        clearItem.target = self
        recentItem.submenu = submenu
        }
        if menu.title == "Window" {
            // Remove the per-window items (everything after the 4 standard items).
            while menu.items.count > 4 { menu.removeItem(at: menu.items.count - 1) }
            let windows = windowRegistry.controllers.map(\.window)
            if windows.count > 1 { menu.addItem(NSMenuItem.separator()) }
            for w in windows {
                var name = w.title
                if let url = (w.delegate as? MainWindowController)?.currentSourceURL, !url.lastPathComponent.isEmpty {
                    name = url.lastPathComponent
                }
                let item = menu.addItem(withTitle: name, action: #selector(selectWindowFromMenu(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = w
                if w === (windowRegistry.active?.window) { item.state = .on }
            }
        }
    }

    @objc func selectWindowFromMenu(_ sender: NSMenuItem) {
        (sender.representedObject as? NSWindow)?.makeKeyAndOrderFront(nil)
    }

    /// View > Toggle Element Labels
    @objc func toggleLabelsFromMenu(_ sender: Any?) {
        mainWC?.state.showLabels.toggle()      // propagates via onChange -> syncFromState
    }

    /// Mapping from menu tag to measurement mode.
    static func modeFor(tag: Int) -> MeasurementMode {
        switch tag {
        case 2: return .distance
        case 3: return .angle
        case 4: return .dihedral
        default: return .none
        }
    }

    /// Analysis > Selection / Distance / Angle / Dihedral (sender carries tag).
    /// Toggling a measurement mode clears any previous selection and starts a
    /// fresh pick; once the required number of atoms is reached the result is
    /// computed automatically and shown in the bottom panel.
    @objc func selectAnalysisMode(_ sender: NSMenuItem) {
        let mode = Self.modeFor(tag: sender.tag)
        guard let wc = mainWC else { return }
        // Route through `state` — the single source of truth — so the mode
        // survives a later sidebar sync (which otherwise overwrites scene with
        // stale state whenever any sidebar control changes). The state's
        // onChange -> syncFromState propagates the mode into the scene.
        wc.beginMeasurementMode(mode)        // clears selection + sets state
        updateAnalysisCheckmarks()
    }

    /// Reflect the active measurement mode with a checkmark in the Analysis menu.
    /// Clears all checkmarks when there is no active viewer.
    func updateAnalysisCheckmarks() {
        // Read from `state` — the canonical source — so the checkmark reflects
        // the mode the menu just set, without depending on a pending sync.
        guard let analysis = analysisMenu else { return }
        guard let mode = mainWC?.state.measurementMode else {
            for item in analysis.items { item.state = .off }
            return
        }
        let activeTag: Int = { switch mode {
            case .none: return 1; case .distance: return 2; case .angle: return 3; case .dihedral: return 4
        } }()
        for item in analysis.items { item.state = (item.tag == activeTag) ? .on : .off }
    }
}
