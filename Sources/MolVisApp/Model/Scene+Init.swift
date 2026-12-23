import Foundation
import simd
import MolEnvParse

extension Scene {
    /// Compute a distance / angle / dihedral from selected atoms.
    /// pick order matters: angle uses the middle atom as vertex; dihedral is
    /// signed by the plane normals of (a,b,c) and (b,c,d).
    static func computeMeasurement(mode: MeasurementMode, atoms: [Atom], selected: [Int],
                                   cell: Cell? = nil, periodicDim: Int = 0) -> MeasurementResult? {
        guard mode != .none, selected.count == mode.selectionCap,
              selected.allSatisfy({ $0 >= 0 && $0 < atoms.count }) else { return nil }
        let sel = selected.map { atoms[$0].coord }
        guard sel.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }) else { return nil }
        var value: Float = 0
        switch mode {
        case .distance:
            if let cell = cell {
                guard let d = PeriodicGeometry.minimumImageDistance(from: sel[0], to: sel[1],
                                                                      cell: cell, periodicDim: periodicDim) else { return nil }
                value = d
            } else {
                value = length(sel[1] - sel[0])
            }
        case .angle:
            if let cell = cell, cell.isFinite, periodicDim > 0 {
                guard let angle = PeriodicGeometry.minimumImageAngle(
                    a: sel[0], b: sel[1], c: sel[2],
                    cell: cell, periodicDim: periodicDim) else { return nil }
                value = angle
            } else {
                let d0 = sel[0] - sel[1], d2 = sel[2] - sel[1]
                guard length(d0) > 1e-8, length(d2) > 1e-8 else { return nil }
                let v0 = normalize(d0), v2 = normalize(d2)
                value = acos(min(max(dot(v0, v2), -1), 1)) * 180 / .pi
            }
        case .dihedral:
            if let cell = cell, cell.isFinite, periodicDim > 0 {
                guard let dihedral = PeriodicGeometry.minimumImageDihedral(
                    a: sel[0], b: sel[1], c: sel[2], d: sel[3],
                    cell: cell, periodicDim: periodicDim) else { return nil }
                value = dihedral
            } else {
                let d0 = sel[0] - sel[1], d1 = sel[1] - sel[2], d2 = sel[2] - sel[3]
                guard length(d0) > 1e-8, length(d1) > 1e-8, length(d2) > 1e-8 else { return nil }
                let ba = normalize(d0), cb = normalize(d1), dc = normalize(d2)
                let n1 = cross(ba, cb), n2 = cross(cb, dc)
                guard length(n1) > 1e-8, length(n2) > 1e-8 else { return nil }
                value = acos(min(max(dot(normalize(n1), normalize(n2)), -1), 1)) * 180 / .pi
            }
        case .none:
            return nil
        }
        guard value.isFinite else { return nil }
        let idxStr = selected.map { "\($0 + 1)" }.joined(separator: "-")
        let unit = (mode == .distance) ? "Å" : "°"
        let summary = "\(mode.label) (\(idxStr)): \(String(format: mode == .distance ? "%.3f" : "%.1f", value)) \(unit)"
        return MeasurementResult(mode: mode, atomIndices: selected, value: value, summary: summary)
    }

    /// Works the measurement out from the current positions of the selected atoms.
    mutating func measureAgain() {
        measurementResult = Self.computeMeasurement(mode: measurementMode, atoms: atoms, selected: selectedAtoms,
                                                    cell: cell, periodicDim: periodicDim)
    }

    /// - Parameter analyzeSymmetry: Pass false for a frame of an animation. The search for the space
    ///   group can take longer than everything else together, so the window does it only once the
    ///   user stays on a frame.
    init(loaded: LoadedScene, displayMode: DisplayMode = .ballStick, analyzeSymmetry: Bool = true) {
        self.atoms = loaded.atoms
        self.bonds = loaded.bonds
        self.bondProblem = loaded.bondProblem
        self.notices = loaded.notices
        self.cell = loaded.cell
        self.title = loaded.title
        self.displayMode = displayMode
        self.isCrystal = loaded.isCrystal
        self.periodicDim = loaded.periodicDim
        self.scalarField = loaded.scalarField
        self.isoLevel = loaded.scalarField?.firstLevel ?? 0
        self.fermiSurface = loaded.fermiSurface
        self.bandStructure = loaded.bandStructure
        self.densityOfStates = loaded.densityOfStates
        self.grid2D = loaded.grid2D
        // The Fermi level cuts the bands of a layer in lines. Drawn as a surface they are walls along
        // the third axis, which the first view looks along, so show the bands over the plane instead.
        if let fermiSurface, bandStructure == nil {
            bandSurface = try? BXSFBandSurface.build(from: fermiSurface, cell: cell)
        }
        // Forces/energy/stress parsed from a QE output (final SCF iteration);
        // nil for non-QE files. `loaded.atoms[i].force` already carries per-atom
        // arrows aligned by the printed index below.
        self.forceSet = loaded.forceSet
        // Multi-orbital cube files: retain every orbital grid so the user can
        // switch between them. `scalarField` above is already the first orbital.
        self.multiOrbitalFields = loaded.multiOrbitalFields
        self.baseAtoms = loaded.atoms
        self.baseBonds = loaded.bonds
        // Seed the editable k-path with the generated high-symmetry default for
        // crystals; molecules keep an empty route. Edited by the k-path editor.
        // The path is generated from the symmetry analysis (which runs below),
        // so we defer generation to `installCanonicalPath(for:)`.
        self.kPathPoints = []
        self.kPathBreaks = []
        self.kPathProvenance = .generated
        self.kPathSignature = nil
        guard analyzeSymmetry else { return }
        self.crystalSymmetry = CrystalSymmetryAnalyzer.analyze(
            cell: loaded.cell,
            atoms: loaded.atoms,
            isCrystal: loaded.isCrystal,
            periodicDim: loaded.periodicDim,
            inputCompleteness: loaded.symmetryInputCompleteness
        )
        // Install the canonical path from the just-computed symmetry analysis.
        if loaded.isCrystal, let cell = loaded.cell {
            self.installCanonicalPath(cell: cell)
        }
    }

    /// Install the canonical high-symmetry path for the current symmetry.
    /// Maps the path from the standardized reciprocal basis to the input-cell
    /// reciprocal basis. Sets the provenance to `.generated` and records the
    /// structure signature so future operations can detect when regeneration
    /// is needed. No-op when symmetry is unavailable.
    mutating func installCanonicalPath(cell: Cell) {
        guard let symmetry = crystalSymmetry?.symmetry else {
            kPathPoints = []
            kPathBreaks = []
            kPathProvenance = .generated
            kPathSignature = nil
            return
        }
        let canonical = CanonicalPathGenerator.generate(for: symmetry)
        let mapped = CanonicalPathGenerator.mapToInputReciprocal(canonical,
                                                                  symmetry: symmetry,
                                                                  inputCell: cell)
        kPathPoints = mapped.kPoints
        kPathBreaks = mapped.breaks
        kPathProvenance = .generated
        kPathSignature = CanonicalPathGenerator.structureSignature(for: crystalSymmetry?.symmetry)
    }

    /// Transfer a route from a scene that is being replaced by a freshly parsed
    /// structure/frame.  A freshly parsed `Scene` has already generated its own
    /// canonical route in its *current input reciprocal basis*, so generated
    /// routes deliberately stay here rather than copying stale fractional values
    /// from the old frame.  This covers both a real structure change and a pure
    /// physical rotation of the input cell (which leaves the standardized
    /// signature unchanged but changes the meaning of fractional coordinates).
    ///
    /// A user route is data, not a request to regenerate.  When both input cells
    /// provide finite, invertible reciprocal bases, preserve each point's
    /// Cartesian reciprocal position by mapping old fractional coordinates into
    /// the new basis.  If that mathematics is unavailable (e.g. a malformed or
    /// non-periodic replacement), preserve the exact stored fractional route
    /// instead of dropping or inventing a route.  The latter is the explicit
    /// non-destructive fallback policy.
    mutating func transferKPathAcrossGeometryChange(from previous: Scene) {
        guard previous.kPathProvenance == .userEdited else {
            // `self` is the freshly parsed scene. Its generated points, breaks,
            // and signature are authoritative for the current geometry.
            return
        }

        if let oldCell = previous.cell, let newCell = cell,
           let remapped = Self.remapKPathPoints(previous.kPathPoints,
                                                 from: oldCell, to: newCell) {
            kPathPoints = remapped
        } else {
            // See the method documentation: no valid old/new reciprocal mapping
            // means preserve the user's literal coordinates unchanged.
            kPathPoints = previous.kPathPoints
        }
        kPathBreaks = previous.kPathBreaks
        kPathProvenance = .userEdited
        // A structure signature describes a generated route only. Never carry a
        // stale generated signature onto a user-edited route.
        kPathSignature = nil
    }

    /// Map route coordinates from one input reciprocal basis to another while
    /// retaining Cartesian reciprocal positions. Returns nil when either basis
    /// is unusable or any coordinate would become non-finite; callers use the
    /// documented non-destructive literal-coordinate fallback in that case.
    static func remapKPathPoints(_ points: [KPoint], from oldCell: Cell,
                                 to newCell: Cell) -> [KPoint]? {
        guard points.allSatisfy({ $0.frac.x.isFinite && $0.frac.y.isFinite && $0.frac.z.isFinite }) else {
            return nil
        }
        guard let basesMatch = inputReciprocalBasesMatch(oldCell, newCell) else {
            return nil
        }
        // Avoid a needless inverse/multiply round trip (and the associated tiny
        // Float drift) when atom positions changed but the input basis did not.
        guard !basesMatch else { return points }

        let oldReciprocal = oldCell.reciprocalVectors
        let newReciprocal = newCell.reciprocalVectors
        var result: [KPoint] = []
        result.reserveCapacity(points.count)
        for point in points {
            let cartesian = BrillouinZone.cartesianFromFractional(point.frac,
                                                                    reciprocal: oldReciprocal)
            guard cartesian.x.isFinite, cartesian.y.isFinite, cartesian.z.isFinite,
                  let fractional = BrillouinZone.fractionalFromCartesian(cartesian,
                                                                          reciprocal: newReciprocal) else {
                return nil
            }
            result.append(KPoint(fractional, point.label))
        }
        return result
    }

    /// Whether two direct input cells induce the same reciprocal basis. A nil
    /// result means at least one basis is non-finite or singular, so it is not
    /// safe to make a coordinate-space assertion about them.
    static func inputReciprocalBasesMatch(_ lhs: Cell, _ rhs: Cell,
                                          relativeTolerance: Float = 1e-5) -> Bool? {
        let left = lhs.reciprocalVectors
        let right = rhs.reciprocalVectors
        let leftMatrix = simd_float3x3(columns: (left.a, left.b, left.c))
        let rightMatrix = simd_float3x3(columns: (right.a, right.b, right.c))
        guard BrillouinZone.isFiniteInvertible(leftMatrix),
              BrillouinZone.isFiniteInvertible(rightMatrix) else {
            return nil
        }
        for (a, b) in [(left.a, right.a), (left.b, right.b), (left.c, right.c)] {
            let scale = max(length(a), length(b))
            guard scale.isFinite, scale > 0, length(a - b) <= relativeTolerance * scale else {
                return false
            }
        }
        return true
    }

    /// Displayed-atom limit; larger supercells are refused and leave the scene unchanged.
    /// Bonds are found for structures of up to the same size.
    static let superCellAtomCap = Int(MOLENV_BOND_ATOM_LIMIT)

    func widenSuperCell(_ sc: SuperCell) -> Scene {
        guard let cell else { return self }
        // Overflow-safe, positive supercell product: a raw n1*n2*n3 wraps on
        // overflow (silently passing the cap check) and a zero/negative factor is
        // nonsensical. Refuse (returning self) rather than expand.
        guard let total = Scene.positiveProduct(sc.n1, sc.n2, sc.n3) else { return self }
        // When reducing to (1,1,1) restore the pristine base set. If there is NO
        // pristine set (manual scene, baseAtoms empty) keep the current atoms so
        // the identity operation does not wipe a hand-built structure.
        if total <= 1 {
            var out = self
            // An existing base atom snapshot is the sentinel for a pristine
            // geometry. Its bond snapshot may intentionally be empty, so do not
            // use bond emptiness to decide whether it is present.
            let hasBaseSnapshot = !baseAtoms.isEmpty
            out.atoms = hasBaseSnapshot ? baseAtoms : atoms
            if hasBaseSnapshot {
                out.bonds = baseBonds
                // Without bonds, say why; an empty snapshot itself is kept.
                out.bondProblem = baseBonds.isEmpty
                    ? Self.findBonds(baseAtoms, cell: cell, isCrystal: isCrystal,
                                     periodicDim: periodicDim, factor: bondFactor).problem
                    : nil
            }
            out.preslabAtoms = out.atoms
            out.superCell = SuperCell()
            // Shrinking to (1,1,1) restores the base atom set; selection indices into
            // the previous (widened) set are now stale. Leave them only when the set
            // is genuinely unchanged (a hand-built scene snaps back to `atoms`).
            if out.atoms != atoms {
                out.selectedAtoms = []
                out.measurementResult = nil
            }
            // Shrinking to (1,1,1) restores the base atom set but keeps the base
            // cell and its reciprocal structure. Both generated and user-edited
            // paths remain valid — no mutation needed.
            return out
        }
        // Always expand from the base atoms so the operation is idempotent
        // and reversible: calling widen(2) → widen(1) returns the original.
        let src = baseAtoms.isEmpty ? atoms : baseAtoms
        let projected = total.multipliedReportingOverflow(by: src.count)
        if projected.overflow || projected.partialValue > Scene.superCellAtomCap {
            print("[mcrysden] warning: supercell \(sc.n1)×\(sc.n2)×\(sc.n3) would exceed \(Scene.superCellAtomCap) atom cap (\(total)×\(src.count)); refused")
            return self
        }
        // 1D/2D structures replicate only along their periodic axes. Expanding a
        // non-periodic axis (e.g. n3 > 1 for a 2D slab whose c is a vacuum gap)
        // produces physically invalid replicas. Refuse any factor > 1 along a
        // non-periodic dimension. Periodic axes: a = n1 for dim 1; a,b = n1,n2
        // for dim 2. The (1,1,1) shrink path and cap checks above are untouched.
        if periodicDim < 3 {
            if periodicDim == 1 {
                if sc.n2 > 1 || sc.n3 > 1 {
                    print("[mcrysden] warning: supercell \(sc.n1)×\(sc.n2)×\(sc.n3) refused for a 1D structure: only n1 may exceed 1")
                    return self
                }
            } else if periodicDim == 2 {
                if sc.n3 > 1 {
                    print("[mcrysden] warning: supercell \(sc.n1)×\(sc.n2)×\(sc.n3) refused for a 2D structure: only n1 and n2 may exceed 1")
                    return self
                }
            }
        }
        var newAtoms: [Atom] = []
        newAtoms.reserveCapacity(projected.partialValue)
        for i in 0..<sc.n1 { for j in 0..<sc.n2 { for k in 0..<sc.n3 {
            let t = cell.a * Float(i) + cell.b * Float(j) + cell.c * Float(k)
            for a in src {
                // Each supercell replica carries the same force as its base atom
                // (physically periodic), so arrows repeat correctly across the cell.
                newAtoms.append(Atom(coord: a.coord + t, atomicNumber: a.atomicNumber,
                                     label: a.label, force: a.force))
            }
        }}}
        var out = self
        out.atoms = newAtoms
        // Bond against the finite displayed supercell, not the primitive cell.
        // Otherwise every translated copy is compared through the primitive
        // minimum image and produces duplicate/phantom cross-image matches.
        let bondCell = Self.bondCell(cell, superCell: sc, periodicDim: periodicDim)
        out.setBonds(Self.findBonds(newAtoms, cell: bondCell, isCrystal: true, periodicDim: periodicDim,
                                    factor: bondFactor))
        out.preslabAtoms = newAtoms    // snapshot for `applySlab`
        out.superCell = sc
        // For a hand-built scene (no pristine base yet), snapshot the pre-expansion
        // source atoms/bonds as the base so shrinking back (widen 1,1,1) recovers the
        // original instead of being stuck on the widened set.
        if baseAtoms.isEmpty {
            out.baseAtoms = src
            out.baseBonds = self.bonds
        }
        // Atom set was rebuilt; any selected indices and the locked measurement now
        // point at the wrong atoms.
        out.selectedAtoms = []
        out.measurementResult = nil
        // Supercell widening replicates atoms but keeps the base cell and its
        // reciprocal structure unchanged. The input-cell reciprocal basis is the
        // same, so BOTH generated and user-edited paths remain valid. No path
        // mutation is needed — generated paths stay generated, user paths stay
        // user-edited. (This is the key lifecycle invariant: display-only
        // replication must not destroy user-edited routes.)
        return out
    }

    func applySlab(_ slab: Slab?) -> Scene {
        // No-op: clearing a slab that isn't applied. Avoids an O(n) rebond every
        // frame when the controller re-runs applySlab(nil) on an unslabbed scene.
        if slab == nil && self.slab == nil { return self }
        guard let slab else {
            // Removing the slab — restore the full pre-slab atom set.
            var s = self
            s.atoms = preslabAtoms.isEmpty ? s.atoms : preslabAtoms
            if let c = s.cell {
                let bondCell = Self.bondCell(c, superCell: s.superCell, periodicDim: s.periodicDim)
                s.setBonds(Self.findBonds(s.atoms, cell: bondCell,
                                          isCrystal: s.isCrystal, periodicDim: s.periodicDim,
                                          factor: s.bondFactor))
            } else { s.setBonds(BondSearch()) }
            s.slab = nil
            // Restoring the pre-slab set invalidates indices into the filtered set;
            // leave selection untouched only when the set is genuinely unchanged.
            if s.atoms != atoms {
                s.selectedAtoms = []
                s.measurementResult = nil
            }
            return s
        }
        // A slab needs a unit cell to filter in; a molecule (no cell) can't be slabbed.
        // Refuse rather than fall into the remove-slab branch and wipe the bonds.
        guard let cell else { return self }
        let nA = SIMD3(Float(slab.planeA.h), Float(slab.planeA.k), Float(slab.planeA.l))
        let nB = SIMD3(Float(slab.planeB.h), Float(slab.planeB.k), Float(slab.planeB.l))
        let dA = slab.planeA.distance
        let dB = slab.planeB.distance
        // Filter from the pre-slab (widened) set so that changing the slab
        // distance does not compound on a previous slab result.
        let src = preslabAtoms.isEmpty ? atoms : preslabAtoms
        var kept: [Atom] = []
        for a in src {
            // A singular cell has no valid fractional coordinates — filtering
            // against a fabricated origin would silently distort the slab, so
            // refuse and leave the scene unchanged.
            guard let frac = cartesianToFractional(a.coord, cell: cell) else { return self }
            let projA = frac.x*nA.x + frac.y*nA.y + frac.z*nA.z
            let projB = frac.x*nB.x + frac.y*nB.y + frac.z*nB.z
            if projA >= dA && projB <= dB { kept.append(a) }
        }
        var out = self
        if out.preslabAtoms.isEmpty { out.preslabAtoms = src }
        out.atoms = kept
        let bondCell = Self.bondCell(cell, superCell: out.superCell, periodicDim: out.periodicDim)
        out.setBonds(Self.findBonds(kept, cell: bondCell, isCrystal: true, periodicDim: out.periodicDim,
                                    factor: bondFactor))
        out.slab = slab
        // A filter that drops atoms invalidates selection indices; if the filtered
        // set is identical to the current one the indices are still valid.
        if kept != atoms {
            out.selectedAtoms = []
            out.measurementResult = nil
        }
        return out
    }

    /// Convert a Cartesian coordinate to fractional (crystal) coordinates for
    /// the given unit cell.  Returns nil if the cell is singular.
    func fractionalCoord(_ p: SIMD3<Float>) -> SIMD3<Float>? {
        guard let cell else { return nil }
        return cartesianToFractional(p, cell: cell)
    }

    private func cartesianToFractional(_ p: SIMD3<Float>, cell: Cell) -> SIMD3<Float>? {
        // Cramer's rule on the 3x3 [a b c] system: p = frac.x*a + frac.y*b + frac.z*c.
        // Columns of the matrix are the cell vectors a, b, c.
        let det = cell.a.x*(cell.b.y*cell.c.z - cell.c.y*cell.b.z)
                - cell.b.x*(cell.a.y*cell.c.z - cell.c.y*cell.a.z)
                + cell.c.x*(cell.a.y*cell.b.z - cell.b.y*cell.a.z)
        // Singular (zero-volume) cell: fractional coords are undefined. Callers
        // (applySlab) must refuse rather than fabricate an origin.
        guard abs(det) >= 1e-6 else { return nil }
        // det([col b c]) — replace column a with col
        func det1(_ col: SIMD3<Float>) -> Float {
            return col.x*(cell.b.y*cell.c.z - cell.c.y*cell.b.z)
                 - cell.b.x*(col.y*cell.c.z - cell.c.y*col.z)
                 + cell.c.x*(col.y*cell.b.z - cell.b.y*col.z)
        }
        // det([a col c]) — replace column b with col
        func det2(_ col: SIMD3<Float>) -> Float {
            return cell.a.x*(col.y*cell.c.z - cell.c.y*col.z)
                 - col.x*(cell.a.y*cell.c.z - cell.c.y*cell.a.z)
                 + cell.c.x*(cell.a.y*col.z - col.y*cell.a.z)
        }
        // det([a b col]) — replace column c with col
        func det3(_ col: SIMD3<Float>) -> Float {
            return cell.a.x*(cell.b.y*col.z - col.y*cell.b.z)
                 - cell.b.x*(cell.a.y*col.z - col.y*cell.a.z)
                 + col.x*(cell.a.y*cell.b.z - cell.b.y*cell.a.z)
        }
        return SIMD3(det1(p)/det, det2(p)/det, det3(p)/det)
    }

    /// Overflow-safe, strictly positive Int triple product; nil if any factor is
    /// non-positive or the product overflows. Used to size supercell expansions
    /// without the raw n1*n2*n3 wrapping past the atom cap on overflow.
    private static func positiveProduct(_ a: Int, _ b: Int, _ c: Int) -> Int? {
        guard a > 0, b > 0, c > 0 else { return nil }
        let ab = a.multipliedReportingOverflow(by: b)
        guard !ab.overflow else { return nil }
        let abc = ab.partialValue.multipliedReportingOverflow(by: c)
        return abc.overflow ? nil : abc.partialValue
    }

    /// Copy every appearance/display/quality setting from `other` onto `self`
    /// (all sidebar-controllable fields that are independent of parsed geometry).
    /// Geometry (atoms/bonds/cell), selection, measurement, currentFrame, camera,
    /// k-path and hbondPairs are NOT touched.
    mutating func adoptAppearance(from other: Scene) {
        displayMode = other.displayMode
        atomScale = other.atomScale
        bondRadius = other.bondRadius
        showCellFrame = other.showCellFrame
        showAxes = other.showAxes
        showLabels = other.showLabels
        showBondDistances = other.showBondDistances
        showScaleIndicator = other.showScaleIndicator
        showBrillouinZone = other.showBrillouinZone
        showStructure = other.showStructure
        showIsoSurface = other.showIsoSurface
        isoLevel = other.isoLevel
        isoSurfaces = other.isoSurfaces
        clipPlane = other.clipPlane
        colorPlaneColormap = other.colorPlaneColormap
        colorPlaneContourEnabled = other.colorPlaneContourEnabled
        colorPlaneContourCount = other.colorPlaneContourCount
        volumeSlices = other.volumeSlices
        showFermiSurface = other.showFermiSurface
        showForces = other.showForces
        forceScale = other.forceScale
        showColorPlane = other.showColorPlane
        msaaSampleCount = other.msaaSampleCount
        opacity = other.opacity
        lineWidth = other.lineWidth
        depthCueingStrength = other.depthCueingStrength
        aoStrength = other.aoStrength
        shadowStrength = other.shadowStrength
        aoQuality = other.aoQuality
        shadowQuality = other.shadowQuality
        lighting = other.lighting
        lights = other.lights
        hbondSettings = other.hbondSettings
        molecularSurfaceSettings = other.molecularSurfaceSettings
        atomColorScheme = other.atomColorScheme
        elementOverrides = other.elementOverrides
        repetitionMode = other.repetitionMode
        cellRodsEnabled = other.cellRodsEnabled
        cellRodFactor = other.cellRodFactor
        unicolorBonds = other.unicolorBonds
        unicolorBondHex = other.unicolorBondHex
        tessellationFactor = other.tessellationFactor
        background = other.background
        backgroundBottom = other.backgroundBottom
        backgroundType = other.backgroundType
        backgroundImagePath = other.backgroundImagePath
        anaglyphMode = other.anaglyphMode
        showBandSurface = other.showBandSurface
        bandSurfaceOrientation = other.bandSurfaceOrientation
    }
}
