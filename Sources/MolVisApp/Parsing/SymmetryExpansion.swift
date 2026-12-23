import Foundation
import simd

/// Makes all atoms of a cell from the ones that a file lists.
struct SymmetryExpansion {
    struct Site {
        /// Fractions of the cell.
        var position: SIMD3<Double>
        var atomicNumber: Int
        var label: String
    }

    /// Images that are closer than this, in Å, are one atom: files round positions such as 1/3
    /// to a few decimals.
    private static let tolerance = 0.05

    let operations: [SymmetryOperation]
    let cell: Cell
    /// Cell vectors along which the structure repeats, counted from the first.
    var periodicDim = 3

    private var basis: simd_double3x3 { simd_double3x3(SIMD3(cell.a), SIMD3(cell.b), SIMD3(cell.c)) }

    /// The atoms of the cell and for each the index of the site that it comes from, or nil when
    /// there are more than `limit`.
    func expand(_ sites: [Site], limit: Int = Scene.superCellAtomCap) -> (atoms: [Atom], origins: [Int])? {
        let basis = self.basis
        var occupied = OccupiedPositions(basis: basis, periodicDim: periodicDim, tolerance: Self.tolerance)
        var atoms: [Atom] = []
        var origins: [Int] = []
        for (index, site) in sites.enumerated() {
            let position = settled(site.position, basis: basis)
            for operation in operations {
                let image = wrapped(operation(position))
                guard occupied.insert(image, atomicNumber: site.atomicNumber, label: site.label) else { continue }
                guard atoms.count < limit else { return nil }
                atoms.append(Atom(coord: SIMD3<Float>(basis * image), atomicNumber: site.atomicNumber,
                                  label: site.label))
                origins.append(index)
            }
        }
        return (atoms, origins)
    }

    /// Moves a position onto the symmetry element that it almost lies on: the mean of all images
    /// that count as the same atom.
    private func settled(_ position: SIMD3<Double>, basis: simd_double3x3) -> SIMD3<Double> {
        var sum = SIMD3<Double>()
        var count = 0.0
        for operation in operations {
            let offset = nearest(operation(position) - position)
            if simd_length(basis * offset) <= Self.tolerance {
                sum += offset
                count += 1
            }
        }
        return count > 0 ? position + sum / count : position
    }

    /// The shortest difference between two positions in a periodic cell.
    private func nearest(_ difference: SIMD3<Double>) -> SIMD3<Double> {
        var result = difference
        for axis in 0..<periodicDim { result[axis] -= result[axis].rounded() }
        return result
    }

    private func wrapped(_ position: SIMD3<Double>) -> SIMD3<Double> {
        var result = position
        for axis in 0..<periodicDim {
            result[axis] -= result[axis].rounded(.down)
            // Rounding must not split the atoms of one plane between two sides of the cell.
            if result[axis] > 1 - 1e-6 { result[axis] = 0 }
        }
        return result
    }
}

/// Remembers positions in a grid, so that a search takes the same time however many there are.
private struct OccupiedPositions {
    private struct Bin: Hashable {
        var atomicNumber: Int
        /// Tells unknown elements apart.
        var label: String?
        var x: Int
        var y: Int
        var z: Int
    }

    private let basis: simd_double3x3
    private let periodicDim: Int
    private let tolerance: Double
    /// The tolerance as fractions of the cell.
    private let reach: SIMD3<Double>
    private let binCounts: SIMD3<Double>
    private var positions: [Bin: [SIMD3<Double>]] = [:]

    init(basis: simd_double3x3, periodicDim: Int, tolerance: Double) {
        self.basis = basis
        self.periodicDim = periodicDim
        self.tolerance = tolerance
        // The rows of the inverse are as long as one over the distance of opposite faces.
        let inverse = basis.inverse.transpose
        let heights = SIMD3(1 / simd_length(inverse[0]), 1 / simd_length(inverse[1]), 1 / simd_length(inverse[2]))
        // Half a period reaches every bin, however flat the cell.
        reach = simd_min(tolerance / heights, SIMD3(repeating: 0.5))
        // Bins of about 0.5 Å: few positions are near the edge of one, and few share one.
        binCounts = simd_clamp((heights * 2).rounded(.down), SIMD3(repeating: 1), SIMD3(repeating: 1e6))
    }

    /// Adds a position unless one of the same element is there already.
    mutating func insert(_ position: SIMD3<Double>, atomicNumber: Int, label: String) -> Bool {
        let low = ((position - reach) * binCounts).rounded(.down)
        let high = ((position + reach) * binCounts).rounded(.down)
        let name = atomicNumber == 0 ? label : nil
        for x in Int(low.x)...Int(high.x) {
            for y in Int(low.y)...Int(high.y) {
                for z in Int(low.z)...Int(high.z) {
                    let bin = Bin(atomicNumber: atomicNumber, label: name,
                                  x: wrapped(x, 0), y: wrapped(y, 1), z: wrapped(z, 2))
                    if positions[bin]?.contains(where: { isSame($0, position) }) == true { return false }
                }
            }
        }
        let home = (position * binCounts).rounded(.down)
        let bin = Bin(atomicNumber: atomicNumber, label: name,
                      x: wrapped(Int(home.x), 0), y: wrapped(Int(home.y), 1), z: wrapped(Int(home.z), 2))
        positions[bin, default: []].append(position)
        return true
    }

    private func isSame(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Bool {
        var difference = a - b
        for axis in 0..<periodicDim { difference[axis] -= difference[axis].rounded() }
        return simd_length(basis * difference) <= tolerance
    }

    private func wrapped(_ bin: Int, _ axis: Int) -> Int {
        guard axis < periodicDim else { return bin }
        let count = Int(binCounts[axis])
        return ((bin % count) + count) % count
    }
}
