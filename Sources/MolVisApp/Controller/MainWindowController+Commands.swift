import AppKit

/// User-facing commands shared by the menu bar, the toolbar and the command
/// palette. Items use a nil target: a window's delegate is part of the responder
/// chain, so each command reaches the viewer in the key window.
///
/// Commands write to `state`, never to `scene`: `state` is the source of truth
/// and a command that changed only the scene would be undone by the next sync.
extension MainWindowController: NSMenuItemValidation, NSToolbarItemValidation {
    // MARK: View

    @objc func resetViewCommand(_ sender: Any?) { resetView() }

    /// `tag` is an index into `StandardCrystalView.allCases`.
    @objc func alignViewCommand(_ sender: Any?) {
        guard let tag = Self.tag(of: sender),
              StandardCrystalView.allCases.indices.contains(tag) else { return }
        alignToStandardCrystalView(StandardCrystalView.allCases[tag])
    }

    /// `tag` is an index into `DisplayMode.allCases`.
    @objc func setDisplayModeCommand(_ sender: Any?) {
        guard let tag = Self.tag(of: sender), DisplayMode.allCases.indices.contains(tag) else { return }
        state.displayMode = DisplayMode.allCases[tag]
    }

    @objc func toggleOrthographicCommand(_ sender: Any?) { state.orthographic.toggle() }

    /// Sent by the two-part toolbar item: perspective is first, orthographic second.
    @objc func setProjectionCommand(_ sender: Any?) {
        guard let group = sender as? NSToolbarItemGroup else { return }
        state.orthographic = group.selectedIndex == 1
    }

    /// The split view handles this itself while something inside it has the focus.
    @objc func toggleSidebar(_ sender: Any?) { shell.toggleSidebar(sender) }

    @objc func toggleElementLabelsCommand(_ sender: Any?) { state.showLabels.toggle() }
    @objc func toggleBondDistancesCommand(_ sender: Any?) { state.showBondDistances.toggle() }
    @objc func toggleCellFrameCommand(_ sender: Any?) { state.showCellFrame.toggle() }
    @objc func toggleAxesCommand(_ sender: Any?) { state.showAxes.toggle() }
    @objc func toggleScaleIndicatorCommand(_ sender: Any?) { state.showScaleIndicator.toggle() }

    /// `tag` is an `InspectorTab` raw value.
    @objc func showInspectorTabCommand(_ sender: Any?) {
        guard let tag = Self.tag(of: sender), let tab = InspectorTab(rawValue: tag) else { return }
        state.inspectorTab = tab
        revealInspector()
    }

    // MARK: Measure

    /// `tag` is an index into `measurementModes`.
    @objc func setMeasurementModeCommand(_ sender: Any?) {
        guard let tag = Self.tag(of: sender), Self.measurementModes.indices.contains(tag) else { return }
        beginMeasurementMode(Self.measurementModes[tag])
    }

    static let measurementModes: [MeasurementMode] = [.none, .distance, .angle, .dihedral]

    @objc func showAtomTableCommand(_ sender: Any?) { showAtomTable() }

    // MARK: Animation

    @objc func togglePlaybackCommand(_ sender: Any?) { state.isPlaying.toggle() }

    @objc func previousFrameCommand(_ sender: Any?) {
        guard state.frameIndex > 0 else { return }
        state.frameIndex -= 1
    }

    @objc func nextFrameCommand(_ sender: Any?) {
        guard state.frameIndex + 1 < state.frameCount else { return }
        state.frameIndex += 1
    }

    // MARK: Validation

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard let action = menuItem.action else { return true }
        if let isOn = isCommandOn(action, tag: menuItem.tag) { menuItem.state = isOn ? .on : .off }
        return isCommandEnabled(action)
    }

    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        guard let action = item.action else { return true }
        return isCommandEnabled(action)
    }

    /// Whether a checkable command is on; nil for commands that are not checkable.
    func isCommandOn(_ action: Selector, tag: Int) -> Bool? {
        switch action {
        case #selector(setDisplayModeCommand(_:)):
            return DisplayMode.allCases.indices.contains(tag) && DisplayMode.allCases[tag] == state.displayMode
        case #selector(setMeasurementModeCommand(_:)):
            return Self.measurementModes.indices.contains(tag) && Self.measurementModes[tag] == state.measurementMode
        case #selector(showInspectorTabCommand(_:)): return state.inspectorTab.rawValue == tag
        case #selector(toggleOrthographicCommand(_:)): return state.orthographic
        case #selector(toggleElementLabelsCommand(_:)): return state.showLabels
        case #selector(toggleBondDistancesCommand(_:)): return state.showBondDistances
        case #selector(toggleCellFrameCommand(_:)): return state.showCellFrame
        case #selector(toggleAxesCommand(_:)): return state.showAxes
        case #selector(toggleScaleIndicatorCommand(_:)): return state.showScaleIndicator
        default: return nil
        }
    }

    func isCommandEnabled(_ action: Selector) -> Bool {
        let hasAtoms = !scene.atoms.isEmpty
        switch action {
        case #selector(alignViewCommand(_:)): return state.standardCrystalViewAvailable
        case #selector(toggleCellFrameCommand(_:)): return scene.cell != nil
        case #selector(toggleElementLabelsCommand(_:)), #selector(toggleBondDistancesCommand(_:)),
             #selector(setDisplayModeCommand(_:)), #selector(setMeasurementModeCommand(_:)),
             #selector(showAtomTableCommand(_:)):
            return hasAtoms
        case #selector(togglePlaybackCommand(_:)): return state.frameCount > 1
        case #selector(previousFrameCommand(_:)): return state.frameCount > 1 && state.frameIndex > 0
        case #selector(nextFrameCommand(_:)): return state.frameIndex + 1 < state.frameCount
        default: return true
        }
    }

    private static func tag(of sender: Any?) -> Int? {
        switch sender {
        case let item as NSMenuItem: return item.tag
        case let item as NSToolbarItem: return item.tag
        case let control as NSControl: return control.tag
        default: return nil
        }
    }
}
