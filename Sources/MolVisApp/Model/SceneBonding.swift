import Foundation
import simd
import MolEnvParse

/// Covalent-radius bond detection for displayed structures.
extension Scene {
    /// XCrySDen's default chemical connectivity factor.
    static let defaultBondFactor: Float = 1.05
    /// Range offered to the user and accepted from saved state files.
    static let bondFactorRange: ClosedRange<Float> = 0.80...1.50

    /// This scene with every bond recomputed for a new connectivity factor.
    func withBondFactor(_ factor: Float) -> Scene {
        guard factor.isFinite else { return self }
        var out = self
        out.bondFactor = min(max(factor, Self.bondFactorRange.lowerBound), Self.bondFactorRange.upperBound)
        out.baseBonds = Self.rebond(baseAtoms, cell: cell, isCrystal: isCrystal,
                                    periodicDim: periodicDim, factor: out.bondFactor)
        if superCell.total == 1, slab == nil {
            out.bonds = out.baseBonds
        } else {
            let active = cell.map { Self.bondCell($0, superCell: superCell, periodicDim: periodicDim) }
            out.bonds = Self.rebond(atoms, cell: active, isCrystal: isCrystal,
                                    periodicDim: periodicDim, factor: out.bondFactor)
        }
        return out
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

    /// Recompute bonds for the given atom set using the C covalent-radii
    /// heuristic (the same `make_bonds` that parsers call).
    ///
    /// `cell` may be nil for molecules (non-periodic structures); the C
    /// heuristic then uses `is_crystal = 0` so no minimum-image wrapping is
    /// applied. `isCrystal` and `periodicDim` select the correct bonding
    /// mode: crystals bond across periodic images (up to `periodicDim`
    /// dimensions); molecules bond purely by distance in free space.
    ///
    /// Two atoms are bonded when they are closer than `factor` times the sum of
    /// their covalent radii (XCrySDen's "chemical connectivity factor").
    static func rebond(_ atoms: [Atom], cell: Cell?, isCrystal: Bool, periodicDim: Int,
                       factor: Float) -> [Bond] {
        let nat = atoms.count
        guard nat > 0 else { return [] }

        // The C covalent-radii bond heuristic (make_bonds) is O(n^2) and refuses
        // structures above MOLENV_BOND_MAX_ATOMS (8000) — it returns no bonds and
        // sets a thread-local error. For big supercells/slabs this would silently
        // drop ALL bonds. Keep that degradation analytic: skip the expensive pass
        // above the cap, leave bonds empty (atoms and cell are untouched, so the
        // scene still renders), and warn rather than render a legal large
        // structure with zero bonds and no explanation.
        if nat > 8000 {
            print("[mcrysden] warning: \(nat)-atom structure exceeds the 8000-atom bond-heuristic cap; bonds omitted")
            return []
        }

        // Build a temporary MolEnvScene so we can call the C bond heuristic.
        let cAtoms = UnsafeMutablePointer<MolEnvAtom>.allocate(capacity: nat)
        for (i, a) in atoms.enumerated() {
            cAtoms[i].coord = (a.coord.x, a.coord.y, a.coord.z)
            cAtoms[i].atomic_number = Int32(a.atomicNumber)
            // label is char[8]; copy via pointer rebind
            withUnsafeMutablePointer(to: &cAtoms[i].label) { ptr in
                let raw = UnsafeMutableRawPointer(ptr).assumingMemoryBound(to: CChar.self)
                memset(raw, 0, 8)
                let len = min(7, a.label.utf8.count)
                for (j, byte) in a.label.utf8.prefix(len).enumerated() { raw[j] = CChar(byte) }
            }
        }
        var scene = MolEnvScene()
        scene.natoms = Int32(nat)
        scene.atoms = cAtoms
        if let cell {
            scene.cell = ((cell.a.x, cell.a.y, cell.a.z),
                          (cell.b.x, cell.b.y, cell.b.z),
                          (cell.c.x, cell.c.y, cell.c.z))
        } else {
            scene.cell = ((0, 0, 0), (0, 0, 0), (0, 0, 0))
        }
        scene.is_crystal = isCrystal ? 1 : 0
        scene.periodic_dim = Int32(periodicDim)

        var nb: Int32 = 0
        var bondPtr: UnsafeMutablePointer<MolEnvBond>? = nil
        // The C radii table already includes the default factor.
        bondPtr = molenv_make_bonds(&scene, factor / Scene.defaultBondFactor, &nb)
        defer {
            if let bp = bondPtr { molenv_free_bonds(bp) }
            cAtoms.deallocate()
        }

        guard nb > 0, let bp = bondPtr else { return [] }
        let rawBonds = (0..<Int(nb)).map { index in
            let bond = bp[index]
            return Bond(i: Int(bond.i), j: Int(bond.j),
                        image: SIMD3<Int64>(bond.image.0, bond.image.1, bond.image.2))
        }
        // Keep the defensive coincidence filter for malformed/manual atom sets.
        // Normal supercell expansion uses the scaled bond cell above, so translated
        // copies are no longer mistaken for zero-distance primitive images.
        guard isCrystal, periodicDim >= 1, let cell else { return rawBonds }
        return rawBonds.filter { bond in
            guard bond.i >= 0, bond.i < atoms.count, bond.j >= 0, bond.j < atoms.count else { return false }
            guard let d = PeriodicGeometry.minimumImageDistance(
                from: atoms[bond.i].coord, to: atoms[bond.j].coord,
                cell: cell, periodicDim: periodicDim) else { return true }
            return d >= 0.05
        }
    }
}
