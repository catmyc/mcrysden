import AppKit
import MetalKit
import simd
import SwiftUI
import UniformTypeIdentifiers

/// Auxiliary atom, neighbour and polyhedron tables.
extension MainWindowController {
    /// Lazily create (once) and show the auxiliary atom-table panel. Repeated
    /// calls reuse the same window identity. The panel is non-modal and released
    /// only on app termination (`isReleasedWhenClosed = false`).
    func showAtomTable() {
        if atomTableWindow == nil {
            let win = NSWindow(contentRect: atomTable.frame,
                                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                backing: .buffered, defer: false)
            win.title = "Atom Table"
            win.isReleasedWhenClosed = false
            win.contentView = atomTable
            atomTableWindow = win
        }
        // A hidden table intentionally stays stale. Catch it up immediately before
        // presenting it again, while preserving the existing window and search text.
        updateAtomTable()
        atomTableWindow?.makeKeyAndOrderFront(nil)
    }

    /// Push the current scene's atoms/cell/selection into the table. O(atom-count)
    /// due to fractional-coordinate computation, so only call on structure changes
    /// (load/frame/supercell/slab), never on every render. Preserves search text.
    func refreshAtomTable() {
        guard let window = atomTableWindow, window.isVisible else { return }
        updateAtomTable()
    }

    func updateAtomTable() {
        coordinationFullTableRefreshCount += 1
        syncAtomTableEditingState()
        atomTable.update(atoms: scene.atoms, cell: scene.cell, selectedAtoms: scene.selectedAtoms,
                         coordinationNumbers: installedCoordinationNumbers.isEmpty
                            ? nil : installedCoordinationNumbers)
        lastSyncedSelection = scene.selectedAtoms
    }

    /// Lazily create (once) and show the auxiliary neighbor-table panel.
    func showNeighborTable() {
        if neighborTableWindow == nil {
            let win = NSWindow(contentRect: neighborTable.frame,
                                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                backing: .buffered, defer: false)
            win.title = "Neighbor Table"
            win.isReleasedWhenClosed = false
            win.contentView = neighborTable
            neighborTableWindow = win
        }
        neighborTableWindow?.makeKeyAndOrderFront(nil)
        updateNeighborTable()
    }

    /// Lists the neighbors of the displayed atoms, or none while they are not known. Visits every
    /// neighbor, so call it only when the analysis changes.
    func updateNeighborTable() {
        guard let window = neighborTableWindow, window.isVisible else { return }
        neighborTable.update(analysis: coordinationAnalysis ?? CoordinationAnalysis(neighborsByAtom: []),
                             atoms: scene.atoms)
    }

    /// Lazily create (once) and show the auxiliary polyhedron-metrics panel.
    func showPolyhedronTable() {
        if polyhedronTableWindow == nil {
            let win = NSWindow(contentRect: polyhedronTable.frame,
                                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                backing: .buffered, defer: false)
            win.title = "Polyhedron Metrics"
            win.isReleasedWhenClosed = false
            win.contentView = polyhedronTable
            polyhedronTableWindow = win
        }
        polyhedronTableWindow?.makeKeyAndOrderFront(nil)
        updatePolyhedronTable()
    }

    /// Push the current polyhedron metrics into the panel. Safe to call when
    /// the panel is hidden or the analysis is absent (both are no-ops).
    func updatePolyhedronTable() {
        guard let window = polyhedronTableWindow, window.isVisible else { return }
        polyhedronTable.update(atoms: scene.atoms, metrics: polyhedronMetrics)
    }

    /// Synchronize the table's row selection to match `scene.selectedAtoms`, but
    /// only when it actually changed — avoids redundant work and callback recursion.
    /// Stale indices (not in the current filter) are ignored by the table view.
    func syncAtomTableSelection() {
        guard let window = atomTableWindow, window.isVisible else { return }
        if scene.selectedAtoms != lastSyncedSelection {
            atomTable.setSelectedAtomIndices(scene.selectedAtoms)
            lastSyncedSelection = scene.selectedAtoms
        }
    }
}
