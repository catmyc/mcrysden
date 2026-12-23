import AppKit
import MetalKit
import simd
import SwiftUI
import UniformTypeIdentifiers

/// Sidebar state -> scene synchronisation and derived H-bonds.
extension MainWindowController {
    /// Brings the scene, the camera and everything derived from them in line with the sidebar.
    ///
    /// The scene is changed in a local copy and installed once, because every assignment to `scene`
    /// makes both renderers compare it with the previous one. The order of the steps matters: the
    /// k-path editor is checked before anything is pushed, and the geometry is final before the
    /// analyses and the framing look at it.
    func syncFromState() {
        // Installing a frame writes its index back into `state`, which calls this again. This check
        // must come before the frame check, or the same frame would load forever.
        guard !isReloadingFrame else { return }
        if state.frameCount > 1, state.frameIndex != scene.currentFrame {
            reloadFrame(state.frameIndex)
            return
        }
        // The steps below also show scene values in `state`, which calls this again.
        guard !isSyncingState else { return }
        isSyncingState = true
        defer { isSyncingState = false }

        let editor = KPathEditorTransition(wasEditing: lastEditKPathOnBZ, isEditing: state.editKPathOnBZ)
        guard beginKPathEditorTransition(editor) else { return }
        prepareSceneForKPathEditor()

        let previous = scene
        let projectionChanged = syncProjection(leavingEditor: editor == .leaving)
        let change = pushSidebarIntoScene()
        if previous.displayMode != scene.displayMode || projectionChanged {
            clearReciprocalHover()
            canvas.invalidateReciprocalAccessibilityFocus()
        }
        if editor != .none {
            updateContentVisibility()
            if editor == .entering, window.isVisible { window.makeFirstResponder(canvas) }
        }
        state.show(scene.isCrystal, in: \.isCrystal)
        clearRouteSelectionAfterReplacement()

        if change.displayedAtoms { recenterCamera(from: previous) }
        syncCoordinationState(geometryChanged: change.displayedAtoms || change.vacuum)
        if change.displayedAtoms {
            // The comparison was matched against the previous atom order. This sync renders later.
            invalidateComparisonRequest(render: false)
        }
        if change.displayedAtoms || change.vacuum { refreshAtomTable() }

        guard finishKPathEditorTransition(editor, previousMode: previous.displayMode,
                                          projectionChanged: projectionChanged) else { return }
        if editor != .none || previous.displayMode != scene.displayMode {
            refreshStandardCrystalViewAvailability()
        }
        if let color = colorFromHex(state.backgroundHex) {
            renderer?.background = MTLClearColor(red: color.r, green: color.g, blue: color.b, alpha: 1)
        }
        syncPlayback()
        syncAlignment()
        syncTrails()
        if state.electronicStructureEnabled {
            applyGraphSettings()
            rebuildBandSurface()
        }
        findBondsInBackground()
        updatePowderXRD()
        refreshRegionIntegrals()
        setNeedsRender()
    }

    // MARK: - Scene

    /// Parts of the displayed structure that one sync replaced.
    private struct GeometryChange {
        /// The supercell or the slab changed which atoms are shown.
        var displayedAtoms = false
        /// The vacuum of a two-dimensional slab changed.
        var vacuum = false
    }

    /// Applies every control to a copy of the scene and installs the copy if it differs.
    private func pushSidebarIntoScene() -> GeometryChange {
        var next = scene
        // The orbital comes first: it can move the iso level that is pushed after it.
        var changed = selectOrbital(in: &next)
        if SceneMirror.pushAll(from: state, into: &next) { changed = true }
        if applyBondFactor(to: &next) { changed = true }
        var geometry = GeometryChange()
        geometry.displayedAtoms = applySupercellAndSlab(to: &next)
        geometry.vacuum = applyVacuum(to: &next)
        // Last, because it needs the final atoms.
        if updateHbonds(in: &next) { changed = true }
        guard changed || geometry.displayedAtoms || geometry.vacuum else { return geometry }

        let reciprocalView = geometry.displayedAtoms ? reciprocalPresentationSignature(for: scene) : nil
        scene = next
        if geometry.displayedAtoms,
           reciprocalPresentationChanged(from: reciprocalView, to: reciprocalPresentationSignature(for: scene)) {
            clearReciprocalHover()
            canvas.invalidateReciprocalAccessibilityFocus()
        }
        return geometry
    }

    /// Shows the chosen orbital of a cube file with several of them, and keeps the iso level inside
    /// that orbital's range.
    private func selectOrbital(in next: inout Scene) -> Bool {
        let fields = next.multiOrbitalFields
        guard !fields.isEmpty else { return false }
        let index = min(max(0, state.currentOrbital), fields.count - 1)
        let field = fields[index]
        state.show(index, in: \.currentOrbital)
        state.show(fields.count, in: \.orbitalCount)
        state.show(field.minValue...field.maxValue, in: \.isoRange)
        state.show(min(field.maxValue, max(field.minValue, state.isoLevel)), in: \.isoLevel)
        let isShown = next.currentOrbital == index
            && next.scalarField?.values.sharesStorage(with: field.values) == true
        guard !isShown else { return false }
        next.currentOrbital = index
        next.scalarField = field
        return true
    }

    /// Applies the supercell, then the slab cut. Returns whether the displayed atoms changed.
    private func applySupercellAndSlab(to next: inout Scene) -> Bool {
        var changed = false
        // Compare the three counts, not their product: 2×1×1 and 1×2×1 show different atoms.
        let requested = SuperCell(n1: state.n1, n2: state.n2, n3: state.n3)
        if requested != next.superCell {
            let before = next.superCell
            next = next.widenSuperCell(requested)
            changed = next.superCell != before
            // Some supercells are refused. Say why, and show the one that is still in place.
            if next.superCell != requested { explainRefusal(of: requested, in: next) }
            state.show(next.superCell.n1, in: \.n1)
            state.show(next.superCell.n2, in: \.n2)
            state.show(next.superCell.n3, in: \.n3)
        }
        let slab = requestedSlab
        if changed || next.slab != slab {
            let before = next.slab
            next = next.applySlab(slab)
            if next.slab != before { changed = true }
        }
        return changed
    }

    private func explainRefusal(of requested: SuperCell, in scene: Scene) {
        let reason: String
        if scene.periodicDim == 1, max(requested.n2, requested.n3) > 1 {
            reason = "This structure repeats along a only."
        } else if scene.periodicDim == 2, requested.n3 > 1 {
            reason = "This structure repeats along a and b only."
        } else {
            let cells = "\(requested.n1) × \(requested.n2) × \(requested.n3) cells"
            reason = "\(cells) would hold more than 500,000 atoms, the most that can be shown."
        }
        shell.model.show(.refusal(reason))
    }

    /// The slab described by the sidebar, or nil when the slab is off.
    var requestedSlab: Slab? {
        guard state.slabEnabled else { return nil }
        let planeA = Plane(h: state.slabA_h, k: state.slabA_k, l: state.slabA_l, distance: state.slabA_dist)
        let planeB = Plane(h: state.slabB_h, k: state.slabB_k, l: state.slabB_l, distance: state.slabB_dist)
        return Slab(planeA: planeA, planeB: planeB)
    }

    /// The vacuum slider sets the vacuum of the next slab to build and, when a slab is shown,
    /// also the vacuum of that slab.
    private func applyVacuum(to next: inout Scene) -> Bool {
        guard let current = Self.slabVacuum(of: next) else { return false }
        // The vacuum is worked out from rounded coordinates, so an exact comparison would find a
        // difference, and rebuild the cell, on every sync.
        guard abs(state.surfaceVacuum - current) > 1e-3 else { return false }
        switch next.withVacuum(state.surfaceVacuum) {
        case .success(let adjusted):
            next = adjusted
            return true
        case .failure:
            state.surfaceVacuum = current
            return false
        }
    }

    /// Follows a change of the displayed atoms: moves the centre and scales the distance, but keeps
    /// the user's rotation. `applyCameraForNewSceneIfNeeded` would reset the rotation.
    private func recenterCamera(from previous: Scene) {
        let oldRadius = previous.boundingSphereRadius()
        let newRadius = scene.boundingSphereRadius()
        var moved = camera
        moved.center = scene.framingSphere().center
        // A slab can hide every atom. Keep the distance then, or the camera could never recover.
        if oldRadius > 0, newRadius > 0 { moved.distance *= newRadius / oldRadius }
        camera = moved
    }

    /// Replacing the whole route (default, undo, clear) can leave the selected node out of range.
    /// Editing one node keeps it selected.
    func clearRouteSelectionAfterReplacement() {
        guard state.routeGeneration != lastRouteGeneration else { return }
        lastRouteGeneration = state.routeGeneration
        selectedRouteNodeIndex = nil
        renderer?.selectedKPathNode = nil
    }

    // MARK: - Showing the scene in the sidebar

    /// Runs `body` without pushing the sidebar into the scene for each value that `body` shows there.
    func holdingSync(_ body: () -> Void) {
        let wasSyncing = isSyncingState
        let wasReloading = isReloadingFrame
        isSyncingState = true
        isReloadingFrame = true
        body()
        isSyncingState = wasSyncing
        isReloadingFrame = wasReloading
    }

    /// Shows the summary, the symmetry and the k-path of a scene that replaces the shown one or was
    /// just edited.
    func showSymmetryInSidebar(_ next: Scene) {
        if state.crystalSymmetry != nil || next.crystalSymmetry != nil {
            state.crystalSymmetry = next.crystalSymmetry
        }
        state.show(StructureSummary(next, symmetry: next.crystalSymmetry), in: \.structureSummary)
        let routeChanged = state.kPathPoints != next.kPathPoints || state.kPathBreaks != next.kPathBreaks
            || state.kPathProvenance != next.kPathProvenance || state.kPathSignature != next.kPathSignature
        if routeChanged {
            state.replaceKPath(points: next.kPathPoints, breaks: next.kPathBreaks,
                               provenance: next.kPathProvenance, signature: next.kPathSignature)
            clearRouteSelectionAfterReplacement()
        }
        if routeChanged || scene.cell != next.cell { state.refreshKPathMetrics(for: next.cell) }
    }

    // MARK: - Projection and k-path editor

    /// What this sync does to the k-path editor that is drawn on the Brillouin zone.
    private enum KPathEditorTransition {
        case none, entering, leaving

        init(wasEditing: Bool, isEditing: Bool) {
            if wasEditing == isEditing { self = .none } else { self = isEditing ? .entering : .leaving }
        }
    }

    /// Saves the structure view when the editor opens and asks for it again when the editor closes.
    /// Returns false when the editor cannot open; the saved view is then already back in place.
    private func beginKPathEditorTransition(_ transition: KPathEditorTransition) -> Bool {
        switch transition {
        case .none:
            return true
        case .entering:
            // Save the view before any check, so that every rejection restores the same one.
            reciprocalStructureCamera = camera
            reciprocalStructureDisplayMode = state.displayMode
            reciprocalStructureShowBZ = state.showBrillouinZone
            reciprocalStructureOrthographic = state.orthographic
            guard renderer != nil else {
                rejectReciprocalEditor(reason: "Metal renderer unavailable.")
                return false
            }
            guard scene.isCrystal, state.reciprocalEditorAvailable else {
                rejectReciprocalEditor()
                return false
            }
            let (candidates, presentation) = editorLandmarks()
            guard !candidates.isEmpty, let presentation, validBZPresentation(presentation) else {
                rejectReciprocalEditor()
                return false
            }
            lastEditKPathOnBZ = true
        case .leaving:
            if window.firstResponder === canvas { window.makeFirstResponder(nil) }
            if let mode = reciprocalStructureDisplayMode { state.show(mode, in: \.displayMode) }
            if let showBZ = reciprocalStructureShowBZ { state.show(showBZ, in: \.showBrillouinZone) }
        }
        reciprocalHoverCandidate = nil
        reciprocalHoverCursor = nil
        canvas.invalidateReciprocalAccessibilityFocus()
        return true
    }

    /// The editor needs the Brillouin zone, its landmark crosses, and a camera that can orbit: the
    /// two-dimensional modes ignore rotation. Runs before the sidebar is pushed into the scene.
    private func prepareSceneForKPathEditor() {
        renderer?.showBZLandmarks = state.editKPathOnBZ
        guard state.editKPathOnBZ else { return }
        state.show(true, in: \.showBrillouinZone)
        if state.displayMode.is2D { state.displayMode = .ballStick }
    }

    /// Applies the projection chosen in the sidebar to the live camera. Returns whether it changed.
    private func syncProjection(leavingEditor: Bool) -> Bool {
        var perspective = !state.orthographic
        if leavingEditor, let saved = reciprocalStructureCamera { perspective = saved.perspective }
        guard camera.perspective != perspective else { return false }
        camera.perspective = perspective
        return true
    }

    /// Frames the scene for the new mode, the Brillouin zone for the editor, or restores the saved
    /// camera. Returns false when the editor had to be rejected.
    private func finishKPathEditorTransition(_ transition: KPathEditorTransition, previousMode: DisplayMode,
                                             projectionChanged: Bool) -> Bool {
        // After the geometry changes, so that the camera fits the final structure.
        if transition != .leaving { reframeForDisplayMode(previous: previousMode) }
        // Frame the zone once on entry, and again when the projection changes the distance it needs.
        if transition == .entering || (projectionChanged && state.editKPathOnBZ) {
            guard frameReciprocalEditor() else {
                rejectReciprocalEditor()
                return false
            }
            if transition == .entering { state.clearReciprocalEditorStatus() }
        }
        if transition == .leaving {
            if let saved = reciprocalStructureCamera {
                camera = saved
                state.show(!saved.perspective, in: \.orthographic)
            }
            scene.camera = camera
        }
        if !state.editKPathOnBZ {
            lastEditKPathOnBZ = false
            reciprocalStructureCamera = nil
            reciprocalStructureDisplayMode = nil
            reciprocalStructureShowBZ = nil
            reciprocalStructureOrthographic = nil
        }
        return true
    }

    // MARK: - Bonds

    /// Up to this many atoms, the search for bonds takes a few milliseconds.
    static let atomsForImmediateBonds = 5_000

    /// Finds the bonds of a small structure for the factor in the sidebar. A large structure keeps
    /// its bonds until `findBondsInBackground` has new ones.
    private func applyBondFactor(to next: inout Scene) -> Bool {
        // Show the value that the scene uses. A search for one out of range would never end.
        let range = Scene.bondFactorRange
        let factor = state.bondFactor.isFinite
            ? min(max(state.bondFactor, range.lowerBound), range.upperBound) : next.bondFactor
        state.show(factor, in: \.bondFactor)
        guard factor != next.bondFactor,
              max(next.atoms.count, next.baseAtoms.count) <= Self.atomsForImmediateBonds else { return false }
        next = next.withBondFactor(factor)
        return true
    }

    /// Finds the bonds of a large structure. Only one search runs at a time, and it is not stopped
    /// when the slider moves on: the bonds then follow the slider as fast as they can be found, and
    /// end up at its last position.
    private func findBondsInBackground() {
        guard state.bondFactor != scene.bondFactor, !live.bonds.isRunning else { return }
        let searched = scene
        let factor = state.bondFactor
        live.bonds.start(work: { _ in searched.withBondFactor(factor) }, deliver: { [weak self] found in
            self?.installBonds(of: found)
        })
    }

    private func installBonds(of found: Scene) {
        let hasSameAtoms = scene.atoms == found.atoms && scene.baseAtoms == found.baseAtoms
            && scene.cell == found.cell && scene.superCell == found.superCell
        // Without a difference nobody waits for these bonds: another structure was opened.
        if hasSameAtoms, state.bondFactor != scene.bondFactor {
            var next = scene
            next.bondFactor = found.bondFactor
            next.baseBonds = found.baseBonds
            next.setBonds(BondSearch(bonds: found.bonds, problem: found.bondProblem))
            scene = next
        }
        // Draws them, and searches again if the slider or the atoms have changed since.
        syncFromState()
    }

    // MARK: - Hydrogen bonds

    /// Brings the hydrogen bonds of `next` in line with its atoms and with the criteria from the
    /// sidebar. Returns whether they changed. The search takes a few milliseconds for the largest
    /// structure that it accepts.
    private func updateHbonds(in next: inout Scene) -> Bool {
        var pairs: [HbondPair] = []
        if next.hbondSettings.enabled {
            let inputs = HbondInputs(next)
            guard inputs != live.hbondInputs else { return false }
            live.hbondInputs = inputs
            pairs = HbondAnalysis.detect(scene: next)
        } else {
            live.hbondInputs = nil
        }
        guard pairs != next.hbondPairs else { return false }
        next.hbondPairs = pairs
        return true
    }

    /// Call after the scene was replaced outside the sync.
    func hbondGeometryDidChange() {
        live.hbondInputs = nil
        var next = scene
        if updateHbonds(in: &next) { scene = next }
    }

    func colorFromHex(_ hex: String) -> (r: Double, g: Double, b: Double)? {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        return (Double((v >> 16) & 0xFF) / 255.0, Double((v >> 8) & 0xFF) / 255.0, Double(v & 0xFF) / 255.0)
    }
}
