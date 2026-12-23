/// Atom picking and distance/angle/dihedral measurement.
extension MainWindowController {
    /// Picks an atom, or drops it if it is picked. With enough atoms for the measuring mode the
    /// result appears, and it stays until the user clears it.
    func toggleSelection(_ index: Int) {
        guard scene.measurementResult == nil, scene.atoms.indices.contains(index) else { return }
        // Changed in a copy and installed once, because each assignment goes to both renderers.
        var next = scene
        if let position = next.selectedAtoms.firstIndex(of: index) {
            next.selectedAtoms.remove(at: position)
        } else {
            let mode = next.measurementMode
            if next.selectedAtoms.count >= mode.selectionCap { next.selectedAtoms = [] }
            next.selectedAtoms.append(index)
            // nil as long as atoms are missing.
            next.measurementResult = Scene.computeMeasurement(
                mode: mode, atoms: next.atoms, selected: next.selectedAtoms,
                cell: next.cell, periodicDim: next.periodicDim)
        }
        scene = next
        setNeedsRender()
    }

    /// Starts a measuring mode without picks; `.none` returns to free selection. The mode goes
    /// through `state`, or the next sync would set it back.
    func beginMeasurementMode(_ mode: MeasurementMode) {
        var next = scene
        next.measurementResult = nil
        next.selectedAtoms = []
        scene = next
        state.measurementMode = mode
        setNeedsRender()
    }
}
