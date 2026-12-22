import AppKit
import MetalKit
import simd
import SwiftUI
import UniformTypeIdentifiers

/// Cell basis, deformation, cluster cutting and surface building.
extension MainWindowController {
    /// Refresh the runtime-only basis-transform availability + help text from the
    /// current scene's symmetry analysis and the active cell representation. Called
    /// from `installScene` after `syncFromScene`, so the sidebar's structure-tools
    /// availability mirrors the just-installed scene.
    func refreshBasisTransformAvailability() {
        let sym = scene.crystalSymmetry?.symmetry
        let is3D = scene.isCrystal && scene.periodicDim == 3 && scene.cell != nil && !scene.atoms.isEmpty
        let primAvail = is3D && (sym?.primitiveStructure.atomCount ?? 0) < scene.atoms.count
        let convAvail = is3D && sym != nil && currentCellRepresentation != .conventional
        state.applyBasisTransformAvailability(
            primitive: primAvail || (is3D && sym != nil && currentCellRepresentation == .conventional),
            conventional: convAvail,
            help: is3D && sym == nil ? (scene.crystalSymmetry?.reasonDescription ?? "symmetry analysis unavailable") : "",
            representation: currentCellRepresentation)
    }

    /// Apply a primitive/conventional basis transform, or restore the input cell.
    func applyBasisTransform(_ representation: CellRepresentation) {
        guard representation != currentCellRepresentation else { return }
        if representation == .input {
            // Session-only transform: restore by re-parsing the source file.
            if sourceURL != nil {
                revertToSource()
            } else {
                state.setStructureToolsStatus("No source file to revert to.")
            }
            return
        }
        guard representation != currentCellRepresentation else { return }
        switch scene.transformed(to: representation) {
        case .success(let next):
            var next = next
            next.transferKPathAcrossGeometryChange(from: scene)
            currentCellRepresentation = representation
            installScene(next, frameIndex: 0, frameCount: 1)
            state.setStructureToolsStatus("Converted to \(representation.label): \(next.atoms.count) atoms")
        case .failure(let error):
            state.setStructureToolsStatus(error.description)
        }
    }

    /// Apply the 3x3 elastic deformation matrix to the cell.
    func applyDeformation() {
        guard state.deformationMatrix.count == 9 else {
            state.setStructureToolsStatus("Deformation matrix must have 9 elements.")
            return
        }
        let rows = [
            SIMD3<Float>(state.deformationMatrix[0], state.deformationMatrix[1], state.deformationMatrix[2]),
            SIMD3<Float>(state.deformationMatrix[3], state.deformationMatrix[4], state.deformationMatrix[5]),
            SIMD3<Float>(state.deformationMatrix[6], state.deformationMatrix[7], state.deformationMatrix[8]),
        ]
        switch scene.deformed(byRows: rows) {
        case .success(let next):
            var next = next
            next.transferKPathAcrossGeometryChange(from: scene)
            installScene(next, frameIndex: 0, frameCount: 1)
            state.setStructureToolsStatus("Cell deformed: \(next.atoms.count) atoms")
        case .failure(let error):
            state.setStructureToolsStatus(error.description)
        }
    }

    /// Cut a finite cluster of atoms within `clusterRadius` of `clusterCenter`.
    func cutCluster() {
        switch scene.cutCluster(center: state.clusterCenter, radius: state.clusterRadius) {
        case .success(let next):
            installScene(next, frameIndex: 0, frameCount: 1)
            state.setStructureToolsStatus("Cluster cut: \(next.atoms.count) atoms")
        case .failure(let error):
            state.setStructureToolsStatus(error.description)
        }
    }

    /// Build a Miller-index surface cell with termination selection + vacuum.
    func buildSurfaceCell() {
        guard state.surfaceBuilderAvailable else {
            state.setSurfaceStatus("Surface builder requires a 3D periodic crystal.",
                                  terminationOptions: 0, termination: 0)
            return
        }
        let request = SurfaceCellRequest(
            h: min(8, max(-8, state.surfaceH)),
            k: min(8, max(-8, state.surfaceK)),
            l: min(8, max(-8, state.surfaceL)),
            layers: min(100, max(1, state.surfaceLayers)),
            vacuum: min(50, max(0, state.surfaceVacuum)),
            termination: max(0, state.surfaceTermination),
            stackCount: min(10, max(1, state.surfaceStackCount))
        )
        switch scene.buildSurfaceCellWithInfo(request: request) {
        case .success(let built):
            let (next, info) = built
            installScene(next, frameIndex: 0, frameCount: 1)
            let options = max(0, info.planeCount - request.layers + 1)
            let termination = options > 0 ? min(state.surfaceTermination, options - 1) : 0
            let vacuum = max(0, (next.cell?.cLength ?? request.vacuum) - info.slabExtent)
            state.setSurfaceStatus("Slab (\(request.h) \(request.k) \(request.l)): \(next.atoms.count) atoms, \(info.planeCount) planes, vacuum \(String(format: "%.2f", vacuum)) Å",
                                 terminationOptions: options, termination: termination)
        case .failure(let error):
            state.setSurfaceStatus(error.description, terminationOptions: 0, termination: 0)
        }
    }

    /// Vacuum thickness (c length minus slab extent) of the current scene when it
    /// is a z-parallel 2D slab; nil otherwise. The sidebar's vacuum slider and the
    /// live-vacuum mirrors compare against this derived value, not the c length.
    var currentSlabVacuum: Float? {
        guard scene.periodicDim == 2, let cell = scene.cell,
              let extent = scene.surfaceSlabExtent else { return nil }
        return cell.cLength - extent
    }

    /// Live vacuum adjust for the current 2D slab via the build slider. Lightweight
    /// (no full reinstall): just swaps the scene's c length, re-renders, and refresh
    /// the atom table. No-op unless the scene is a z-parallel 2D slab.
    func surfaceVacuumDidChange() {
        guard let currentVacuum = currentSlabVacuum else { return }
        guard state.surfaceVacuum != currentVacuum else { return }
        switch scene.withVacuum(state.surfaceVacuum) {
        case .success(let next):
            scene = next
            setNeedsRender()
            refreshAtomTable()
        case .failure:
            state.surfaceVacuum = currentVacuum
        }
    }

    /// Right-drag slab distance adjust on plane A. Mirrors the new distance into
    /// `state` (single source of truth) and re-runs the slab filter on the scene
    /// so atoms are actually culled. Guarded against onChange recursion: we set
    /// the state field under `isSyncingState` so the synchronous onChange ->
    /// syncFromState does not re-enter, then apply the slab directly.
    func adjustSlabPlaneA(by delta: Float) {
        guard scene.slab != nil else { return }
        let reciprocalPresentationBefore = reciprocalPresentationSignature(for: scene)
        let oldSlab = scene.slab
        isSyncingState = true
        state.slabA_dist += delta
        isSyncingState = false
        let slab = Slab(planeA: Plane(h: state.slabA_h, k: state.slabA_k, l: state.slabA_l, distance: state.slabA_dist),
                        planeB: Plane(h: state.slabB_h, k: state.slabB_k, l: state.slabB_l, distance: state.slabB_dist))
        scene = scene.applySlab(slab)
        let slabChanged = scene.slab != oldSlab
        let reciprocalPresentationAfter = reciprocalPresentationSignature(for: scene)
        if slabChanged, reciprocalPresentationChanged(from: reciprocalPresentationBefore,
                                                       to: reciprocalPresentationAfter) {
            clearReciprocalHover()
            canvas.invalidateReciprocalAccessibilityFocus()
        }
        // A direct slab drag changes the displayed atom set, invalidating
        // any installed two-structure comparison. This path renders later, so
        // suppress the invalidation render.
        invalidateComparisonRequest(render: false)
        coordinationGeometryDidChange()
        refreshAtomTable()
        setNeedsRender()
    }
}
