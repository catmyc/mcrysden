import simd

/// Everything besides the file that shapes a frame of an animation. A frame looks the same whether
/// it was built ahead on a background thread, on demand, or for an exported movie.
struct FrameRecipe: Equatable {
    var superCell = SuperCell()
    var slab: Slab?
    var bondFactor = Scene.defaultBondFactor
    var hbondSettings = HbondSettings()
    /// Point that the centroid of every frame is moved to, or nil to leave the atoms in place.
    var alignedCenter: SIMD3<Float>?
    /// The symmetry search takes far longer than the rest, so frames normally come without it.
    var includesSymmetry = false

    func build(_ loaded: LoadedScene, frame index: Int) -> AnimationFrame {
        var scene = Scene(loaded: loaded, analyzeSymmetry: includesSymmetry)
        if let alignedCenter { scene.moveCentroid(to: alignedCenter) }
        if bondFactor != scene.bondFactor { scene = scene.withBondFactor(bondFactor) }
        scene = scene.widenSuperCell(superCell)
        if let slab { scene = scene.applySlab(slab) }
        scene.currentFrame = index
        scene.hbondSettings = hbondSettings
        if hbondSettings.enabled { scene.hbondPairs = HbondAnalysis.detect(scene: scene) }
        return AnimationFrame(scene: scene, symmetryInput: loaded.symmetryInputCompleteness)
    }
}

/// One frame with its geometry in its final form.
struct AnimationFrame {
    var scene: Scene
    /// Kept for the symmetry search that follows once the user stays on this frame.
    let symmetryInput: SymmetryInputCompleteness

    /// Rough size in memory. Arrays with the same content usually share their storage.
    var byteCount: Int {
        let atomCount = scene.atoms.count + (scene.superCell.total > 1 ? scene.baseAtoms.count : 0)
        var bytes = atomCount * MemoryLayout<Atom>.stride + scene.bonds.count * MemoryLayout<Bond>.stride
        let orbitals = scene.multiOrbitalFields.isEmpty ? [scene.scalarField].compactMap { $0 } : scene.multiOrbitalFields
        for field in orbitals { bytes += field.values.count * MemoryLayout<Float>.stride }
        return bytes
    }
}

extension Scene {
    /// Moves all atoms of a freshly loaded frame so that their centroid lies at `center`. The base
    /// atoms move too, because the supercell is always built from them.
    fileprivate mutating func moveCentroid(to center: SIMD3<Float>) {
        guard let centroid = FrameMetrics.centroid(baseAtoms.map(\.coord)) else { return }
        let shift = center - centroid
        for index in baseAtoms.indices { baseAtoms[index].coord += shift }
        atoms = baseAtoms
        // Volume data lies around the atoms, so it moves with them.
        scalarField = scalarField?.moved(by: shift)
        multiOrbitalFields = multiOrbitalFields.map { $0.moved(by: shift) }
        grid2D = grid2D?.moved(by: shift)
    }

    /// Finds the symmetry of a frame that was built without it and, unless the user edited the path
    /// through the Brillouin zone, the path that belongs to that symmetry.
    mutating func findSymmetry(input: SymmetryInputCompleteness) {
        crystalSymmetry = CrystalSymmetryAnalyzer.analyze(cell: cell, atoms: baseAtoms, isCrystal: isCrystal,
                                                          periodicDim: periodicDim, inputCompleteness: input)
        if isCrystal, let cell, kPathProvenance == .generated { installCanonicalPath(cell: cell) }
    }

    /// Takes over how `previous` looks, for a frame that replaces it. The geometry stays that of the
    /// new frame. Selection and measurement are not carried over: they belong to one frame.
    mutating func continueView(of previous: Scene, orbital: Int) {
        let firstLevel = isoLevel
        adoptAppearance(from: previous)
        if previous.scalarField == nil { isoLevel = firstLevel }
        measurementMode = previous.measurementMode
        // A generated route belongs to the new frame's own symmetry, an edited one to the user.
        transferKPathAcrossGeometryChange(from: previous)
        if crystalSymmetry == nil, previous.kPathProvenance == .generated, let cell, let oldCell = previous.cell {
            // The frame's own path follows once its symmetry is known. Until then keep the old one
            // at the same place in reciprocal space.
            kPathPoints = Self.remapKPathPoints(previous.kPathPoints, from: oldCell, to: cell) ?? []
            kPathBreaks = kPathPoints.isEmpty ? [] : previous.kPathBreaks
            kPathSignature = kPathPoints.isEmpty ? nil : previous.kPathSignature
        }
        showOrbital(orbital)
    }

    /// Shows orbital `index` of a file with several of them, and keeps the iso level inside the
    /// range of the shown field.
    mutating func showOrbital(_ index: Int) {
        if !multiOrbitalFields.isEmpty {
            currentOrbital = min(max(0, index), multiOrbitalFields.count - 1)
            scalarField = multiOrbitalFields[currentOrbital]
        }
        if let scalarField {
            isoLevel = min(scalarField.maxValue, max(scalarField.minValue, isoLevel))
        }
    }
}

private extension ScalarField {
    func moved(by shift: SIMD3<Float>) -> ScalarField {
        ScalarField(nx: nx, ny: ny, nz: nz, origin: origin + shift, vec: vec, values: values,
                    minValue: minValue, maxValue: maxValue)
    }
}

private extension Grid2D {
    func moved(by shift: SIMD3<Float>) -> Grid2D {
        Grid2D(cols: cols, rows: rows, origin: origin + shift, vec: vec, values: values,
               minValue: minValue, maxValue: maxValue, ident: ident)
    }
}
