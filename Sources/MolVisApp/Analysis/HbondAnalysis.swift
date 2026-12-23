import Foundation
import simd

/// Finds hydrogen bonds: a donor (N, O or F) with a hydrogen bound to it, and an acceptor (N, O or F)
/// whose distance to that hydrogen is below `settings.maxDistance` and whose D-H...A angle is at least
/// `minAngleDegrees`. In a crystal, donor, hydrogen and acceptor can be periodic images.
///
/// Two simplifications: a hydrogen that is close enough to two donors counts for both, and only the
/// nearest image of each acceptor is considered.
enum HbondAnalysis {
    /// Larger structures have no hydrogen bonds shown.
    static let maxBondedAtoms = 20_000
    static let donorAcceptorZ: Set<Int> = [7, 8, 9]

    /// The bonds among the displayed atoms, sorted by donor, acceptor and hydrogen. Returns early,
    /// with nothing, when `isCancelled` says so.
    static func detect(scene: Scene, isCancelled: () -> Bool = { false }) -> [HbondPair] {
        let atoms = scene.atoms
        let settings = scene.hbondSettings
        guard settings.enabled, atoms.count <= maxBondedAtoms,
              settings.maxDistance.isFinite, settings.maxDistance > 0 else { return [] }

        // All atoms of a supercell are displayed, so only the supercell as a whole repeats.
        let cell = scene.cell.map {
            Scene.bondCell($0, superCell: scene.superCell, periodicDim: scene.periodicDim)
        }
        let hydrogens = atoms.indices.filter { atoms[$0].atomicNumber == 1 }
        let partners = atoms.indices.filter { donorAcceptorZ.contains(atoms[$0].atomicNumber) }
        let bondLengths = maxBondLengths()
        let longestBond = Float(bondLengths.values.max() ?? 1.5)
        let hydrogenGrid = ProximityGrid(atoms: atoms, indices: hydrogens, cutoff: longestBond,
                                         cell: cell, periodicDim: scene.periodicDim)
        let acceptorGrid = ProximityGrid(atoms: atoms, indices: partners, cutoff: settings.maxDistance,
                                         cell: cell, periodicDim: scene.periodicDim)

        var pairs: [HbondPair] = []
        for donor in partners {
            if isCancelled() { return [] }
            let bondLength = bondLengths[atoms[donor].atomicNumber] ?? 0
            hydrogenGrid.visit(near: atoms[donor].coord) { hydrogen, toHydrogen in
                guard length(toHydrogen) < bondLength else { return }
                let position = atoms[hydrogen].coord
                acceptorGrid.visit(near: position) { acceptor, toAcceptor in
                    guard acceptor != donor, length(toAcceptor) < Double(settings.maxDistance),
                          let angle = angleDegrees(-toHydrogen, toAcceptor),
                          angle >= settings.minAngleDegrees else { return }
                    let image = cell == nil ? nil : position + toAcceptor.float
                    pairs.append(HbondPair(donor: donor, hydrogen: hydrogen, acceptor: acceptor, acceptorImage: image))
                }
            }
        }
        return pairs.sorted {
            ($0.donor, $0.acceptor, $0.hydrogen) < ($1.donor, $1.acceptor, $1.hydrogen)
        }
    }

    /// A hydrogen closer than this is bound to the donor.
    private static func maxBondLengths() -> [Int: Double] {
        var lengths: [Int: Double] = [:]
        let hydrogen = ElementTable.covalentRadius(1)
        for z in donorAcceptorZ {
            let sum = ElementTable.covalentRadius(z) + hydrogen
            if sum.isFinite, sum > 0 { lengths[z] = Double(sum + 0.4) }
        }
        return lengths
    }

    private static func angleDegrees(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Float? {
        let product = length(a) * length(b)
        guard product > 1e-10 else { return nil }
        let cosine = min(1, max(-1, dot(a, b) / product))
        return Float(acos(cosine) * 180 / Double.pi)
    }
}
