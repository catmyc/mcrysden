import AppKit
import MetalKit
import simd
import SwiftUI
import UniformTypeIdentifiers

/// Window layout, visibility of viewport siblings, and the text readouts.
extension MainWindowController {
    func layoutSplit() {
        // Horizontal split: sidebar | viewport. The viewport owns sibling canvas,
        // band, DOS, and color-plane layers so hiding Metal never hides a graph.
        split.isVertical = true
        split.dividerStyle = .thin
        split.addArrangedSubview(sidebar)
        split.addArrangedSubview(viewport)
        window.contentView = split
        // Register the content view for file drags so a structure file dropped
        // onto the viewer is parsed and loaded (NSDraggingDestination below).
        split.registerForDraggedTypes([.fileURL, .string])
        // Set the 1:4 sidebar‑to‑canvas ratio after the split is in the window
        // so the position isn't ignored by an unplaced view.
        split.setPosition(window.frame.width / 5, ofDividerAt: 0)
    }

    /// Called after the displayed document changes: a file was opened, reverted,
    /// edited, or another frame was shown. Refreshes window chrome only, so it
    /// must not write to `state` or `scene`.
    func documentDidChange() {}

    /// Make the sidebar visible if the user has hidden it.
    func revealInspector() {}

    /// Pin the readout window below the main window, spaced far enough down
    // that the title-bar buttons (close/miniaturize/zoom) stay fully accessible.
    /// Called on move/resize so the readout tracks the GUI.
    func positionInfoWindow() {
        let f = window.frame
        // Docked just below the main window: the readout's top edge (accounting
        // for the rounded-corner inset) sits 8 px under the main window's
        // bottom edge.
        infoWindow.setFrame(NSRect(x: f.origin.x, y: f.minY - 180 - 8,
                                   width: f.width, height: 180), display: false)
    }

    /// Show the docked readout (first selection / measurement).
    func showInfoWindow() {
        infoWindow.orderFront(nil)
    }

    /// Build the Forces sidebar readout from scene.forceSet (total force, total
    /// energy, number of iterations, optional stress). Returns a placeholder when
    /// no forceSet is present (the sidebar section is hidden then, so unused).
    func buildForceSummary() -> String {
        guard let fs = scene.forceSet else { return "" }
        var lines: [String] = []
        // totalForce/totalEnergy are optional: a parsed value (even ~0) shows the number; nil shows
        // "—" so the readout never presents an absent measurement as a physical zero (P2 fix).
        if let tf = fs.totalForce {
            lines.append(String(format: "Total force: %.5f eV/Å", tf))
        } else {
            lines.append("Total force: —")
        }
        if let te = fs.totalEnergy {
            lines.append(String(format: "Total energy: %.5f eV", te))
        } else {
            lines.append("Total energy: —")
        }
        lines.append("Iterations: \(fs.nIterations)")
        if let s = fs.stress {
            lines.append(String(format: "Stress (Ry/Bohr³): %.4f %.4f %.4f", s[0].x, s[0].y, s[0].z))
            lines.append(String(format: "                  %.4f %.4f %.4f", s[1].x, s[1].y, s[1].z))
            lines.append(String(format: "                  %.4f %.4f %.4f", s[2].x, s[2].y, s[2].z))
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - NSWindowDelegate

    func windowDidMove(_ notification: Notification) {
        if infoWindow.isVisible { positionInfoWindow() }   // keep docked to the bottom edge
    }

    func windowDidResize(_ notification: Notification) {
        split.setPosition(window.frame.width / 5, ofDividerAt: 0)
        if infoWindow.isVisible { positionInfoWindow() }
    }

    /// Closing the main window must end the program: hide the docked readout
    // first so the app terminates cleanly instead of leaving it orphaned.
    /// Only the MAIN window closing tears down file watching / playback. The
    /// auxiliary panel has no controller delegate and is a no-op here.
    func windowWillClose(_ notification: Notification) {
        guard (notification.object as? NSWindow) == window else { return }
        stopFileWatching()
        live.cancelAll()
        cancelXRDRequest()
        cancelCoordinationRequest()
        cancelPolyhedronRequest()
        invalidateComparisonRequest(render: false)
        coordinationGeneration += 1
        distributionGeneration += 1
        state.isPlaying = false
        infoWindow.orderOut(nil)
    }

    /// Build the text shown in the info/selection readout — selected-atom
    /// details (Cartesian + crystal coordinates) plus any measurement result.
    /// Optional `width`-aware column alignment is handled by fixed-width
    /// integer/float format specifiers so columns line up.
    func buildInfoText() -> String {
        let sel = scene.selectedAtoms
        if sel.isEmpty { return "No atoms selected." }

        var lines: [String] = []
        let atoms = scene.atoms
        let hasCell = scene.cell != nil
        // Fixed-width columns so every row lines up under its header.
        // Idx=3, Name=4, each coordinate block = 22 chars "(xxx.xxx, yyy.yyy, zzz.zzz)".
        if hasCell {
            lines.append("Idx  Name   Cartesian (Å)                 Crystal (frac)")
            lines.append("---  ----   ----------------------------  ----------------------------")
        } else {
            lines.append("Idx  Name   Cartesian (Å)")
            lines.append("---  ----   ----------------------------")
        }
        for idx in sel {
            // sel holds Int, so a stale -1 passes an upper-bound check and would
            // trap on atoms[idx]; reject negatives as well as out-of-range indices.
            guard idx >= 0, idx < atoms.count else { continue }
            let a = atoms[idx]
            // %@ with a Swift String and String(format:) is UNSAFE on arm64:
            // small strings are stored as tagged pointers, and the formatter
            // dereferences them as Obj-C object refs → crash in strlen
            // (tracked in session as the on-click abort).  Cast each String to
            // NSString explicitly so %@ receives a proper heap object.
            let sym = ElementTable.symbol(a.atomicNumber) as NSString
            let cart = String(format: "(%7.3f, %7.3f, %7.3f)", a.coord.x, a.coord.y, a.coord.z) as NSString
            let body = hasCell ? scene.fractionalCoord(a.coord) : nil
            if let f = body {
                let crys = String(format: "(%7.3f, %7.3f, %7.3f)", f.x, f.y, f.z) as NSString
                lines.append(String(format: "%3d  %-4@  %@  %@", idx + 1, sym, cart, crys))
            } else {
                lines.append(String(format: "%3d  %-4@  %@", idx + 1, sym, cart))
            }
        }
        appendCoordinationDetails(to: &lines, selection: sel, atoms: atoms)
        if let r = scene.measurementResult {
            lines.append("")
            lines.append("Measurement:")
            lines.append("  " + r.summary)
        }
        return lines.joined(separator: "\n")
    }

    /// Add bounded coordination detail to the selection readout. The engine's
    /// neighbor records are runtime-derived, so every index is validated against
    /// the live displayed atom array before it is formatted.
    func appendCoordinationDetails(to lines: inout [String], selection: [Int], atoms: [Atom]) {
        guard state.coordinationEnabled,
              let analysis = coordinationAnalysis,
              installedCoordinationNumbers.count == atoms.count else { return }
        let validSelection = selection.filter { $0 >= 0 && $0 < atoms.count }
        guard !validSelection.isEmpty else { return }

        lines.append("")
        lines.append("Coordination:")
        let selectedLimit = min(8, validSelection.count)
        for index in validSelection.prefix(selectedLimit) {
            guard index < installedCoordinationNumbers.count else { continue }
            lines.append("  Atom \(index + 1) CN \(installedCoordinationNumbers[index])")
            let neighbors = analysis.neighbors(of: index)
                .filter { $0.atomIndex >= 0 && $0.atomIndex < atoms.count && $0.distance.isFinite }
                .sorted {
                    // Show nearest neighbors first; symbol, index, and image offset
                    // are only deterministic tie-breakers so the readout is stable.
                    if $0.distance != $1.distance { return $0.distance < $1.distance }
                    let lhs = ElementTable.symbol(atoms[$0.atomIndex].atomicNumber)
                    let rhs = ElementTable.symbol(atoms[$1.atomIndex].atomicNumber)
                    if lhs != rhs { return lhs < rhs }
                    if $0.atomIndex != $1.atomIndex { return $0.atomIndex < $1.atomIndex }
                    if $0.imageOffset.x != $1.imageOffset.x { return $0.imageOffset.x < $1.imageOffset.x }
                    if $0.imageOffset.y != $1.imageOffset.y { return $0.imageOffset.y < $1.imageOffset.y }
                    return $0.imageOffset.z < $1.imageOffset.z
                }
            let neighborLimit = min(16, neighbors.count)
            for neighbor in neighbors.prefix(neighborLimit) {
                let symbol = ElementTable.symbol(atoms[neighbor.atomIndex].atomicNumber)
                let offset = neighbor.imageOffset
                let image = offset == .zero
                    ? ""
                    : " image=(\(offset.x),\(offset.y),\(offset.z))"
                lines.append(String(format: "    %@ #%d %.3f Å%@", symbol as NSString,
                                    neighbor.atomIndex + 1, neighbor.distance, image as NSString))
            }
            if neighbors.count > neighborLimit {
                lines.append("    … and \(neighbors.count - neighborLimit) more neighbors")
            }
        }
        if validSelection.count > selectedLimit {
            lines.append("  … and \(validSelection.count - selectedLimit) more selected atoms")
        }
    }

    /// Menu-item action: toggle element labels on/off and update the overlay.
    @objc func toggleLabels(_ sender: Any?) {
        scene.showLabels.toggle()
        state.showLabels = scene.showLabels
        setNeedsRender()
    }

    /// Select exactly one viewport layer. Keeping the graph views as siblings of
    /// Metal avoids overlapping plots and avoids hiding a graph with its parent.
    func updateContentVisibility() {
        // k-path edit mode needs the Metal canvas (the BZ is rendered there); suppress
        // every graph sibling so the editor is usable even on a crystal that also
        // carries band/DOS/grid data. Exiting edit mode falls through to the normal
        // precedence below.
        // The color plane now lives in the Metal scene (drawn as a textured quad by
        // the renderer), so it no longer swaps the canvas — the canvas stays visible
        // and the plane composites with the structure via depth testing.
        let editingReciprocal = state.editKPathOnBZ && scene.isCrystal
        let hasDOS = scene.densityOfStates != nil
        let hasBands = scene.bandStructure != nil
        let showSurface = !editingReciprocal && scene.showBandSurface && scene.bandSurface != nil
        bandSurfaceView.isHidden = !showSurface
        let showGraphs = !editingReciprocal && !showSurface && (hasDOS || hasBands)
        linkedGraphs.isHidden = !showGraphs
        if showGraphs {
            linkedGraphs.bandPresent = hasBands
            linkedGraphs.dosPresent = hasDOS
            linkedGraphs.needsDisplay = true
        }
        // Canvas yields to graphs and the band surface (band surface wins).
        canvas.isHidden = editingReciprocal ? false : (showGraphs || showSurface)
    }
}
