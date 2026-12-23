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
        let symmetry = scene.crystalSymmetry?.symmetry
        let is3D = scene.isCrystal && scene.periodicDim == 3 && scene.cell != nil && !scene.atoms.isEmpty
        let isConventional = currentCellRepresentation == .conventional
        let hasSmallerCell = (symmetry?.primitiveStructure.atomCount ?? 0) < scene.atoms.count
        let primitive = is3D && (hasSmallerCell || (symmetry != nil && isConventional))
        let conventional = is3D && symmetry != nil && !isConventional
        var help = ""
        if is3D && symmetry == nil {
            help = scene.crystalSymmetry?.reasonDescription ?? "symmetry analysis unavailable"
        }
        // Runs for every frame of a playback, so leave the sidebar alone when nothing changed.
        guard state.primitiveTransformAvailable != primitive || state.conventionalTransformAvailable != conventional
                || state.basisTransformHelp != help || state.cellRepresentation != currentCellRepresentation else { return }
        state.applyBasisTransformAvailability(primitive: primitive, conventional: conventional, help: help,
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

    /// Vacuum thickness (length of c minus the extent of the atoms) of a two-dimensional slab whose
    /// c axis points along z; nil for anything else.
    static func slabVacuum(of scene: Scene) -> Float? {
        guard scene.periodicDim == 2, let cell = scene.cell,
              let extent = scene.surfaceSlabExtent else { return nil }
        return cell.cLength - extent
    }

    /// The slider writes `state.surfaceVacuum`, and the sync applies it to a displayed slab.
    func surfaceVacuumDidChange() {
        syncFromState()
    }

    /// Moves plane A of the slab, for a right-drag in the viewport.
    func adjustSlabPlaneA(by delta: Float) {
        guard scene.slab != nil, delta.isFinite, delta != 0 else { return }
        let view = camera
        state.slabA_dist += delta   // The sync cuts the atoms again.
        // The sync centres the view on the atoms that are left. While dragging, that would move the
        // picture under the pointer.
        camera = view
        setNeedsRender()
    }
}
