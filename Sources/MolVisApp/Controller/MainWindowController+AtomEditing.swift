import AppKit
import MetalKit
import simd
import SwiftUI
import UniformTypeIdentifiers

/// Transactional atom, defect and lattice edits with undo.
extension MainWindowController {
    // MARK: - Atom-coordinate editing

    /// Record the rejection reason and return `.Rejected`. Centralizes the
    /// bookkeeping so every rejection path surfaces the reason to the UI.
    func rejectEdit(reason: String) -> EditCommitResult {
        lastEditRejectionReason = reason
        return .rejected(reason: reason)
    }

    /// Validate and apply a coordinate edit committed from the atom table.
    /// Transactional: the scene is left unchanged when the edit is rejected.
    /// `row` is the filtered table row; `columnIdentifier` is x/y/z or a/b/c;
    /// `value` is the raw text from the field editor. Returns `.accepted` when
    /// the edit was applied, `.rejected` otherwise (the table beeps).
    func commitAtomEdit(row: Int, columnIdentifier: NSUserInterfaceItemIdentifier,
                        value: String) -> EditCommitResult {
        // Re-entrancy guard: a lifecycle callback that touches the scene must
        // never discard an in-progress commit.
        guard !isCommittingEdit else {
            return rejectEdit(reason: "")
        }
        isCommittingEdit = true
        defer { isCommittingEdit = false }

        // Resolve the filtered row to the original displayed atom index.
        guard row >= 0, row < atomTable.filteredAtomIndices.count else {
            return rejectEdit(reason: "")
        }
        let atomIndex = atomTable.filteredAtomIndices[row]
        guard atomIndex >= 0, atomIndex < scene.atoms.count else {
            return rejectEdit(reason: "")
        }

        // Editing is only allowed on pristine geometry: no supercell expansion
        // and no slab. Otherwise a coordinate edit would corrupt the base /
        // preslab invariants that widening and slab filtering rebuild from.
        if scene.superCell.total > 1 {
            return rejectEdit(reason: "Editing disabled: supercell active. "
                + "Reset the supercell to 1×1×1 to edit atom coordinates.")
        }
        if scene.slab != nil {
            return rejectEdit(reason: "Editing disabled: slab active. "
                + "Remove the slab to edit atom coordinates.")
        }
        if scene.atoms.count > Self.coordinateUndoMaxAtoms {
            return rejectEdit(reason: "Editing disabled: structure has \(scene.atoms.count) atoms "
                + "(editable cap \(Self.coordinateUndoMaxAtoms)).")
        }

        // Validate the new value: must parse as a finite Float.
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        guard let newValue = Float(trimmed), newValue.isFinite else {
            return rejectEdit(reason: "\"\(trimmed)\" is not a finite number.")
        }

        let currentCoord = scene.atoms[atomIndex].coord
        var newCoord = currentCoord

        switch columnIdentifier {
        case AtomTableView.colX: newCoord.x = newValue
        case AtomTableView.colY: newCoord.y = newValue
        case AtomTableView.colZ: newCoord.z = newValue
        case AtomTableView.colA, AtomTableView.colB, AtomTableView.colC:
            // Fractional edit: requires a finite, nonsingular cell so the
            // fractional<->Cartesian conversion is well-defined.
            guard let cell = scene.cell, cell.isFinite else {
                return rejectEdit(reason: "Fractional edit requires a finite unit cell.")
            }
            guard cell.isNonsingular else {
                return rejectEdit(reason: "Fractional edit requires a nonsingular unit cell.")
            }
            // Convert the displayed fractional value to Cartesian. Preserve the
            // unchanged fractional components, then convert the full triplet.
            let currentFrac = scene.fractionalCoord(currentCoord) ?? SIMD3(0, 0, 0)
            var targetFrac = currentFrac
            switch columnIdentifier {
            case AtomTableView.colA: targetFrac.x = newValue
            case AtomTableView.colB: targetFrac.y = newValue
            case AtomTableView.colC: targetFrac.z = newValue
            default: break
            }
            let cartesian = cell.cartesian(targetFrac)
            guard cartesian.isFinite else {
                return rejectEdit(reason: "Fractional conversion produced a non-finite coordinate.")
            }
            newCoord = cartesian
        default:
            return rejectEdit(reason: "")
        }

        // No-op when the value is unchanged — don't pollute the undo stack.
        if newCoord == currentCoord {
            lastEditRejectionReason = nil
            return .accepted
        }

        // Capture the pre-edit scene for undo BEFORE mutating.
        let preEditScene = scene

        // Apply the edit: copy the atom, preserve identity/label/force, update
        // only the coordinate.
        var editedAtom = scene.atoms[atomIndex]
        editedAtom.coord = newCoord

        // Push the edit onto the scene transactionally.
        var newScene = scene
        newScene.atoms[atomIndex] = editedAtom
        // For pristine geometry (the only editable case), all source snapshots
        // must mirror the edited atoms. Otherwise a later slab, supercell reset,
        // or BZ invalidation could silently restore stale pre-edit geometry.
        if newScene.superCell.total <= 1 && newScene.slab == nil {
            newScene.baseAtoms = newScene.atoms
            newScene.preslabAtoms = newScene.atoms
        }
        // Recompute bonds for the edited atom set (C covalent-radii heuristic).
        // Handles both crystals (periodic, bonds across images) and molecules
        // (non-periodic, distance-only). Never leaves stale or empty molecule
        // bonds after a coordinate edit.
        newScene.bonds = Scene.rebond(newScene.atoms, cell: newScene.cell,
                                       isCrystal: newScene.isCrystal,
                                       periodicDim: newScene.periodicDim,
                                       factor: newScene.bondFactor)
        if newScene.superCell.total <= 1 && newScene.slab == nil {
            newScene.baseBonds = newScene.bonds
        }
        // A coordinate change invalidates the locked measurement: the picked
        // atoms' positions shifted.
        newScene.measurementResult = nil
        // Invalidate symmetry analysis and the generated k-path that derives
        // from it. Preserve the prior input-completeness so an asymmetric-unit
        // or unknown file is never promoted to `.complete` by an edit. User-
        // edited routes are preserved (cell is unchanged).
        let priorCompleteness = scene.crystalSymmetry?.inputCompleteness ?? .complete
        newScene.crystalSymmetry = CrystalSymmetryAnalyzer.analyze(
            cell: newScene.cell,
            atoms: newScene.atoms,
            isCrystal: newScene.isCrystal,
            periodicDim: newScene.periodicDim,
            inputCompleteness: priorCompleteness
        )
        // Regenerate the canonical path only for valid complete 3D crystals.
        // User-edited routes remain exact; incomplete/unknown/2D inputs skip
        // regeneration (installCanonicalPath clears the path when symmetry is
        // unavailable, which is the correct conservative behavior).
        let isComplete3DCrystal = newScene.isCrystal && newScene.periodicDim == 3
            && priorCompleteness == .complete
        if newScene.kPathProvenance == .generated, let cell = newScene.cell,
           isComplete3DCrystal {
            newScene.installCanonicalPath(cell: cell)
        }

        // Install the new scene. `scene.didSet` invalidates the BZ cache when
        // reciprocal geometry changed (it did: base atoms changed).
        scene = newScene

        // Register bounded undo: capture the pre-edit scene. Coalesced — one
        // entry per cell commit.
        pushEditUndo(preEditScene, actionName: "Edit Atom Coordinate")

        // Run the remaining invalidation lifecycle.
        runCoordinateEditLifecycle()

        // Set up the table for the next edit: editing is enabled on pristine
        // geometry, disabled otherwise (defensive — we already checked above).
        syncAtomTableEditingState()

        return .accepted
    }

    /// Per-snapshot atom cap for undo. Each undo entry captures a full Scene
    /// (atoms + bonds + cell + fields); at ~32 bytes/atom plus bonds, a 500k-
    /// atom structure would burn ~16 MB per snapshot. Cap so the bounded
    /// history (levelsOfUndo) never exceeds a reasonable memory budget.
    static let coordinateUndoMaxAtoms = 10_000

    /// Register an undo action with the window's undo manager. One entry
    /// per commit; the redo stack (in NSUndoManager) is cleared automatically
    /// because a new edit invalidates redo history. Skipped (with a clear
    /// status) when the structure exceeds the undo atom cap.
    func pushEditUndo(_ preEditScene: Scene, actionName: String) {
        if preEditScene.atoms.count > Self.coordinateUndoMaxAtoms {
            coordinateUndoDisabledReason = "Undo disabled: structure has \(preEditScene.atoms.count) atoms (cap \(Self.coordinateUndoMaxAtoms))."
            return
        }
        coordinateUndoDisabledReason = nil
        // One explicit group per table-cell commit. This avoids accidentally
        // merging programmatic commits in the same run-loop event and mirrors
        // the UI contract exactly.
        guard let undoManager = window.undoManager else { return }
        undoManager.beginUndoGrouping()
        undoManager.registerUndo(withTarget: self) { [weak self] _ in
            self?.restoreSceneForUndo(preEditScene, actionName: actionName)
        }
        undoManager.setActionName(actionName)
        undoManager.endUndoGrouping()
    }

    /// Restore a pre- or post-edit scene as part of an undo/redo. Called by
    /// NSUndoManager. Registers the inverse action so undo and redo are
    /// symmetric, then runs the invalidation lifecycle.
    func restoreSceneForUndo(_ targetScene: Scene, actionName: String) {
        let currentScene = scene
        scene = targetScene
        // Register the inverse so the user can redo (or undo again).
        window.undoManager?.registerUndo(withTarget: self) { [weak self] _ in
            self?.restoreSceneForUndo(currentScene, actionName: actionName)
        }
        window.undoManager?.setActionName(actionName)
        runCoordinateEditLifecycle()
        syncAtomTableEditingState()
    }

    /// Undo the most recent coordinate edit. Delegates to the window's undo
    /// manager, which dispatches to `restoreSceneForUndo`.
    func undoCoordinateEdit() {
        window.undoManager?.undo()
    }

    /// Redo the most recent undone coordinate edit.
    func redoCoordinateEdit() {
        window.undoManager?.redo()
    }

    /// The invalidation lifecycle shared by commit, undo, and redo. Updates
    /// the structure summary, BZ-dependent geometry, coordination analysis,
    /// distribution analysis, the atom table, and the renderer.
    func runCoordinateEditLifecycle() {
        // A coordinate change invalidates the two-structure comparison: the
        // source atom ordering shifted. The edit path renders later, so
        // suppress the invalidation render to avoid a double draw.
        invalidateComparisonRequest(render: false)
        // Structure summary reflects the new geometry.
        state.structureSummary = StructureSummary(scene, symmetry: scene.crystalSymmetry)
        // The k-path sidebar mirror must agree with the scene's route (which
        // may have been regenerated). Replace atomically without triggering
        // onChange -> syncFromState, which would push stale state back.
        state.replaceKPath(points: scene.kPathPoints, breaks: scene.kPathBreaks,
                           provenance: scene.kPathProvenance, signature: scene.kPathSignature)
        // Cancel in-flight coordination/distribution work and restart for the
        // new atom ordering.
        coordinationGeometryDidChange()
        // Refresh the atom table (unless a cell edit is in progress).
        refreshAtomTable()
        // Render the updated scene.
        setNeedsRender()
        documentDidChange()
    }

    /// Sync the atom table's editing-enabled flag and tooltip with the current
    /// geometry. Editing is only safe on pristine (unexpanded, unslabbed) geometry.
    internal func syncAtomTableEditingState() {
        let pristine = scene.superCell.total <= 1 && scene.slab == nil
        let withinEditCap = scene.atoms.count <= Self.coordinateUndoMaxAtoms
        let enabled = pristine && withinEditCap
        let reason: String?
        if scene.slab != nil {
            reason = "Editing disabled: slab active. Remove the slab to edit coordinates."
        } else if scene.superCell.total > 1 {
            reason = "Editing disabled: supercell active. Reset to 1×1×1 to edit coordinates."
        } else if !withinEditCap {
            reason = "Editing disabled: structure has \(scene.atoms.count) atoms "
                + "(editable cap \(Self.coordinateUndoMaxAtoms))."
        } else {
            reason = nil
        }
        atomTable.isEditingEnabled = enabled
        atomTable.editingDisabledReason = reason
        atomTable.tableView.toolTip = reason
        atomTable.tableView.setAccessibilityHelp(reason)
    }

    /// Apply a structure-edit engine result transactionally: capture the pre-edit
    /// scene, install the new scene, register one undo group, and run the shared
    /// invalidation lifecycle. Returns false (with status text) on failure.
    @discardableResult
    func applyEditResult(_ result: Result<Scene, StructureEditError>,
                                 actionName: String, status: (String) -> Void) -> Bool {
        switch result {
        case .failure(let error):
            status(error.description)
            return false
        case .success(let newScene):
            if scene.atoms.count > Self.coordinateUndoMaxAtoms {
                status("Editing disabled: structure has \(scene.atoms.count) atoms (editable cap \(Self.coordinateUndoMaxAtoms)).")
                return false
            }
            let preEdit = scene
            scene = newScene
            pushEditUndo(preEdit, actionName: actionName)
            runCoordinateEditLifecycle()
            syncAtomTableEditingState()
            refreshAtomTable()
            return true
        }
    }

    /// Insert an atom at the given position (fractional when the scene is a crystal).
    @discardableResult
    func insertAtom(element: Int, position: SIMD3<Float>, fractional: Bool) -> Bool {
        applyEditResult(scene.insertingAtom(element: element, label: nil, position: position, fractional: fractional),
                        actionName: "Insert Atom") { [weak self] in self?.state.setStructureEditStatus($0) }
    }

    /// Remove the atoms at the current selection.
    @discardableResult
    func removeSelectedAtoms() -> Bool {
        let indices = scene.selectedAtoms
        let count = indices.count
        let ok = applyEditResult(scene.removingAtoms(at: indices),
                                 actionName: "Remove Atoms") { [weak self] in self?.state.setStructureEditStatus($0) }
        if ok { state.setStructureEditStatus("Removed \(count) atoms") }
        return ok
    }

    /// Substitute the species of the selected atoms.
    @discardableResult
    func substituteSelectedAtoms(element: Int) -> Bool {
        let indices = scene.selectedAtoms
        let count = indices.count
        let ok = applyEditResult(scene.substitutingAtoms(at: indices, element: element, label: nil),
                                 actionName: "Substitute Species") { [weak self] in self?.state.setStructureEditStatus($0) }
        if ok { state.setStructureEditStatus("Substituted \(count) atoms to \(ElementTable.symbol(element))") }
        return ok
    }

    /// Bulk-displace atoms by `delta` (Å, Cartesian). nil indices = all atoms.
    @discardableResult
    func displaceAtoms(indices: [Int]?, by delta: SIMD3<Float>) -> Bool {
        applyEditResult(scene.displacingAtoms(at: indices, by: delta),
                        actionName: "Displace Atoms") { [weak self] in self?.state.setStructureEditStatus($0) }
    }

    /// Edit the lattice parameters from the sidebar state. On success mirror the
    /// new cell parameters back into the lattice fields. A cell change alters the
    /// reciprocal basis, so user-edited k-paths are remapped through Cartesian
    /// reciprocal space (generated routes were already regenerated by the engine).
    @discardableResult
    func applyLatticeParameters() -> Bool {
        let preEdit = scene
        let ok = applyEditResult(
            scene.editingLattice(a: state.latticeA, b: state.latticeB, c: state.latticeC,
                                     alpha: state.latticeAlpha, beta: state.latticeBeta, gamma: state.latticeGamma),
            actionName: "Edit Lattice Parameters") { [weak self] in self?.state.setStructureEditStatus($0) }
        if ok {
            scene.transferKPathAcrossGeometryChange(from: preEdit)
            // Re-mirror the (possibly remapped) route into the sidebar.
            state.replaceKPath(points: scene.kPathPoints, breaks: scene.kPathBreaks,
                               provenance: scene.kPathProvenance, signature: scene.kPathSignature)
            if let params = scene.cellParameters {
                let saved = state.onChange
                state.onChange = nil
                state.latticeA = params.a
                state.latticeB = params.b
                state.latticeC = params.c
                state.latticeAlpha = params.alpha
                state.latticeBeta = params.beta
                state.latticeGamma = params.gamma
                state.onChange = saved
                state.refreshKPathMetrics(for: scene.cell)
            }
        }
        return ok
    }

    /// Prefill the lattice fields from the current cell (no-op when non-crystalline).
    func resetLatticeParameters() {
        guard let params = scene.cellParameters else { return }
        let saved = state.onChange
        state.onChange = nil
        state.latticeA = params.a
        state.latticeB = params.b
        state.latticeC = params.c
        state.latticeAlpha = params.alpha
        state.latticeBeta = params.beta
        state.latticeGamma = params.gamma
        state.onChange = saved
    }

    /// Insert an atom at the interstitial fractional/Cartesian position from state.
    @discardableResult
    func insertInterstitialFromState() -> Bool {
        let symbol = state.defectElementSymbol
        let element = ElementTable.atomicNumber(symbol)
        guard element != 0 else {
            state.setStructureEditStatus("Unknown element symbol \"\(symbol)\"")
            return false
        }
        let fractional = scene.isCrystal && scene.cell != nil
        let position = SIMD3(state.interstitialFracX, state.interstitialFracY, state.interstitialFracZ)
        return insertAtom(element: element, position: position, fractional: fractional)
    }

    /// Substitute the selected atoms to the element from state.
    @discardableResult
    func substituteSelectedFromState() -> Bool {
        let symbol = state.defectElementSymbol
        let element = ElementTable.atomicNumber(symbol)
        guard element != 0 else {
            state.setStructureEditStatus("Unknown element symbol \"\(symbol)\"")
            return false
        }
        return substituteSelectedAtoms(element: element)
    }

    /// Displace atoms from the sidebar delta/selection state.
    @discardableResult
    func displaceFromState() -> Bool {
        let delta = SIMD3(state.displaceDeltaX, state.displaceDeltaY, state.displaceDeltaZ)
        let indices = state.displaceAllAtoms ? nil : scene.selectedAtoms
        return displaceAtoms(indices: indices, by: delta)
    }
}
