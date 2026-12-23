import AppKit

/// Menu items for the viewer commands, shared by the menu bar and the toolbar.
///
/// The items have no target: a command goes to the viewer in the key window, and that viewer
/// also decides whether the item is enabled and checked.
enum CommandMenus {
    static func styles() -> [NSMenuItem] {
        DisplayMode.allCases.enumerated().map { index, mode in
            let item = self.item(mode.label, #selector(MainWindowController.setDisplayModeCommand(_:)),
                                 key: "\(index + 1)", tag: index)
            item.image = NSImage(systemSymbolName: mode.symbolName, accessibilityDescription: nil)
            return item
        }
    }

    static func directions() -> [NSMenuItem] {
        StandardCrystalView.allCases.enumerated().map { index, view in
            item("Along \(view.label)", #selector(MainWindowController.alignViewCommand(_:)), tag: index)
        }
    }

    static func measurements() -> [NSMenuItem] {
        MainWindowController.measurementModes.enumerated().map { index, mode in
            let item = self.item(mode.commandTitle, #selector(MainWindowController.setMeasurementModeCommand(_:)),
                                 key: "\(index + 1)", [.command, .control], tag: index)
            item.image = NSImage(systemSymbolName: mode.symbolName, accessibilityDescription: nil)
            return item
        }
    }

    static func visibility() -> [NSMenuItem] {
        [item("Structure", #selector(MainWindowController.toggleStructureCommand(_:))),
         item("Unit Cell", #selector(MainWindowController.toggleCellFrameCommand(_:))),
         item("Axes", #selector(MainWindowController.toggleAxesCommand(_:))),
         item("Element Labels", #selector(MainWindowController.toggleElementLabelsCommand(_:)), key: "l"),
         item("Bond Lengths", #selector(MainWindowController.toggleBondDistancesCommand(_:))),
         item("Scale Bar", #selector(MainWindowController.toggleScaleIndicatorCommand(_:))),
         item("Brillouin Zone", #selector(MainWindowController.toggleBrillouinZoneCommand(_:))),
         item("Forces", #selector(MainWindowController.toggleForcesCommand(_:)))]
    }

    static func inspectorTabs() -> [NSMenuItem] {
        InspectorTab.allCases.enumerated().map { index, tab in
            let item = self.item(tab.title, #selector(MainWindowController.showInspectorTabCommand(_:)),
                                 key: "\(index + 1)", [.command, .option], tag: tab.rawValue)
            item.image = NSImage(systemSymbolName: tab.symbolName, accessibilityDescription: nil)
            return item
        }
    }

    static func item(_ title: String, _ action: Selector?, key: String = "",
                     _ modifiers: NSEvent.ModifierFlags = .command, tag: Int = 0) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.tag = tag
        return item
    }
}

extension DisplayMode {
    var symbolName: String {
        switch self {
        case .ballStick: return "point.3.filled.connected.trianglepath.dotted"
        case .spaceFill: return "circle.hexagongrid.fill"
        case .wireFrame: return "point.3.connected.trianglepath.dotted"
        case .polyhedral: return "pyramid"
        case .line2D: return "line.diagonal"
        case .point2D: return "circle.grid.3x3.fill"
        case .ballStick2D: return "circle.grid.2x1"
        }
    }
}

extension MeasurementMode {
    var commandTitle: String {
        switch self {
        case .none: return "Select Atoms"
        case .distance: return "Measure Distance"
        case .angle: return "Measure Angle"
        case .dihedral: return "Measure Dihedral Angle"
        }
    }

    var symbolName: String {
        switch self {
        case .none: return "cursorarrow"
        case .distance: return "ruler"
        case .angle: return "angle"
        case .dihedral: return "point.topleft.down.to.point.bottomright.curvepath"
        }
    }
}
