import Foundation
import simd

/// The horizontal axis of a band structure: where each k-point lies along the path, where the path
/// is interrupted, and which points have a name.
struct BandPath {
    struct Mark: Equatable {
        let position: Double
        let name: String
    }

    /// One position per k-point of a spin channel, in the unit of the k-points.
    let positions: [Double]
    /// The parts of the path that are connected.
    let stretches: [Range<Int>]
    let marks: [Mark]

    /// Nil when the k-points do not follow lines, as in a mesh or a list of special points: joining
    /// them would draw bands that do not exist.
    init?(_ bands: BandStructure, marking extraMarks: [Int] = []) {
        let count = bands.kPointsPerSpin
        guard bands.hasValidChannelLayout, !bands.isMesh, count > 1 else { return nil }
        let points = Array(bands.kPoints[0..<count])
        let places = Self.places(of: points, in: bands)
        guard places.allSatisfy(\.isFinite) else { return nil }
        let steps = [Float(0)] + zip(places.dropFirst(), places).map { simd_distance($0, $1) }
        let jumps = Self.jumps(in: steps)
        let corners = Self.corners(in: places, jumps: jumps)
        let hasNames = points.contains { !$0.label.isEmpty }
        guard hasNames || count < 8 || corners.count * 5 <= count * 2 else { return nil }

        var positions = [0.0]
        var stretches: [Range<Int>] = []
        var start = 0
        for index in 1..<count {
            // The two ends of an interruption share one place on the axis.
            let isJump = jumps.contains(index)
            positions.append(positions[index - 1] + (isJump ? 0 : Double(steps[index])))
            if isJump {
                stretches.append(start..<index)
                start = index
            }
        }
        stretches.append(start..<count)
        guard let length = positions.last, length > 0 else { return nil }
        self.positions = positions
        self.stretches = stretches

        let named = Set(points.indices.filter { !points[$0].label.isEmpty })
        let extra = Set(extraMarks.filter { points.indices.contains($0) })
        let turns = corners.union(jumps).union(jumps.map { $0 - 1 }).union([0, count - 1])
        let marked = hasNames ? named.union(extra) : turns.union(extra)
        marks = Self.marks(at: marked.sorted(), points: points, positions: positions, hasNames: hasNames)
    }

    /// The k-point closest to a position on the axis.
    func index(closestTo position: Double) -> Int {
        var low = 0
        var high = positions.count - 1
        while high - low > 1 {
            let middle = (low + high) / 2
            if positions[middle] <= position { low = middle } else { high = middle }
        }
        return position - positions[low] <= positions[high] - position ? low : high
    }

    /// Cartesian coordinates, as far as the reciprocal lattice is known.
    private static func places(of points: [BandKPoint], in bands: BandStructure) -> [SIMD3<Float>] {
        guard bands.kPointsAreCrystal, let basis = bands.reciprocal, basis.count == 3 else { return points.map(\.k) }
        return points.map { point in
            let first = basis[0] * point.k.x
            let second = basis[1] * point.k.y
            return first + second + basis[2] * point.k.z
        }
    }

    /// The k-points that start a new part of the path: the step to them is much longer than the ones
    /// before and after it.
    private static func jumps(in steps: [Float]) -> Set<Int> {
        guard steps.count > 3 else { return [] }
        return Set((2..<(steps.count - 1)).filter { index in
            let before = steps[1..<index].last { $0 > 0 }
            let after = steps[(index + 1)...].first { $0 > 0 }
            guard let before, let after else { return false }
            return steps[index] > 5 * max(before, after)
        })
    }

    /// The k-points where the path turns.
    private static func corners(in places: [SIMD3<Float>], jumps: Set<Int>) -> Set<Int> {
        guard places.count > 2 else { return [] }
        return Set((1..<(places.count - 1)).filter { index in
            guard !jumps.contains(index), !jumps.contains(index + 1) else { return false }
            let arriving = places[index] - places[index - 1]
            let leaving = places[index + 1] - places[index]
            let lengths = simd_length(arriving) * simd_length(leaving)
            return lengths > 0 && simd_dot(arriving, leaving) < 0.9995 * lengths
        })
    }

    /// Points that share a place share a mark, such as "U|K".
    private static func marks(at indices: [Int], points: [BandKPoint], positions: [Double], hasNames: Bool) -> [Mark] {
        let names = hasNames ? KPointName.display(indices.map { points[$0].label })
            : indices.map { coordinates(of: points[$0].k) }
        let length = positions.last ?? 1
        var marks: [Mark] = []
        for (index, name) in zip(indices, names) {
            guard let last = marks.last, positions[index] - last.position < length * 1e-6 else {
                marks.append(Mark(position: positions[index], name: name))
                continue
            }
            guard name != last.name, !name.isEmpty else { continue }
            let joined = last.name.isEmpty ? name : "\(last.name)|\(name)"
            marks[marks.count - 1] = Mark(position: last.position, name: joined)
        }
        return marks
    }

    /// The coordinates stand in for a name that the file does not give, except for Γ.
    private static func coordinates(of k: SIMD3<Float>) -> String {
        if simd_length(k) < 1e-5 { return "Γ" }
        return (0..<3).map { axis in
            var text = PlotTicks.number(Double(k[axis]), decimals: 2)
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
            return text.isEmpty || text == "−" ? "0" : text
        }.joined(separator: " ")
    }
}
