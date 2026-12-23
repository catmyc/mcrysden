import Foundation
import simd
import MolEnvParse

/// The bonds of a structure, or the reason why they could not be worked out.
struct BondSearch {
    var bonds: [Bond] = []
    /// A sentence for the user; nil after a complete search.
    var problem: String?
}

/// Covalent-radius bond detection for displayed structures.
extension Scene {
    /// XCrySDen's default chemical connectivity factor.
    static let defaultBondFactor: Float = 1.05
    /// The only factor of the versions that did not write it to state and project files.
    static let bondFactorOfOldFiles: Float = 1.05
    /// Range offered to the user and accepted from saved state files.
    static let bondFactorRange: ClosedRange<Float> = 0.80...1.50

    /// This scene with every bond recomputed for a new connectivity factor.
    func withBondFactor(_ factor: Float) -> Scene {
        guard factor.isFinite else { return self }
        var out = self
        out.bondFactor = min(max(factor, Self.bondFactorRange.lowerBound), Self.bondFactorRange.upperBound)
        let base = Self.findBonds(baseAtoms, cell: cell, isCrystal: isCrystal,
                                  periodicDim: periodicDim, factor: out.bondFactor)
        out.baseBonds = base.bonds
        if superCell.total == 1, slab == nil {
            out.setBonds(base)
        } else {
            let active = cell.map { Self.bondCell($0, superCell: superCell, periodicDim: periodicDim) }
            out.setBonds(Self.findBonds(atoms, cell: active, isCrystal: isCrystal,
                                        periodicDim: periodicDim, factor: out.bondFactor))
        }
        return out
    }

    /// Shows the bonds of a finished search, or records why there are none.
    mutating func setBonds(_ search: BondSearch) {
        bonds = search.bonds
        bondProblem = search.problem
    }

    /// Cell basis used by the bond pass for an explicitly displayed supercell.
    /// Non-periodic dimensions remain unscaled, even though their cell vector is
    /// retained as a vacuum/embedding vector for slab and polymer scenes.
    static func bondCell(_ cell: Cell, superCell: SuperCell, periodicDim: Int) -> Cell {
        let n1 = periodicDim >= 1 ? max(1, superCell.n1) : 1
        let n2 = periodicDim >= 2 ? max(1, superCell.n2) : 1
        let n3 = periodicDim >= 3 ? max(1, superCell.n3) : 1
        return Cell(a: cell.a * Float(n1), b: cell.b * Float(n2), c: cell.c * Float(n3))
    }

    /// Return the directly displayed endpoint displacement for a bond.
    ///
    /// The C heuristic also records periodic-only matches whose translated atom
    /// is outside the explicitly displayed finite image set. Those records stay
    /// available for periodic detection/analysis, but renderers and labels must
    /// skip them. Explicit supercell replicas are rebonded against the scaled
    /// active cell and therefore appear as zero-image pairs.
    func directBondDisplacement(for bond: Bond) -> SIMD3<Float>? {
        guard bond.image == .zero,
              bond.i >= 0, bond.i < atoms.count,
              bond.j >= 0, bond.j < atoms.count else { return nil }
        let displacement = atoms[bond.j].coord - atoms[bond.i].coord
        return displacement.isFinite ? displacement : nil
    }

    /// Finds the pairs of atoms that are closer than `factor` times the sum of
    /// their covalent radii (XCrySDen's "chemical connectivity factor").
    ///
    /// Crystals bond along the first `periodicDim` vectors of `cell`; molecules
    /// bond by distance alone. The time grows linearly with the number of atoms.
    static func findBonds(_ atoms: [Atom], cell: Cell?, isCrystal: Bool, periodicDim: Int,
                          factor: Float) -> BondSearch {
        guard !atoms.isEmpty else { return BondSearch() }
        let cAtoms = UnsafeMutablePointer<MolEnvAtom>.allocate(capacity: atoms.count)
        defer { cAtoms.deallocate() }
        cAtoms.initialize(repeating: MolEnvAtom(), count: atoms.count)
        for index in atoms.indices {
            let coord = atoms[index].coord
            cAtoms[index].coord = (coord.x, coord.y, coord.z)
            cAtoms[index].atomic_number = Int32(clamping: atoms[index].atomicNumber)
        }
        var scene = MolEnvScene()
        scene.natoms = Int32(clamping: atoms.count)
        scene.atoms = cAtoms
        if let cell {
            scene.cell = ((cell.a.x, cell.a.y, cell.a.z),
                          (cell.b.x, cell.b.y, cell.b.z),
                          (cell.c.x, cell.c.y, cell.c.z))
        }
        scene.is_crystal = isCrystal ? 1 : 0
        scene.periodic_dim = Int32(clamping: periodicDim)

        var count: Int32 = 0
        var reason: UnsafePointer<CChar>?
        let found = molenv_make_bonds(&scene, factor, &count, &reason)
        defer { molenv_free_bonds(found) }
        if let reason {
            return BondSearch(problem: "Bonds are not shown: \(String(cString: reason)).")
        }
        let bonds = UnsafeBufferPointer(start: found, count: Int(count)).map { bond in
            Bond(i: Int(bond.i), j: Int(bond.j),
                 image: SIMD3<Int64>(bond.image.0, bond.image.1, bond.image.2))
        }
        return BondSearch(bonds: bonds)
    }

    /// The bonds alone, for callers that do not show why there are none.
    static func rebond(_ atoms: [Atom], cell: Cell?, isCrystal: Bool, periodicDim: Int,
                       factor: Float) -> [Bond] {
        findBonds(atoms, cell: cell, isCrystal: isCrystal, periodicDim: periodicDim, factor: factor).bonds
    }
}
