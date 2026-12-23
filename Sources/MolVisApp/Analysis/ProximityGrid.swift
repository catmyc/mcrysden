import Foundation
import simd

/// Finds the atoms within a fixed distance of a point, across periodic boundaries.
///
/// The atoms are sorted into boxes at least as wide as the search distance, so a search looks only
/// at the box of the point and at the boxes next to it.
struct ProximityGrid {
    private let cutoff: Double
    private let atomIndices: [Int]
    private let points: [SIMD3<Double>]
    private let cell: Cell?
    /// The first this many cell vectors repeat. 0 without a usable cell.
    private let periodicDim: Int
    /// Turns a position into coordinates along the cell vectors, and back.
    private let toGrid: simd_double3x3
    private let toSpace: simd_double3x3
    /// True if rounding to the next cell always finds the nearest image within `cutoff`.
    private let isRoundingExact: Bool

    private let origin: SIMD3<Double>
    private let extent: SIMD3<Double>
    private let boxes: SIMD3<Int>
    /// `order[start[box]..<start[box + 1]]` are the atoms of a box.
    private let start: [Int32]
    private let order: [Int32]

    /// - Parameter indices: The atoms that can be found. Others are left out.
    init(atoms: [Atom], indices: [Int], cutoff: Float, cell: Cell?, periodicDim: Int) {
        let usable = indices.filter { atoms[$0].coord.isFinite }
        let inverse = periodicDim > 0 ? cell?.inverseMatrix : nil
        let matrix = inverse ?? matrix_identity_double3x3
        let repeating = inverse == nil ? 0 : min(3, periodicDim)

        // Distance between the planes on which one grid coordinate is a whole number.
        let rows = matrix.transpose.columns
        let spacing = SIMD3<Double>(1 / length(rows.0), 1 / length(rows.1), 1 / length(rows.2))
        var smallest = Double.infinity
        for axis in 0..<repeating { smallest = min(smallest, spacing[axis]) }

        // Repeating axes run from 0 to 1. The others hold the atoms where they are.
        var coordinates = usable.map { matrix * atoms[$0].coord.double }
        var low = SIMD3<Double>(repeating: 0)
        var size = SIMD3<Double>(repeating: 1)
        for axis in 0..<3 {
            if axis < repeating {
                for index in coordinates.indices { coordinates[index][axis] -= floor(coordinates[index][axis]) }
            } else {
                let values = coordinates.map { $0[axis] }
                low[axis] = values.min() ?? 0
                size[axis] = (values.max() ?? 0) - low[axis]
            }
        }

        // More boxes than this would only cost memory. Wider boxes stay correct.
        let mostBoxes = Double(min(64, Int(cbrt(Double(usable.count) * 4)) + 1))
        var boxes = SIMD3<Int>(1, 1, 1)
        for axis in 0..<3 {
            let wanted = size[axis] * spacing[axis] / Double(cutoff)
            if wanted.isFinite, wanted > 1 { boxes[axis] = Int(min(wanted, mostBoxes)) }
        }

        // Counting sort: the size of each box, then where it starts, then the atoms.
        var boxOf = [Int](repeating: 0, count: usable.count)
        var start = [Int32](repeating: 0, count: boxes.x * boxes.y * boxes.z + 1)
        for (index, coordinate) in coordinates.enumerated() {
            var box = SIMD3<Int>(0, 0, 0)
            for axis in 0..<3 where boxes[axis] > 1 {
                let position = (coordinate[axis] - low[axis]) / size[axis] * Double(boxes[axis])
                box[axis] = min(boxes[axis] - 1, max(0, Int(position)))
            }
            boxOf[index] = (box.x * boxes.y + box.y) * boxes.z + box.z
            start[boxOf[index] + 1] += 1
        }
        for box in 1..<start.count { start[box] += start[box - 1] }
        var next = start
        var order = [Int32](repeating: 0, count: usable.count)
        for index in usable.indices {
            order[Int(next[boxOf[index]])] = Int32(index)
            next[boxOf[index]] += 1
        }

        self.cutoff = Double(cutoff)
        self.atomIndices = usable
        self.points = usable.map { atoms[$0].coord.double }
        self.cell = cell
        self.periodicDim = repeating
        self.toGrid = matrix
        self.toSpace = matrix.inverse
        self.isRoundingExact = smallest >= 2 * Double(cutoff)
        self.origin = low
        self.extent = size
        self.boxes = boxes
        self.start = start
        self.order = order
    }

    /// Calls `body` with each atom within the search distance of `point` and with the vector from
    /// `point` to the nearest image of that atom.
    func visit(near point: SIMD3<Float>, _ body: (_ atom: Int, _ offset: SIMD3<Double>) -> Void) {
        guard point.isFinite, !order.isEmpty else { return }
        let from = point.double
        let center = toGrid * from
        let xs = neighborBoxes(of: center.x, axis: 0)
        let ys = neighborBoxes(of: center.y, axis: 1)
        let zs = neighborBoxes(of: center.z, axis: 2)
        for x in xs {
            for y in ys {
                for z in zs {
                    let box = (x * boxes.y + y) * boxes.z + z
                    for slot in Int(start[box])..<Int(start[box + 1]) {
                        let index = Int(order[slot])
                        guard let offset = nearestOffset(from: from, to: points[index]),
                              length_squared(offset) <= cutoff * cutoff else { continue }
                        body(atomIndices[index], offset)
                    }
                }
            }
        }
    }

    /// The boxes along one axis that can hold atoms within the search distance, each one once.
    private func neighborBoxes(of coordinate: Double, axis: Int) -> [Int] {
        let count = boxes[axis]
        guard count > 1 else { return [0] }
        if axis < periodicDim {
            guard count > 2 else { return [0, 1] }
            let wrapped = coordinate - floor(coordinate)
            let box = min(count - 1, max(0, Int(wrapped * Double(count))))
            return [(box + count - 1) % count, box, (box + 1) % count]
        }
        let position = (coordinate - origin[axis]) / extent[axis] * Double(count)
        let box = Int(floor(min(max(position, -2), Double(count + 1))))
        let first = max(0, box - 1)
        let last = min(count - 1, box + 1)
        return first <= last ? Array(first...last) : []
    }

    private func nearestOffset(from: SIMD3<Double>, to: SIMD3<Double>) -> SIMD3<Double>? {
        guard periodicDim > 0 else { return to - from }
        guard isRoundingExact else {
            return PeriodicGeometry.minimumImageDisplacement(from: from.float, to: to.float, cell: cell,
                                                             periodicDim: periodicDim)?.double
        }
        let offset = to - from
        let steps = toGrid * offset
        var cells = SIMD3<Double>(repeating: 0)
        for axis in 0..<periodicDim { cells[axis] = steps[axis].rounded() }
        return offset - toSpace * cells
    }
}
