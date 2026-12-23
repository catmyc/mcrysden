import Foundation
import simd

/// The operations of a space group on the crystal coordinates of its conventional cell.
struct SpaceGroup {
    let number: Int
    let operations: [SymmetryOperation]

    /// `setting` is the start of spglib's name for one: "b1" and "c2" name the unique axis
    /// and the cell choice of a monoclinic group, "R" and "H" the axes of a rhombohedral
    /// one, "2" the second origin. The first setting counts when the group has none of
    /// that name. Throws a `TextProblem` without a line.
    init(_ number: Int, setting: String) throws {
        let settings = SpaceGroupSetting.all.filter { $0.number == number }
        guard let chosen = settings.first(where: { $0.choice.hasPrefix(setting) }) ?? settings.first else {
            throw TextProblem(reason: "there is no space group \(number)")
        }
        self.number = number
        operations = chosen.operations
    }

    /// The translations that make a centred cell out of a primitive one, with zero among them.
    var centring: [SIMD3<Double>] {
        operations.filter { $0.rotation == matrix_identity_double3x3 }.map(\.translation)
    }

    /// Whether the operations leave a lattice as it is. `axes` are the vectors of the
    /// conventional cell and `cell` those of the primitive one.
    func fits(axes: simd_double3x3, cell: simd_double3x3) -> Bool {
        let cells = abs(axes.determinant / cell.determinant).rounded()
        guard Int(cells) == centring.count else { return false }
        let toCell = cell.inverse * axes
        let isCentred = centring.allSatisfy { shift in
            let steps = toCell * shift
            return simd_length(steps - rounding(steps)) < 1e-3
        }
        // A rotation keeps all lengths and angles.
        let metric = axes.transpose * axes
        let tolerance = 1e-3 * max(metric[0][0], metric[1][1], metric[2][2])
        return isCentred && operations.allSatisfy { operation in
            let rotated = operation.rotation.transpose * metric * operation.rotation
            return (0..<3).allSatisfy { simd_length(rotated[$0] - metric[$0]) < tolerance }
        }
    }

    private func rounding(_ vector: SIMD3<Double>) -> SIMD3<Double> { vector.rounded(.toNearestOrAwayFromZero) }

    /// The distinct places, in crystal coordinates of `cell`, that the operations make of one.
    /// Places within 0.05 Å are one: a coordinate such as 0.3333 is not exact.
    func orbit(of position: SIMD3<Double>, axes: simd_double3x3, cell: simd_double3x3) -> [SIMD3<Double>] {
        let toCell = cell.inverse * axes
        var orbit: [SIMD3<Double>] = []
        for operation in operations {
            let moved: SIMD3<Double> = operation.rotation * position + operation.translation
            let place = toCell * moved
            let isKnown = orbit.contains { other in
                let difference = place - other
                return simd_length(cell * (difference - rounding(difference))) < 0.05
            }
            // Slightly negative numbers stay next to 0 instead of moving to the other side.
            if !isKnown { orbit.append(place - (place + 1e-6).rounded(.down)) }
        }
        return orbit
    }
}
