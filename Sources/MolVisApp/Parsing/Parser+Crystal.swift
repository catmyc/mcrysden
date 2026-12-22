import Foundation
import simd

import MolEnvSpglib

private struct CRYSCALFractionalSite {
    let fractional: SIMD3<Double>
    let atomicNumber: Int
    let label: String
}

private struct CRYSCALDedupKey: Hashable {
    let atomicNumber: Int
    let x: Int64
    let y: Int64
    let z: Int64
}

/// CRYSTAL .r1 loader.
extension Parser {
    // CRYSCAL .r1 (XCRYSDEN's native input). CRYSTAL and SLAB use:
    //   <title>, kind, <i> <j> <k>, <space group>, lattice constants, <natoms>
    // POLYMER has no space-group record: kind, dimensionality, one period/lattice
    // value, <natoms>. Atom coordinates are fractional for CRYSTAL/SLAB and
    // Cartesian for POLYMER; trailing EXPT/SUPERCELL/COORPRT/STOP/END records
    // are outside the atom block.
    // The space group -> crystal system -> lattice-param count + cell angles are the
    // standard crystallographic mapping. Lattice constants are already in Angstrom.
    static func loadCRYSCALr1(_ url: URL) throws -> LoadedScene {
        let raw = try readCappedText(url)
        let lines = raw.components(separatedBy: "\n")
        func tok(_ s: String) -> [String] {
            s.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\r" }).map(String.init)
        }
        // `idx` and the line indices passed below are zero-based; ParseError's
        // public line convention is one-based.
        func failure(_ zeroBasedLine: Int, _ reason: String) -> ParseError {
            ParseError.parse(path: url.path, line: max(1, zeroBasedLine + 1), reason: reason)
        }
        var idx = 0
        func next() -> String? {
            guard idx < lines.count else { return nil }
            defer { idx += 1 }
            return lines[idx]
        }

        guard next() != nil else { throw failure(0, "empty CRYSCAL file") } // title
        guard let kindLine = next() else { throw failure(idx, "missing CRYSCAL record kind") }
        let kindLineIndex = idx - 1
        let kind = kindLine.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard kind == "CRYSTAL" || kind == "POLYMER" || kind == "SLAB" else {
            throw failure(kindLineIndex, "unsupported CRYSCAL record kind '\(kindLine.trimmingCharacters(in: .whitespacesAndNewlines))'")
        }
        guard next() != nil else { throw failure(idx, "missing CRYSCAL dimensionality record") }
        let isPolymer = kind == "POLYMER"
        let spaceGroupLine = idx
        let spgTok: [String]
        if isPolymer {
            // POLYMER has no space-group record: its next line is the
            // one-dimensional lattice/period value. CRYSTAL and SLAB retain
            // the space-group record layout used below.
            spgTok = []
        } else {
            guard let spaceGroupText = next() else { throw failure(idx, "missing CRYSCAL space group") }
            spgTok = tok(spaceGroupText)
            guard !spgTok.isEmpty else { throw failure(spaceGroupLine, "empty CRYSCAL space group") }
        }

        // Keep the numeric declaration separate from the original symbol used
        // for lattice-system inference. The C façade compares symbolic aliases
        // against spglib's full database and returns a number only for a unique
        // match among all 230 groups; zero means unknown or ambiguous.
        let numericSpaceGroup = spgTok.count == 1 ? Int(spgTok[0]) : nil
        let symbolicSpaceGroup: Int? = {
            guard numericSpaceGroup == nil, !spgTok.isEmpty else { return nil }
            let symbol = spgTok.joined(separator: " ")
            var resolved: Int32 = 0
            let status = symbol.withCString { pointer in
                molenv_spglib_spacegroup_number(pointer, &resolved)
            }
            guard status == MOLENV_SPGLIB_OK else { return nil }
            let number = Int(resolved)
            return (1...230).contains(number) ? number : nil
        }()
        if let numericSpaceGroup, !(1...230).contains(numericSpaceGroup) {
            throw failure(spaceGroupLine,
                          "CRYSCAL space-group number \(numericSpaceGroup) is outside 1...230")
        }
        let spgNumber: Int = numericSpaceGroup ?? symbolicSpaceGroup ?? 0
        guard isPolymer || (1...230).contains(spgNumber) else {
            throw failure(spaceGroupLine,
                          "unrecognized CRYSCAL space group '\(spgTok.joined(separator: " "))'")
        }

        // crystal system -> lattice-param count + cell angles, per the standard
        // crystallographic convention (International Tables) that CRYSCAL's r1 line
        // encodes: one free length for cubic, two (a,c) for hexagonal/tetragonal,
        // three (a,b,c) for orthorhombic, four (a,b,c,beta) for monoclinic, six
        // (a,b,c,alpha,beta,gamma) for triclinic. The trigonal fixtures here use the
        // hexagonal setting (a,c, gamma=120).
        enum System { case cubic, tetragonal, orthorhombic, trigonal, hexagonal, mono, tri }
        let system: System = {
            switch spgNumber {
            case 195...230: return .cubic
            case 168...194: return .hexagonal
            case 143...167: return .trigonal
            case 75...142:  return .tetragonal
            case 16...74:   return .orthorhombic
            case 3...15:    return .mono
            case 1...2:     return .tri
            default: return .cubic
            }
        }()
        let nLat: Int = {
            switch system {
            case .cubic: return 1
            case .tetragonal, .trigonal, .hexagonal: return 2
            case .orthorhombic: return 3
            case .mono: return 4                 // a, b, c, beta
            case .tri: return 6                  // a, b, c, alpha, beta, gamma
            }
        }()

        // Lattice constants may span several lines. Reject non-finite values
        // before Cell.fromLattice can turn them into its zero-cell sentinel.
        var lats: [Float] = []
        while lats.count < nLat, let line = next() {
            for t in tok(line) {
                if let value = Float(t) {
                    guard value.isFinite else { throw failure(idx - 1, "non-finite CRYSCAL lattice constant") }
                    lats.append(value)
                    if lats.count == nLat { break }
                }
            }
        }
        guard lats.count == nLat else { throw failure(idx, "bad CRYSCAL lattice constants") }

        var cell: Cell = {
            switch system {
            case .cubic:
                return Cell.fromLattice(a: lats[0], b: lats[0], c: lats[0], alpha: 90, beta: 90, gamma: 90)
            case .tetragonal, .hexagonal:
                let gamma: Float = (system == .hexagonal) ? 120 : 90
                return Cell.fromLattice(a: lats[0], b: lats[0], c: lats[1], alpha: 90, beta: 90, gamma: gamma)
            case .trigonal:
                return Cell.fromLattice(a: lats[0], b: lats[0], c: lats[1], alpha: 90, beta: 90, gamma: 120)
            case .orthorhombic:
                return Cell.fromLattice(a: lats[0], b: lats[1], c: lats[2], alpha: 90, beta: 90, gamma: 90)
            case .mono:
                return Cell.fromLattice(a: lats[0], b: lats[1], c: lats[2], alpha: 90, beta: lats[3], gamma: 90)
            case .tri:
                return Cell.fromLattice(a: lats[0], b: lats[1], c: lats[2], alpha: lats[3], beta: lats[4], gamma: lats[5])
            }
        }()
        let cellValues = [cell.a.x, cell.a.y, cell.a.z,
                          cell.b.x, cell.b.y, cell.b.z,
                          cell.c.x, cell.c.y, cell.c.z].map(Double.init)
        guard cellValues.allSatisfy(\.isFinite) else {
            throw failure(idx, "CRYSCAL cell is non-finite or singular")
        }
        let cellScale = cellValues.map(abs).max() ?? 0
        guard cellScale.isFinite, cellScale > 0 else {
            throw failure(idx, "CRYSCAL cell is non-finite or singular")
        }
        let cellA = SIMD3<Double>(Double(cell.a.x), Double(cell.a.y), Double(cell.a.z))
        let cellB = SIMD3<Double>(Double(cell.b.x), Double(cell.b.y), Double(cell.b.z))
        let cellC = SIMD3<Double>(Double(cell.c.x), Double(cell.c.y), Double(cell.c.z))
        let normalizedA = cellA / cellScale
        let normalizedB = cellB / cellScale
        let normalizedC = cellC / cellScale
        let normalizedVolume = simd_dot(normalizedA, simd_cross(normalizedB, normalizedC))
        guard normalizedVolume.isFinite, abs(normalizedVolume) > 1e-12 else {
            throw failure(idx, "CRYSCAL cell is non-finite or singular")
        }

        // natoms, then atom lines. CRYSTAL/SLAB coordinates are fractional;
        // POLYMER coordinates are Cartesian and are never symmetry-expanded.
        let atomCountLine = idx
        guard let atomCountText = next(), let atomCountToken = tok(atomCountText).first else {
            throw failure(atomCountLine, "missing CRYSCAL atom count")
        }
        guard let natoms = Int(atomCountToken) else {
            throw failure(atomCountLine, "CRYSCAL atom count is out of range")
        }
        guard natoms > 0 else { throw failure(atomCountLine, "no atoms in CRYSCAL file") }
        let inputAtomCap = 4096
        let expansionAtomCap = 500_000
        guard natoms <= inputAtomCap else {
            throw failure(atomCountLine, "CRYSCAL atom count \(natoms) exceeds input cap \(inputAtomCap)")
        }

        var atoms: [Atom] = []
        atoms.reserveCapacity(natoms)
        var fractionalSites: [CRYSCALFractionalSite] = []
        fractionalSites.reserveCapacity(natoms)
        for atomIndex in 0..<natoms {
            let atomLine = idx
            guard let line = next() else {
                throw failure(atomLine, "truncated CRYSCAL atom block at atom \(atomIndex + 1)/\(natoms)")
            }
            let t = tok(line)
            guard t.count >= 4 else {
                throw failure(atomLine, "malformed CRYSCAL atom \(atomIndex + 1): expected Z x y z")
            }
            guard let atomicNumber = Int(t[0]), atomicNumber > 0 else {
                throw failure(atomLine, "invalid CRYSCAL atomic number '\(t[0])'")
            }
            guard let x = Float(t[1]), let y = Float(t[2]), let z = Float(t[3]),
                  x.isFinite, y.isFinite, z.isFinite else {
                throw failure(atomLine, "non-finite or invalid CRYSCAL atom coordinates")
            }
            let label = Table.id(atomicNumber)
            let position = SIMD3<Float>(x, y, z)
            let cartesian = isPolymer ? position : cell.cartesian(position)
            guard cartesian.x.isFinite, cartesian.y.isFinite, cartesian.z.isFinite else {
                throw failure(atomLine, "CRYSCAL atom \(atomIndex + 1) produces non-finite Cartesian coordinates")
            }
            atoms.append(Atom(coord: cartesian, atomicNumber: atomicNumber, label: label))
            if !isPolymer {
                fractionalSites.append(CRYSCALFractionalSite(
                    fractional: SIMD3<Double>(Double(x), Double(y), Double(z)),
                    atomicNumber: atomicNumber,
                    label: label
                ))
            }
        }

        var completeness: SymmetryInputCompleteness = .asymmetricUnit
        let candidateExpansionSpaceGroup = numericSpaceGroup ?? symbolicSpaceGroup
        let supportsExpansion = kind == "CRYSTAL" &&
            candidateExpansionSpaceGroup.map { (1...230).contains($0) } == true
        if supportsExpansion, let expansionSpaceGroup = candidateExpansionSpaceGroup {
            // Resolve the symbol for Hall setting selection. For symbolic
            // groups, the symbol constrains which Hall setting is used; for
            // numeric groups, NULL selects the convention-based choice
            // (hexagonal H for rhombohedral R groups, unique-b for monoclinic,
            // canonical lowest for others).
            let symbolForHall: String? = {
                if numericSpaceGroup != nil { return nil }
                guard !spgTok.isEmpty else { return nil }
                return spgTok.joined(separator: " ")
            }()
            let maxOperations = 192
            var rotations = [Int32](repeating: 0, count: maxOperations * 9)
            var translations = [Double](repeating: 0, count: maxOperations * 3)
            var operationCount: Int32 = 0
            let status = rotations.withUnsafeMutableBufferPointer { rotationBuffer in
                translations.withUnsafeMutableBufferPointer { translationBuffer in
                    // Use the symbol-aware Hall selection: numeric groups pass
                    // NULL for convention-based choice; symbolic groups pass the
                    // alias so the Hall setting must match it.
                    if let symbol = symbolForHall {
                        return symbol.withCString { pointer in
                            molenv_spglib_operations_with_symbol(
                                Int32(expansionSpaceGroup), pointer,
                                rotationBuffer.baseAddress,
                                translationBuffer.baseAddress,
                                Int32(maxOperations), &operationCount
                            )
                        }
                    } else {
                        return molenv_spglib_operations(
                            Int32(expansionSpaceGroup), rotationBuffer.baseAddress,
                            translationBuffer.baseAddress, Int32(maxOperations), &operationCount
                        )
                    }
                }
            }
            guard status == MOLENV_SPGLIB_OK else {
                let detail = String(cString: molenv_spglib_last_error())
                throw failure(spaceGroupLine,
                              "CRYSCAL space-group \(expansionSpaceGroup) expansion failed: \(detail.isEmpty ? "status \(status)" : detail)")
            }
            let operationTotal = Int(operationCount)
            guard operationTotal > 0, operationTotal <= maxOperations else {
                throw failure(spaceGroupLine, "CRYSCAL space-group \(expansionSpaceGroup) returned an invalid operation count")
            }
            let potential = natoms.multipliedReportingOverflow(by: operationTotal)
            guard !potential.overflow else {
                throw failure(spaceGroupLine, "CRYSCAL symmetry expansion atom-count multiplication overflowed")
            }
            guard potential.partialValue <= expansionAtomCap else {
                throw failure(spaceGroupLine,
                              "CRYSCAL symmetry expansion may produce \(potential.partialValue) atoms, exceeding cap \(expansionAtomCap)")
            }

            // The database operations are exact affine operations, but the input
            // coordinates are Float-backed. Quantized buckets plus a periodic
            // coordinate check make equivalent sites robust to those roundoff
            // differences while keeping expansion bounded and non-quadratic.
            let binsPerAxis: Int64 = 10_000_000
            let dedupTolerance = 1e-7
            func wrap(_ value: Double) -> Double? {
                guard value.isFinite else { return nil }
                var result = value - value.rounded(.down)
                guard result.isFinite else { return nil }
                if result < 0 { result += 1 }
                if result >= 1 { result = 0 }
                return result == 0 ? 0 : result
            }
            func bin(_ value: Double) -> Int64 {
                Int64((value * Double(binsPerAxis)).rounded(.down))
            }
            func periodicBin(_ value: Int64) -> Int64 {
                let remainder = value % binsPerAxis
                return remainder < 0 ? remainder + binsPerAxis : remainder
            }
            func periodicDifference(_ lhs: Double, _ rhs: Double) -> Double {
                let distance = abs(lhs - rhs)
                return min(distance, 1 - distance)
            }

            var expandedAtoms: [Atom] = []
            expandedAtoms.reserveCapacity(potential.partialValue)
            var buckets: [CRYSCALDedupKey: [SIMD3<Double>]] = [:]
            buckets.reserveCapacity(potential.partialValue)
            for site in fractionalSites {
                for operation in 0..<operationTotal {
                    let r = operation * 9
                    let t = operation * 3
                    let transformed = SIMD3<Double>(
                        Double(rotations[r]) * site.fractional.x +
                            Double(rotations[r + 1]) * site.fractional.y +
                            Double(rotations[r + 2]) * site.fractional.z + translations[t],
                        Double(rotations[r + 3]) * site.fractional.x +
                            Double(rotations[r + 4]) * site.fractional.y +
                            Double(rotations[r + 5]) * site.fractional.z + translations[t + 1],
                        Double(rotations[r + 6]) * site.fractional.x +
                            Double(rotations[r + 7]) * site.fractional.y +
                            Double(rotations[r + 8]) * site.fractional.z + translations[t + 2]
                    )
                    guard transformed.x.isFinite, transformed.y.isFinite, transformed.z.isFinite,
                          let fx = wrap(transformed.x), let fy = wrap(transformed.y),
                          let fz = wrap(transformed.z) else {
                        throw failure(spaceGroupLine,
                                      "CRYSCAL space-group \(expansionSpaceGroup) produced a non-finite fractional position")
                    }
                    let baseKey = CRYSCALDedupKey(atomicNumber: site.atomicNumber,
                                                   x: bin(fx), y: bin(fy), z: bin(fz))
                    var duplicate = false
                    for dx in -1...1 {
                        for dy in -1...1 {
                            for dz in -1...1 {
                                let key = CRYSCALDedupKey(
                                    atomicNumber: site.atomicNumber,
                                    x: periodicBin(baseKey.x + Int64(dx)),
                                    y: periodicBin(baseKey.y + Int64(dy)),
                                    z: periodicBin(baseKey.z + Int64(dz))
                                )
                                guard let candidates = buckets[key] else { continue }
                                for existing in candidates {
                                    if periodicDifference(fx, existing.x) <= dedupTolerance &&
                                        periodicDifference(fy, existing.y) <= dedupTolerance &&
                                        periodicDifference(fz, existing.z) <= dedupTolerance {
                                        duplicate = true
                                        break
                                    }
                                }
                                if duplicate { break }
                            }
                            if duplicate { break }
                        }
                        if duplicate { break }
                    }
                    if !duplicate {
                        let cartesian = cell.cartesian(SIMD3<Float>(Float(fx), Float(fy), Float(fz)))
                        guard cartesian.x.isFinite, cartesian.y.isFinite, cartesian.z.isFinite else {
                            throw failure(spaceGroupLine,
                                          "CRYSCAL symmetry expansion produced a non-finite Cartesian position")
                        }
                        guard expandedAtoms.count < expansionAtomCap else {
                            throw failure(spaceGroupLine, "CRYSCAL symmetry expansion exceeded atom cap \(expansionAtomCap)")
                        }
                        expandedAtoms.append(Atom(coord: cartesian,
                                                  atomicNumber: site.atomicNumber,
                                                  label: site.label))
                        buckets[baseKey, default: []].append(SIMD3(fx, fy, fz))
                    }
                }
            }
            guard !expandedAtoms.isEmpty else {
                throw failure(spaceGroupLine, "CRYSCAL symmetry expansion produced no atoms")
            }
            atoms = expandedAtoms
            completeness = .complete
        }

        // Optional SLAB record (CRYSCAL/YCrySDen semantics): after an expanded
        // CRYSTAL atom block, a SLAB record cuts a 2D periodic surface.
        // Format:
        //   SLAB
        //   <h> <k> <l>          Miller indices of the surface plane
        //   <NSLAB> <VACUUM>     number of atomic layers; vacuum thickness (Å)
        var appliedSlab = false
        if !isPolymer, atoms.isEmpty == false, kind == "CRYSTAL" {
            if let peek = lines.indices.contains(idx) ? lines[idx] : nil,
               peek.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() == "SLAB" {
                _ = next() // consume SLAB line
                let slabLine = idx
                guard let millerLine = next() else {
                    throw failure(slabLine, "truncated CRYSCAL SLAB Miller indices")
                }
                let millerTok = tok(millerLine)
                guard millerTok.count >= 3,
                      let h = Int(millerTok[0]), let k = Int(millerTok[1]), let l = Int(millerTok[2]) else {
                    throw failure(slabLine, "malformed CRYSCAL SLAB Miller indices")
                }
                guard h != 0 || k != 0 || l != 0 else {
                    throw failure(slabLine, "CRYSCAL SLAB Miller indices (0 0 0) are degenerate")
                }
                let millerCap = 1_000_000
                guard (-millerCap...millerCap).contains(h),
                      (-millerCap...millerCap).contains(k),
                      (-millerCap...millerCap).contains(l) else {
                    throw failure(slabLine, "CRYSCAL SLAB Miller index exceeds cap \(millerCap)")
                }
                guard let paramLine = next() else {
                    throw failure(slabLine, "truncated CRYSCAL SLAB parameter record")
                }
                let paramTok = tok(paramLine)
                guard paramTok.count >= 2,
                      let nSlab = Int(paramTok[0]), let vacuum = Float(paramTok[1]) else {
                    throw failure(slabLine, "malformed CRYSCAL SLAB parameter record")
                }
                guard nSlab > 0 else {
                    throw failure(slabLine, "CRYSCAL SLAB layer count must be positive")
                }
                guard nSlab <= 1000 else {
                    throw failure(slabLine, "CRYSCAL SLAB layer count exceeds cap")
                }
                guard vacuum.isFinite, vacuum >= 0 else {
                    throw failure(slabLine, "CRYSCAL SLAB vacuum must be finite and non-negative")
                }
                guard vacuum <= 10_000 else {
                    throw failure(slabLine, "CRYSCAL SLAB vacuum exceeds cap")
                }
                let slabResult = try CRYSCALSlabBuilder.build(
                    atoms: atoms, cell: cell, h: h, k: k, l: l,
                    nSlab: nSlab, vacuum: vacuum,
                    url: url, slabLineIndex: slabLine
                )
                atoms = slabResult.atoms
                cell = slabResult.cell
                appliedSlab = true
            }
        }

        var out = LoadedScene()
        out.title = url.lastPathComponent
        out.atoms = atoms
        out.symmetryInputCompleteness = completeness
        out.isCrystal = true
        out.periodicDim = 3
        if isPolymer {
            // POLYMER is a 1D periodic crystal along x. Build a non-singular
            // finite embedding: a is the period; b and c are orthogonal to a
            // and sized to bound the Cartesian atom positions with a margin.
            out.cell = Self.makePolymerCell(period: lats[0], atoms: atoms)
            out.periodicDim = 1
        } else if kind == "SLAB" && !appliedSlab {
            // Top-level SLAB: the parsed cell is the 2D surface cell.
            out.cell = cell
            out.periodicDim = 2
        } else {
            out.cell = cell
            if appliedSlab {
                out.periodicDim = 2
            }
        }
        return out
    }

    /// Build a non-singular finite-embedding cell for a 1D polymer.
    ///
    /// The period is along x. The y/z padding is derived from the Cartesian
    /// atom extent so the cell tightly bounds the atoms with a small margin.
    /// This is a mathematical embedding; only the a direction is physically
    /// periodic (periodicDim = 1).
    static func makePolymerCell(period: Float, atoms: [Atom]) -> Cell {
        var minY: Float = 0, maxY: Float = 0, minZ: Float = 0, maxZ: Float = 0
        for atom in atoms {
            minY = min(minY, atom.coord.y)
            maxY = max(maxY, atom.coord.y)
            minZ = min(minZ, atom.coord.z)
            maxZ = max(maxZ, atom.coord.z)
        }
        let margin: Float = 5.0
        let bY = max(1.0, maxY - minY + margin)
        let cZ = max(1.0, maxZ - minZ + margin)
        return Cell(a: SIMD3<Float>(period, 0, 0),
                    b: SIMD3<Float>(0, bY, 0),
                    c: SIMD3<Float>(0, 0, cZ))
    }

    static let b2a: Float = 0.52917721067
}

/// CRYSCAL/YCrySDen slab construction from an expanded bulk crystal.
///
/// The SLAB record specifies a surface by Miller indices (h,k,l), the
/// number of atomic layers NSLAB, and the vacuum thickness VACUUM (Å).
/// Construction uses exact integer-lattice algebra:
///   1. Reduce (h,k,l) by gcd.
///   2. Derive integer step s with h*s.a+k*s.b+l*s.c=1 (extended GCD).
///   3. Derive primitive in-plane kernel basis t1, t2 (exact Bezout).
///   4. Replicate expanded-bulk atoms along s to produce ≥NSLAB planes.
///   5. Wrap into the primitive in-plane parallelogram.
///   6. Group into distinct atomic planes; keep NSLAB consecutive.
///   7. Deduplicate periodically in-plane by species.
///   8. Shift z to nonnegative; set c = actual slab extent + user vacuum.
enum CRYSCALSlabBuilder {
    struct Result {
        let atoms: [Atom]
        let cell: Cell
    }

    static func build(atoms: [Atom], cell: Cell, h: Int, k: Int, l: Int,
                      nSlab: Int, vacuum: Float, url: URL,
                      slabLineIndex: Int) throws -> Result {
        func err(_ reason: String) -> ParseError {
            ParseError.parse(path: url.path, line: max(1, slabLineIndex + 1), reason: reason)
        }
        let request = SurfaceCellRequest(h: h, k: k, l: l,
                                          layers: nSlab, vacuum: vacuum,
                                          termination: 0, stackCount: 1)
        switch SurfaceCellBuilder.build(atoms: atoms, cell: cell, request: request) {
        case .success(let built):
            return Result(atoms: built.atoms, cell: built.cell)
        case .failure(let error):
            throw err(error.description)
        }
    }
}
