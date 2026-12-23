import AppKit

/// The commands of a viewer, shared by the menu bar, the toolbar and the command palette. Items
/// use a nil target: a window's delegate is part of the responder chain, so each command reaches
/// the viewer in the key window, which also says whether it is available.
///
/// Commands write to `state`, never to `scene`: `state` is the source of truth and a command that
/// changed only the scene would be undone by the next sync.
extension MainWindowController: NSMenuItemValidation, NSToolbarItemValidation {
    // MARK: File

    /// Writes the open state or project again. Any other document gets a state of its own.
    @objc func saveCommand(_ sender: Any?) {
        if let documentURL, let savedFormat { save(savedFormat, to: documentURL) } else { askAndSave(as: .state) }
    }

    @objc func saveStateAsCommand(_ sender: Any?) { askAndSave(as: .state) }
    @objc func saveProjectCommand(_ sender: Any?) { askAndSave(as: .project) }
    @objc func revertCommand(_ sender: Any?) { revertToSource() }

    @MainActor
    @objc func exportImageCommand(_ sender: Any?) { askAndExportImage() }

    @objc func exportStructureCommand(_ sender: Any?) { askAndExportStructure() }

    // MARK: Edit

    /// Copies the values of the selected atoms, unless a text has the focus and copies itself.
    @objc func copy(_ sender: Any?) { copySelection() }

    /// Removes the selected atoms, unless a text has the focus. Undo brings them back.
    @objc func delete(_ sender: Any?) {
        if !removeSelectedAtoms() { shell.model.show(.refusal(state.structureEditStatusText)) }
    }

    @MainActor
    @objc func copyImageCommand(_ sender: Any?) { copyImage() }

    @objc func clearSelectionCommand(_ sender: Any?) { clearSelection() }

    // MARK: View

    @objc func resetViewCommand(_ sender: Any?) { resetView() }
    @objc func zoomInCommand(_ sender: Any?) { canvas.applyZoom(factor: 0.8) }
    @objc func zoomOutCommand(_ sender: Any?) { canvas.applyZoom(factor: 1.25) }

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

    @objc func toggleStructureCommand(_ sender: Any?) { state.showStructure.toggle() }
    @objc func toggleElementLabelsCommand(_ sender: Any?) { state.showLabels.toggle() }
    @objc func toggleBondDistancesCommand(_ sender: Any?) { state.showBondDistances.toggle() }
    @objc func toggleCellFrameCommand(_ sender: Any?) { state.showCellFrame.toggle() }
    @objc func toggleAxesCommand(_ sender: Any?) { state.showAxes.toggle() }
    @objc func toggleScaleIndicatorCommand(_ sender: Any?) { state.showScaleIndicator.toggle() }
    @objc func toggleBrillouinZoneCommand(_ sender: Any?) { state.showBrillouinZone.toggle() }
    @objc func toggleForcesCommand(_ sender: Any?) { state.showForces.toggle() }

    /// The split view handles this itself while something inside it has the focus.
    @objc func toggleSidebar(_ sender: Any?) { shell.toggleSidebar(sender) }

    /// `tag` is an `InspectorTab` raw value.
    @objc func showInspectorTabCommand(_ sender: Any?) {
        guard let tag = Self.tag(of: sender), let tab = InspectorTab(rawValue: tag) else { return }
        state.inspectorTab = tab
        revealInspector()
    }

    // MARK: Animation

    @objc func togglePlaybackCommand(_ sender: Any?) { state.isPlaying.toggle() }
    @objc func toggleRepeatCommand(_ sender: Any?) { state.loopPlayback.toggle() }
    @objc func firstFrameCommand(_ sender: Any?) { seekToFrame(0) }
    @objc func previousFrameCommand(_ sender: Any?) { seekToFrame(state.frameIndex - 1) }
    @objc func nextFrameCommand(_ sender: Any?) { seekToFrame(state.frameIndex + 1) }
    @objc func lastFrameCommand(_ sender: Any?) { seekToFrame(state.frameCount - 1) }

    // MARK: Analysis

    /// `tag` is an index into `measurementModes`.
    @objc func setMeasurementModeCommand(_ sender: Any?) {
        guard let tag = Self.tag(of: sender), Self.measurementModes.indices.contains(tag) else { return }
        beginMeasurementMode(Self.measurementModes[tag])
    }

    static let measurementModes: [MeasurementMode] = [.none, .distance, .angle, .dihedral]

    @objc func showAtomTableCommand(_ sender: Any?) { showAtomTable() }
    @objc func showNeighborTableCommand(_ sender: Any?) { showNeighborTable() }
    @objc func showPolyhedronTableCommand(_ sender: Any?) { showPolyhedronTable() }
    @objc func compareStructuresCommand(_ sender: Any?) { chooseComparisonReference() }
    @objc func showPowderPatternCommand(_ sender: Any?) { showPowderXRD() }
    @objc func showFramePlotsCommand(_ sender: Any?) { showFramePlots() }

    // MARK: Validation

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard let action = menuItem.action else { return true }
        if let isOn = isCommandOn(action, tag: menuItem.tag) { menuItem.state = isOn ? .on : .off }
        switch action {
        case #selector(saveCommand(_:)): menuItem.title = savedFormat == .project ? "Save Project" : "Save State"
        case #selector(toggleSidebar(_:)): menuItem.title = shell.isSidebarHidden ? "Show Sidebar" : "Hide Sidebar"
        case #selector(togglePlaybackCommand(_:)): menuItem.title = state.isPlaying ? "Pause" : "Play"
        default: break
        }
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
        case #selector(showInspectorTabCommand(_:)):
            return state.inspectorTab.rawValue == tag && !shell.isSidebarHidden
        case #selector(toggleOrthographicCommand(_:)): return state.orthographic
        case #selector(toggleStructureCommand(_:)): return state.showStructure
        case #selector(toggleElementLabelsCommand(_:)): return state.showLabels
        case #selector(toggleBondDistancesCommand(_:)): return state.showBondDistances
        case #selector(toggleCellFrameCommand(_:)): return state.showCellFrame
        case #selector(toggleAxesCommand(_:)): return state.showAxes
        case #selector(toggleScaleIndicatorCommand(_:)): return state.showScaleIndicator
        case #selector(toggleBrillouinZoneCommand(_:)): return state.showBrillouinZone
        case #selector(toggleForcesCommand(_:)): return state.showForces
        case #selector(toggleRepeatCommand(_:)): return state.loopPlayback
        default: return nil
        }
    }

    func isCommandEnabled(_ action: Selector) -> Bool {
        // An open panel or a message on the window has to be answered first.
        guard window.attachedSheet == nil else { return false }
        let hasAtoms = !scene.atoms.isEmpty
        switch action {
        case #selector(saveCommand(_:)): return sourceURL != nil || savedFormat == .project
        case #selector(saveStateAsCommand(_:)): return sourceURL != nil
        case #selector(revertCommand(_:)): return documentURL != nil
        case #selector(saveProjectCommand(_:)), #selector(exportImageCommand(_:)), #selector(copyImageCommand(_:)),
             #selector(printDocument(_:)), #selector(saveXcrysdenScript(_:)):
            return hasDocument
        case #selector(copy(_:)): return !scene.selectedAtoms.isEmpty
        case #selector(delete(_:)): return !scene.selectedAtoms.isEmpty && state.structureEditingAvailable
        case #selector(clearSelectionCommand(_:)):
            return !scene.selectedAtoms.isEmpty || state.measurementMode != .none
        case #selector(resetViewCommand(_:)), #selector(zoomInCommand(_:)), #selector(zoomOutCommand(_:)),
             #selector(toggleOrthographicCommand(_:)), #selector(setProjectionCommand(_:)):
            return hasDocument && !canvas.isHidden
        case #selector(alignViewCommand(_:)): return state.standardCrystalViewAvailable
        case #selector(toggleCellFrameCommand(_:)): return scene.cell != nil
        case #selector(toggleBrillouinZoneCommand(_:)): return scene.isCrystal
        case #selector(toggleForcesCommand(_:)): return scene.forceSet != nil
        case #selector(exportStructureCommand(_:)), #selector(toggleStructureCommand(_:)),
             #selector(toggleElementLabelsCommand(_:)), #selector(toggleBondDistancesCommand(_:)),
             #selector(setDisplayModeCommand(_:)), #selector(setMeasurementModeCommand(_:)),
             #selector(showAtomTableCommand(_:)), #selector(compareStructuresCommand(_:)):
            return hasAtoms
        case #selector(showNeighborTableCommand(_:)), #selector(showPolyhedronTableCommand(_:)):
            return state.coordinationAnalysisAvailable
        case #selector(showPowderPatternCommand(_:)): return scene.isCrystal
        case #selector(showFramePlotsCommand(_:)): return !state.frameMetrics.isEmpty
        case #selector(togglePlaybackCommand(_:)), #selector(toggleRepeatCommand(_:)): return state.frameCount > 1
        case #selector(firstFrameCommand(_:)), #selector(previousFrameCommand(_:)):
            return state.frameCount > 1 && state.frameIndex > 0
        case #selector(nextFrameCommand(_:)), #selector(lastFrameCommand(_:)):
            return state.frameIndex + 1 < state.frameCount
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
