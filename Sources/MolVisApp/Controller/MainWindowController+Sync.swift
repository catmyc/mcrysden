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
        syncHbondPairs()

        guard finishKPathEditorTransition(editor, previousMode: previous.displayMode,
                                          projectionChanged: projectionChanged) else { return }
        if editor != .none || previous.displayMode != scene.displayMode {
            refreshStandardCrystalViewAvailability()
        }
        if let color = colorFromHex(state.backgroundHex) {
            renderer?.background = MTLClearColor(red: color.r, green: color.g, blue: color.b, alpha: 1)
        }
        syncPlayback()
        if state.electronicStructureEnabled {
            updateElectronicStructureGraphs()
            rebuildBandSurface()
        }
        updatePowderXRD()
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
        if state.bondFactor != next.bondFactor {
            next = next.withBondFactor(state.bondFactor)
            changed = true
        }
        var geometry = GeometryChange()
        geometry.displayedAtoms = applySupercellAndSlab(to: &next)
        geometry.vacuum = applyVacuum(to: &next)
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
            // A supercell with too many atoms is refused. Show the one that is still in place.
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
    private func clearRouteSelectionAfterReplacement() {
        guard state.routeGeneration != lastRouteGeneration else { return }
        lastRouteGeneration = state.routeGeneration
        selectedRouteNodeIndex = nil
        renderer?.selectedKPathNode = nil
        renderer2D?.selectedKPathNode = nil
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

    // MARK: - Playback

    /// Starts and stops playback, and the overlays that follow the whole trajectory.
    private func syncPlayback() {
        if state.isPlaying && playTimer == nil { startPlayback() }
        if !state.isPlaying && playTimer != nil { stopPlayback() }
        if state.showTrajectoryTrails != renderer?.showTrajectoryTrails { refreshTrajectoryTrails() }
        if state.alignTrajectory {
            if alignedFrames == nil { refreshAlignedFrames() }
        } else if alignedFrames != nil {
            alignedFrames = nil
            reloadFrame(state.frameIndex)
        }
    }

    // MARK: - H-bond lifecycle

    /// Identity of the inputs an `HbondAnalysis.detect` result depends on: the
    /// detection criteria plus the displayed atom set. Positions are folded into
    /// an FNV-1a hash rather than compared element-wise so the check stays O(n)
    /// with no per-sync allocation of a second atom array.
    struct HbondFingerprint: Equatable {
        var settings: HbondSettings
        var atomCount: Int
        var atomHash: UInt64
        var cellHash: UInt64
    }

    /// Fold the displayed geometry into a cheap 64-bit digest. Distinct atom
    /// sets can theoretically collide, but only a collision *plus* an identical
    /// count and criteria would skip a recomputation, and every wholesale scene
    /// replacement clears the fingerprint outright.
    static func hbondFingerprint(for scene: Scene) -> HbondFingerprint {
        var atomHash: UInt64 = 0xcbf29ce484222325
        func mix(_ bits: UInt32) {
            atomHash = (atomHash ^ UInt64(bits)) &* 0x100000001b3
        }
        for atom in scene.atoms {
            mix(atom.coord.x.bitPattern)
            mix(atom.coord.y.bitPattern)
            mix(atom.coord.z.bitPattern)
            mix(UInt32(truncatingIfNeeded: atom.atomicNumber))
        }
        var cellHash: UInt64 = 0xcbf29ce484222325
        if let cell = scene.cell {
            for v in [cell.a, cell.b, cell.c] {
                for c in [v.x, v.y, v.z] {
                    cellHash = (cellHash ^ UInt64(c.bitPattern)) &* 0x100000001b3
                }
            }
        }
        cellHash = (cellHash ^ UInt64(truncatingIfNeeded: scene.periodicDim)) &* 0x100000001b3
        return HbondFingerprint(settings: scene.hbondSettings,
                                atomCount: scene.atoms.count,
                                atomHash: atomHash,
                                cellHash: cellHash)
    }

    /// Keep `scene.hbondPairs` consistent with `scene.hbondSettings` and the
    /// displayed atoms. Disabled ⇒ the list is emptied (so the renderer draws
    /// nothing and no stale pairs persist into a saved state). Enabled ⇒ the
    /// list is recomputed only when the criteria or the atom set actually
    /// changed. `HbondAnalysis.detect` is non-trapping and enforces its own atom
    /// cap, returning [] rather than failing, so no additional guard is needed.
    ///
    /// Call sites: the end of the `syncFromState` mirror (after supercell, slab,
    /// and vacuum have produced the final atom set) and every path that installs
    /// a replacement scene (file open, frame reload, in-scene transforms), which
    /// clear the fingerprint via `hbondGeometryDidChange()` first.
    func syncHbondPairs() {
        guard scene.hbondSettings.enabled else {
            lastHbondFingerprint = nil
            if !scene.hbondPairs.isEmpty { scene.hbondPairs = [] }
            return
        }
        let fingerprint = MainWindowController.hbondFingerprint(for: scene)
        guard fingerprint != lastHbondFingerprint else { return }
        lastHbondFingerprint = fingerprint
        scene.hbondPairs = HbondAnalysis.detect(scene: scene)
    }

    /// Invalidate the cached H-bond fingerprint after a wholesale scene
    /// replacement, then recompute for the newly installed atoms. Mirrors
    /// `coordinationGeometryDidChange()`'s role for the coordination lifecycle.
    func hbondGeometryDidChange() {
        lastHbondFingerprint = nil
        syncHbondPairs()
    }

    func colorFromHex(_ hex: String) -> (r: Double, g: Double, b: Double)? {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        return (Double((v >> 16) & 0xFF) / 255.0, Double((v >> 8) & 0xFF) / 255.0, Double(v & 0xFF) / 255.0)
    }
}
