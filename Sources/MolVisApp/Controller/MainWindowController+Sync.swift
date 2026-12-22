import AppKit
import MetalKit
import simd
import SwiftUI
import UniformTypeIdentifiers

/// Sidebar state -> scene synchronisation and derived H-bonds.
extension MainWindowController {
    func syncFromState() {
        // reloadFrame mirrors its accepted index back into the published sidebar
        // state. That assignment fires onChange synchronously, so this guard must
        // run before the frame-dispatch branch or the same frame reloads recursively
        // until the main-thread stack overflows.
        guard !isReloadingFrame else { return }
        // AXSF animation: a new frame index means the user scrubbed or stepped —
        // decode that frame in full, re-applying the current view/UI state so the
        // camera, supercell, slab, etc. survive the reload. reloadFrame keeps
        // isReloadingFrame true so the state assignment it performs does not
        // re-enter here.
        if state.frameCount > 1 && state.frameIndex != scene.currentFrame {
            reloadFrame(state.frameIndex)
            return
        }
        // Guard re-entrancy: below we mirror scene-derived values back into
        // `state` (isCrystal, kPathPoints), whose @Published didSet fires
        // onChange -> syncFromState again. Without this guard a sidebar change
        // (which already entered here via onChange) would assign state.* and
        // recurse infinitely. The re-entrant call returns here doing nothing,
        // since the original invocation already performed the mirroring.
        guard !isSyncingState else { return }
        isSyncingState = true
        defer { isSyncingState = false }

        let enteringReciprocalEdit = state.editKPathOnBZ && !lastEditKPathOnBZ
        let exitingReciprocalEdit = !state.editKPathOnBZ && lastEditKPathOnBZ
        let standardCrystalViewAvailabilityNeedsRefresh =
            enteringReciprocalEdit || exitingReciprocalEdit
            || state.displayMode != scene.displayMode
        if enteringReciprocalEdit {
            // Capture the complete pre-editor presentation before any validation
            // or 2D->3D transition, so every failure uses the same rejection path.
            reciprocalStructureCamera = camera
            reciprocalStructureDisplayMode = state.displayMode
            reciprocalStructureShowBZ = state.showBrillouinZone
            reciprocalStructureOrthographic = state.orthographic
            guard renderer != nil else {
                rejectReciprocalEditor(reason: "Metal renderer unavailable.")
                return
            }
            guard scene.isCrystal, state.reciprocalEditorAvailable else {
                rejectReciprocalEditor()
                return
            }
            let (candidates, presentation) = editorLandmarks()
            guard !candidates.isEmpty,
                  let presentation,
                  validBZPresentation(presentation) else {
                rejectReciprocalEditor()
                return
            }
            lastEditKPathOnBZ = true
            reciprocalHoverCandidate = nil
            reciprocalHoverCursor = nil
            canvas.invalidateReciprocalAccessibilityFocus()
        } else if exitingReciprocalEdit {
            reciprocalHoverCandidate = nil
            reciprocalHoverCursor = nil
            canvas.invalidateReciprocalAccessibilityFocus()
            if window.firstResponder === canvas {
                window.makeFirstResponder(nil)
            }
            if let mode = reciprocalStructureDisplayMode {
                state.displayMode = mode
            }
            if let showBZ = reciprocalStructureShowBZ {
                state.showBrillouinZone = showBZ
            }
        }

        // k-path edit mode needs the BZ visible. Force it on BEFORE the state->scene
        // pushes below, so the scene receives true (we're inside the isSyncingState
        // guard, so the onChange from this assignment returns early at the guard).
        if state.editKPathOnBZ, !state.showBrillouinZone {
            state.showBrillouinZone = true
        }
        // White BZ-landmark crosses draw only while editing the k-path on the BZ;
        // the renderer keeps this non-persisted toggle in sync with the sidebar.
        renderer?.showBZLandmarks = state.editKPathOnBZ
        // k-path editing requires an orbitable 3D camera: in a 2D display mode the
        // renderer forces identity rotation + orthographic, so drag-to-orbit would show
        // no visible effect. On entering edit mode from a 2D mode, switch to ballStick so
        // the existing 2D<->3D reframe logic below restores a sensible 3D view.
        if state.editKPathOnBZ, state.displayMode.is2D {
            state.displayMode = .ballStick
        }

        let previousMode = scene.displayMode
        let requestedPerspective = exitingReciprocalEdit
            ? (reciprocalStructureCamera?.perspective ?? !state.orthographic)
            : !state.orthographic
        let projectionChanged = camera.perspective != requestedPerspective
        if previousMode != state.displayMode || projectionChanged {
            clearReciprocalHover()
            canvas.invalidateReciprocalAccessibilityFocus()
        }
        scene.displayMode = state.displayMode
        scene.atomScale = state.atomScale
        scene.bondRadius = state.bondRadius
        scene.showCellFrame = state.showCellFrame
        scene.showAxes = state.showAxes
        scene.showLabels = state.showLabels
        scene.showBondDistances = state.showBondDistances
        scene.showScaleIndicator = state.showScaleIndicator
        // User controls push state -> scene so the renderer reads the new value.
        // (showBrillouinZone is the renderer's source of truth via scene.* .)
        scene.showBrillouinZone = state.showBrillouinZone
        // Projection toggle: orthographic checked => perspective off. Bound to
        // the live render camera (the renderer reads camera.perspective).
        if camera.perspective != requestedPerspective {
            camera.perspective = requestedPerspective
        }
        // Hide-structure toggle: suppress atoms/bonds/polyhedra, keep frame/axes/BZ.
        scene.showStructure = state.showStructure
        // Multi-orbital cube: selecting an orbital swaps the renderer's scalarField
        // and updates the slider range. Preserve the current iso value where possible,
        // clamping it when the new orbital has a narrower value range.
        if !scene.multiOrbitalFields.isEmpty {
            let index = min(max(0, state.currentOrbital), scene.multiOrbitalFields.count - 1)
            let field = scene.multiOrbitalFields[index]
            scene.currentOrbital = index
            scene.scalarField = field
            state.currentOrbital = index
            state.orbitalCount = scene.multiOrbitalFields.count
            state.isoRange = field.minValue...field.maxValue
            state.isoLevel = min(field.maxValue, max(field.minValue, state.isoLevel))
        }
        // Isosurface: only the slider + toggle are meaningful when a field is
        // present, but writing the values unconditionally is harmless (the renderer
        // gates the draw on `scene.scalarField != nil`).
        scene.showIsoSurface = state.showIsoSurface
        scene.isoLevel = state.isoLevel
        // Fermi surface: written unconditionally; the renderer gates the draw on
        // `scene.fermiSurface != nil`.
        scene.showFermiSurface = state.showFermiSurface
        // Force arrows: only meaningful when a forceSet is present; the renderer
        // gates the draw on forceSet + showForces, so writing is unconditional.
        scene.showForces = state.showForces
        scene.forceScale = state.forceScale
        // Comparison displacement arrows are runtime-only renderer state (the
        // reference structure is never persisted); push the toggle through.
        renderer?.showDisplacementArrows = state.showComparisonArrows
        // MSAA sample count. Validated values only (1,2,4,8); the sidebar picker
        // can produce nothing else. Written unconditionally; the renderer gates
        // use on the value being > 1.
        scene.msaaSampleCount = state.msaaSampleCount
        // Color-plane overlay: written unconditionally; the renderer/visibility
        // gates the draw on `scene.grid2D != nil`.
        scene.showColorPlane = state.showColorPlane
        // Color-plane colormap + contour configuration: mirrored into the scene
        // here so they persist via StateStore; the renderer applies them to the
        // in-scene color-plane quad and 3D contour lines.
        scene.colorPlaneColormap = state.colorPlaneColormap
        scene.colorPlaneContourEnabled = state.colorPlaneContourEnabled
        scene.colorPlaneContourCount = min(20, max(2, state.colorPlaneContourCount))
        // Volume slices: mirror into the scene (capped at 3 in SideBarState).
        scene.volumeSlices = Array(state.volumeSlices.prefix(3))
        // Multiple iso specs: mirror into the scene (capped at 8 in SideBarState).
        scene.isoSurfaces = Array(state.isoSurfaces.prefix(8))
        // Display-only clip plane: only meaningful when a cell is present.
        scene.clipPlane = scene.cell != nil ? state.clipPlane : nil
        // Color-plane overlay: a 2D grid may coexist with the 3D structure. The
        // plane is now drawn as a textured quad in the Metal scene by the renderer
        // (gated on scene.showColorPlane), so it composites with the structure instead
        // of swapping the canvas.
        updateContentVisibility()
        if enteringReciprocalEdit, window.isVisible {
            window.makeFirstResponder(canvas)
        }
        scene.measurementMode = state.measurementMode
        // Scene-derived mirrors flow state <- scene purely to keep the sidebar
        // indicators in sync; guarded above against re-entrant onChange.
        state.isCrystal = scene.isCrystal
        // k-path: the edited route lives in the sidebar state; push it into the
        // scene (never regenerate, or a sidebar sync would clobber user edits).
        // Provenance and signature are owned by the sidebar state (user-edit
        // mutations set them; undo/reset/restore replace them wholesale), so copy
        // them through verbatim instead of recomputing from the geometry diff —
        // recomputing here would wrongly re-flag an undo-restored generated route
        // as user-edited.
        scene.kPathProvenance = state.kPathProvenance
        scene.kPathSignature = state.kPathSignature
        scene.kPathPoints = state.kPathPoints
        scene.kPathBreaks = state.kPathBreaks
        // A whole-route replacement (Default/undo/clear) bumps routeGeneration;
        // clear any stale node selection so an out-of-range index can't linger.
        // Single-node edits leave the generation untouched, so editing a selected
        // node keeps its highlight.
        if state.routeGeneration != lastRouteGeneration {
            lastRouteGeneration = state.routeGeneration
            selectedRouteNodeIndex = nil
            renderer?.selectedKPathNode = nil
            renderer2D?.selectedKPathNode = nil
        }
        // lighting + background — the renderer currently uses a fixed shader and
        // solid clear color (the richer shader is owned by another agent); we
        // mirror state into the scene here so the values persist via StateStore
        // and are ready the moment the renderer starts consuming them.
        scene.lighting = state.lighting
        scene.backgroundType = state.backgroundType
        scene.background = state.backgroundHex
        scene.backgroundBottom = state.backgroundBottomHex
        scene.backgroundImagePath = state.backgroundImagePath
        scene.anaglyphMode = state.anaglyphMode
        // ---- Tier-1 appearance mirrors (state -> scene) ----
        // All of these are plain value mirrors: the renderer reads them straight
        // off the scene, and StateStore persists them through Scene's Codable
        // conformance (whose custom decoder supplies the legacy defaults). They
        // are written unconditionally — each field's default reproduces the
        // pre-Tier-1 output exactly, so an untouched sidebar changes nothing.
        // Multi-light rig: empty = legacy single light. Capped at 6 sources to
        // match the renderer's fixed-size uniform block.
        scene.lights = Array(state.lights.prefix(MainWindowController.maxSceneLights))
        // H-bond criteria mirror here; the detected pair list is derived below
        // (after supercell/slab settle) so it always matches the displayed atoms.
        scene.hbondSettings = state.hbondSettings
        // Molecular surface: settings only. There is no scene-side mesh field —
        // the renderer builds and caches the mesh from these settings itself, so
        // the controller must not compute geometry here.
        scene.molecularSurfaceSettings = state.molecularSurfaceSettings
        // Color scheme + per-element overrides: the renderer resolves per-atom
        // colors/radii from these via ColorSchemes.
        scene.atomColorScheme = state.atomColorScheme
        scene.elementOverrides = state.elementOverrides
        // Unit-of-repetition: `.asymmetricUnit` is a display-time filter applied
        // by the renderer (no atom-set mutation here), so this is a pure mirror
        // even when the supercell is (1,1,1).
        scene.repetitionMode = state.repetitionMode
        scene.cellRodsEnabled = state.cellRodsEnabled
        scene.cellRodFactor = state.cellRodFactor
        scene.unicolorBonds = state.unicolorBonds
        scene.unicolorBondHex = state.unicolorBondHex
        scene.tessellationFactor = state.tessellationFactor
        let reciprocalPresentationBefore = reciprocalPresentationSignature(for: scene)
        // supercell — compare the (n1,n2,n3) tuple, not just total, so changing
        // replication DIRECTION (e.g. 2×1×1 → 1×2×1, same total) re-widen happens.
        let sc = SuperCell(n1: state.n1, n2: state.n2, n3: state.n3)
        // Snapshot the pre-change framing BEFORE any geometry mutation so the
        // center/ratio fixup below tracks the geometry the user actually sees.
        // Snapshotting outside the superCell branch (and applying the fixup
        // AFTER applySlab) lets a combined supercell+slab change frame the final
        // post-slab geometry, and a slab-only change — which also alters the
        // displayed set — trigger a reframe too. The isReloadingFrame guard at
        // the top of syncFromState already keeps playback/frame-slide from here.
        let oldRadius = scene.boundingSphereRadius()
        var superCellChanged = false
        if sc != scene.superCell {
            let previous = scene.superCell
            scene = scene.widenSuperCell(sc)
            superCellChanged = scene.superCell != previous
            if scene.superCell != sc {
                state.n1 = scene.superCell.n1
                state.n2 = scene.superCell.n2
                state.n3 = scene.superCell.n3
            }
        }
        // slab — build the Slab then run the scene through applySlab so the
        // atom set is actually filtered (Important #2 of the final review:
        // assigning scene.slab alone left slab/vacuum inert at runtime).
        let slab = state.slabEnabled
            ? Slab(planeA: Plane(h: state.slabA_h, k: state.slabA_k, l: state.slabA_l, distance: state.slabA_dist),
                   planeB: Plane(h: state.slabB_h, k: state.slabB_k, l: state.slabB_l, distance: state.slabB_dist))
            : nil
        let oldSlab = scene.slab
        if superCellChanged || scene.slab != slab {
            scene = scene.applySlab(slab)
        }
        let slabChanged = scene.slab != oldSlab
        if superCellChanged || slabChanged {
            // The displayed geometry changed: recenter on the new framing-sphere
            // centroid and scale the distance by the radius ratio. Preserve the
            // user's orbit quaternion exactly — only zoom/center drift is
            // corrected, no rotation/perspective jump. (applyCameraForNewScene-
            // IfNeeded() is intentionally NOT used: it rebuilds the camera from
            // scratch and would reset orientation.) Guard an empty pre-change
            // scene (oldRadius 0) with the new radius as a safe reference so the
            // ratio is 1 and we never divide by zero.
            let newCenter = scene.framingSphere().center
            let newRadius = scene.boundingSphereRadius()
            camera.center = newCenter
            let referenceRadius = oldRadius > 0 ? oldRadius : newRadius
            if referenceRadius > 0 {
                camera.distance *= newRadius / referenceRadius
            }
        }
        let reciprocalPresentationAfter = reciprocalPresentationSignature(for: scene)
        if (superCellChanged || slabChanged), reciprocalPresentationChanged(
            from: reciprocalPresentationBefore, to: reciprocalPresentationAfter) {
            clearReciprocalHover()
            canvas.invalidateReciprocalAccessibilityFocus()
        }
        syncCoordinationState(geometryChanged: superCellChanged || slabChanged)
        if superCellChanged || slabChanged {
            // Supercell/slab changes alter the displayed atom ordering and
            // invalidate any installed two-structure comparison. This path
            // renders later, so suppress the invalidation render.
            invalidateComparisonRequest(render: false)
            refreshAtomTable()
        }
        // Live-vacuum adjust for 2D slabs: the same slider doubles as the build
        // parameter and a live vacuum control. When the scene is a z-parallel 2D
        // slab and the slider value differs from the derived vacuum, apply it via
        // withVacuum. Defensive (the slider's onChange also routes through
        // onSurfaceVacuumChange); guards failures by mirroring the value back.
        if let currentVacuum = currentSlabVacuum, state.surfaceVacuum != currentVacuum {
            switch scene.withVacuum(state.surfaceVacuum) {
            case .success(let next):
                scene = next
                setNeedsRender()
                refreshAtomTable()
            case .failure:
                state.surfaceVacuum = currentVacuum
            }
        }
        // H-bond pair list: derived from the FINAL displayed atom set, so it runs
        // after supercell/slab/vacuum have settled and after scene.hbondSettings
        // was mirrored above.
        syncHbondPairs()
        // Reframe when crossing the 2D↔3D boundary — after supercell/slab
        // mutations so the camera fits the final geometry.
        if !exitingReciprocalEdit {
            reframeForDisplayMode(previous: previousMode)
        }
        if enteringReciprocalEdit {
            // Entry framing is deliberately one-shot. It runs after a possible
            // 2D->3D structure reframe and therefore preserves the final mode.
            guard frameReciprocalEditor() else {
                rejectReciprocalEditor()
                return
            }
            state.clearReciprocalEditorStatus()
        } else if projectionChanged && state.editKPathOnBZ {
            // Projection changes alter the distance needed to fit the BZ. Refit
            // once after applying the new projection, without changing rotation.
            guard frameReciprocalEditor() else {
                rejectReciprocalEditor()
                return
            }
        }
        if exitingReciprocalEdit {
            if let reciprocalStructureCamera {
                camera = reciprocalStructureCamera
                // Keep the sidebar projection mirror aligned with the restored
                // camera while the existing sync guard is active.
                state.orthographic = !reciprocalStructureCamera.perspective
            }
            scene.camera = camera
            reciprocalStructureCamera = nil
            reciprocalStructureDisplayMode = nil
            reciprocalStructureShowBZ = nil
            reciprocalStructureOrthographic = nil
            lastEditKPathOnBZ = false
        } else if !state.editKPathOnBZ {
            lastEditKPathOnBZ = false
            reciprocalStructureCamera = nil
            reciprocalStructureDisplayMode = nil
            reciprocalStructureShowBZ = nil
            reciprocalStructureOrthographic = nil
        }
        if standardCrystalViewAvailabilityNeedsRefresh {
            refreshStandardCrystalViewAvailability()
        }
        // background clear color (solid top color today; gradient rendering is
        // pending on the shader work).
        if let c = colorFromHex(state.backgroundHex) {
            renderer?.background = MTLClearColor(red: c.r, green: c.g, blue: c.b, alpha: 1)
        }
        // Playback timer follows the Play/Pause toggle: started on play,
        // torn down on pause or when not animating at all.
        if state.isPlaying && playTimer == nil { startPlayback() }
        if !state.isPlaying && playTimer != nil { stopPlayback() }
        // Trajectory-trail overlay follows its toggle. refreshTrajectoryTrails()
        // handles both the on (load frames, publish strip) and off (disable
        // renderer flag) cases, so just drive it whenever state and renderer
        // disagree.
        if state.showTrajectoryTrails != renderer?.showTrajectoryTrails {
            refreshTrajectoryTrails()
        }
        // Trajectory-centroid alignment follows its toggle. When turned on, load
        // and cache the aligned frames and immediately reload the current frame so
        // the displayed trajectory is aligned; when turned off, clear the cache
        // and reload to restore the original coordinates.
        if state.alignTrajectory {
            if alignedFrames == nil { refreshAlignedFrames() }
        } else if alignedFrames != nil {
            alignedFrames = nil
            reloadFrame(state.frameIndex)
        }
        // Electronic-structure graph interaction (energy window, Fermi shift) is
        // view-only state -> push it to the grapher views and recompute readouts.
        if state.electronicStructureEnabled {
            updateElectronicStructureGraphs()
            rebuildBandSurface()
        }
        // Powder XRD is cheap (a few ms) and gated on isCrystal internally, so it
        // recomputes on every sidebar/scene change without a debounce.
        updatePowderXRD()
        setNeedsRender()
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
