import simd

/// A group of drawn atoms that lie close together, with the bonds that start at
/// them. Groups outside the view are skipped, and each group gets the level of
/// detail that suits its distance, which keeps very large structures fluent.
struct AtomCluster {
    var atoms: Range<Int>
    var bonds: Range<Int> = 0..<0
    let center: SIMD3<Float>
    /// Encloses the centers of the atoms.
    let radius: Float
}

enum AtomClusters {
    /// Smaller structures are drawn as one group.
    static let minimumCount = 4_000
    private static let targetSize = 1_000

    /// Sorts positions into groups. `order` lists the positions group by group and
    /// the atom ranges of `clusters` refer to it. All positions must be finite.
    static func make(_ positions: [SIMD3<Float>]) -> (order: [Int], clusters: [AtomCluster]) {
        guard let first = positions.first else { return ([], []) }
        guard positions.count > minimumCount else {
            return (Array(positions.indices), [cluster(positions, range: positions.indices)])
        }
        var low = first, high = first
        for position in positions {
            low = simd_min(low, position)
            high = simd_max(high, position)
        }
        let extent = simd_max(high - low, SIMD3(repeating: 1))
        let volume = extent.x * extent.y * extent.z
        let edge = cbrtf(volume * Float(targetSize) / Float(positions.count))
        let counts = SIMD3<Int>(cells(extent.x, edge), cells(extent.y, edge), cells(extent.z, edge))
        func cell(_ index: Int) -> Int {
            let place = (positions[index] - low) / extent
            let x = min(Int(place.x * Float(counts.x)), counts.x - 1)
            let y = min(Int(place.y * Float(counts.y)), counts.y - 1)
            let z = min(Int(place.z * Float(counts.z)), counts.z - 1)
            return x + counts.x * (y + counts.y * z)
        }
        let groups = counts.x * counts.y * counts.z
        let (order, starts) = sorted(count: positions.count, groups: groups, groupOf: cell)
        let arranged = order.map { positions[$0] }
        let ranges = (0..<groups).map { starts[$0]..<starts[$0 + 1] }
        return (order, ranges.filter { !$0.isEmpty }.map { cluster(arranged, range: $0) })
    }

    /// Counting sort that keeps the order within each group. The items of group `g`
    /// end up at `starts[g]..<starts[g + 1]`.
    static func sorted(count: Int, groups: Int, groupOf: (Int) -> Int) -> (order: [Int], starts: [Int]) {
        let group = (0..<count).map(groupOf)
        var starts = [Int](repeating: 0, count: groups + 1)
        for index in group { starts[index + 1] += 1 }
        for index in 0..<groups { starts[index + 1] += starts[index] }
        var next = starts
        var order = [Int](repeating: 0, count: count)
        for item in 0..<count {
            order[next[group[item]]] = item
            next[group[item]] += 1
        }
        return (order, starts)
    }

    private static func cells(_ extent: Float, _ edge: Float) -> Int {
        Int(min(max((extent / edge).rounded(.up), 1), 64))
    }

    private static func cluster(_ positions: [SIMD3<Float>], range: Range<Int>) -> AtomCluster {
        var low = positions[range.lowerBound], high = low
        for position in positions[range] {
            low = simd_min(low, position)
            high = simd_max(high, position)
        }
        return AtomCluster(atoms: range, center: (low + high) / 2, radius: simd_distance(low, high) / 2)
    }
}

/// The part of space that a view shows, as six planes that face inwards.
struct ViewVolume {
    private var planes: [SIMD4<Float>] = []

    init(view: float4x4, proj: float4x4) {
        let rows = (proj * view).transpose.columns
        let candidates = [rows.3 + rows.0, rows.3 - rows.0, rows.3 + rows.1, rows.3 - rows.1,
                          rows.2, rows.3 - rows.2]
        planes = candidates.compactMap { plane in
            let length = simd_length(plane.xyz)
            return length > 0 ? plane / length : nil
        }
    }

    func intersects(center: SIMD3<Float>, radius: Float) -> Bool {
        let point = SIMD4<Float>(center, 1)
        return planes.allSatisfy { simd_dot($0, point) >= -radius }
    }
}
