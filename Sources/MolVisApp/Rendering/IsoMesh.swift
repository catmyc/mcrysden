import Foundation
import simd

/// The surface where a field has a given value, as triangles found by marching cubes.
struct IsoMesh {
    /// `MeshVertex` values in a row: 9 numbers per vertex, 3 vertices per triangle.
    private(set) var vertices: [Float] = []
    /// The surface has more than `maxTriangles`. There are no vertices then, because a
    /// part of a surface would mislead.
    private(set) var overflow = false

    static let maxTriangles = 5_000_000
    static let empty = IsoMesh()

    var triangleCount: Int { vertices.count / IsoMesh.floatsPerTriangle }

    private static let floatsPerTriangle = 27

    private init() {}

    /// The surface where `sign * field` equals `isoLevel`, with normals that point to
    /// lower values. A damaged field gives an empty mesh.
    init(field: ScalarField, isoLevel: Float, sign: Float = 1, color: SIMD3<Float> = SIMD3<Float>(0.3, 0.6, 1.0)) {
        guard let cubes = CubeLayers(field, level: isoLevel, sign: sign, color: color) else { return }
        field.values.withUnsafeBufferPointer { values in
            // Layers of cubes do not depend on each other. They are counted first, so that
            // each can then write its triangles to the right place.
            var counts = [Int](repeating: 0, count: cubes.count)
            counts.withUnsafeMutableBufferPointer { counts in
                let counts = counts.baseAddress!
                DispatchQueue.concurrentPerform(iterations: cubes.count) { layer in
                    counts[layer] = cubes.triangleCount(layer: layer, values)
                }
            }
            var starts = [0]
            for count in counts { starts.append(starts[starts.count - 1] + count) }
            let total = starts[cubes.count]
            guard total <= IsoMesh.maxTriangles else { return overflow = true }
            guard total > 0 else { return }
            vertices = [Float](unsafeUninitializedCapacity: total * IsoMesh.floatsPerTriangle) { buffer, used in
                used = total * IsoMesh.floatsPerTriangle
                buffer.baseAddress!.withMemoryRebound(to: MeshVertex.self, capacity: total * 3) { output in
                    DispatchQueue.concurrentPerform(iterations: cubes.count) { layer in
                        cubes.writeTriangles(layer: layer, values, to: output + starts[layer] * 3)
                    }
                }
            }
        }
    }
}

/// A field cut into cubes of eight neighboring grid points, layer by layer along z.
private struct CubeLayers {
    /// Number of layers.
    let count: Int

    private let points: SIMD3<Int>
    /// Distance in memory between neighbors along each axis.
    private let strides: SIMD3<Int>
    private let origin: SIMD3<Float>
    /// Vectors from one grid point to the next.
    private let steps: simd_float3x3
    /// Turns slopes along the axes into a gradient in space.
    private let gradientFromSlopes: simd_float3x3
    private let level: Float
    private let sign: Float
    private let color: SIMD3<Float>
    // Kept here because global tables are slower to reach.
    private let edges = CubeLayers.edgeTable
    private let cutEdges = marchingCubeEdgeTable
    private let triangleCounts = CubeLayers.triangleCountTable
    private let triangleEdges = CubeLayers.triangleEdgeTable

    /// The twelve edges of a cube in the order of the tables: first end and axis.
    /// Cubes that share an edge see it from the same end, so their points agree exactly.
    private static let edgeTable: [(start: SIMD3<Int>, axis: Int)] = [
        (SIMD3(0, 0, 0), 1), (SIMD3(0, 1, 0), 0), (SIMD3(1, 0, 0), 1), (SIMD3(0, 0, 0), 0),
        (SIMD3(0, 0, 1), 1), (SIMD3(0, 1, 1), 0), (SIMD3(1, 0, 1), 1), (SIMD3(0, 0, 1), 0),
        (SIMD3(0, 0, 0), 2), (SIMD3(0, 1, 0), 2), (SIMD3(1, 1, 0), 2), (SIMD3(1, 0, 0), 2)
    ]
    private static let triangleCountTable = marchingCubeTriTable.map { row in row.prefix { $0 >= 0 }.count / 3 }
    /// Three edges for each of up to five triangles, 16 numbers for each kind of cube.
    private static let triangleEdgeTable = marchingCubeTriTable.flatMap { row in row.map { Int($0) } }

    /// nil for a field that has no volume or whose numbers do not fit its size.
    init?(_ field: ScalarField, level: Float, sign: Float, color: SIMD3<Float>) {
        let size = SIMD3<Double>(Double(field.nx), Double(field.ny), Double(field.nz))
        guard field.nx > 1, field.ny > 1, field.nz > 1, field.vec.count >= 3,
              size.x * size.y * size.z == Double(field.values.count),
              level.isFinite, sign.isFinite, sign != 0, color.isFinite, field.origin.isFinite,
              field.vec.prefix(3).allSatisfy(\.isFinite), field.values.allSatisfy(\.isFinite) else { return nil }
        count = field.nz - 1
        points = SIMD3(field.nx, field.ny, field.nz)
        strides = SIMD3(1, field.nx, field.nx * field.ny)
        origin = field.origin
        steps = simd_float3x3(field.vec[0] / Float(field.nx - 1), field.vec[1] / Float(field.ny - 1),
                              field.vec[2] / Float(field.nz - 1))
        gradientFromSlopes = steps.inverse.transpose
        self.level = level
        self.sign = sign
        self.color = color
    }

    func triangleCount(layer: Int, _ values: UnsafeBufferPointer<Float>) -> Int {
        var total = 0
        forEachCut(layer: layer, values) { _, _, kind in total += triangleCounts[kind] }
        return total
    }

    func writeTriangles(layer: Int, _ values: UnsafeBufferPointer<Float>, to output: UnsafeMutablePointer<MeshVertex>) {
        var next = output
        var crossings = [MeshVertex](repeating: MeshVertex(.zero, normal: .zero, color: .zero), count: 12)
        forEachCut(layer: layer, values) { x, y, kind in
            for edge in 0..<12 where cutEdges[kind] & (1 << UInt16(edge)) != 0 {
                crossings[edge] = crossing(edge, of: SIMD3(x, y, layer), values)
            }
            for corner in 0..<triangleCounts[kind] * 3 {
                next.initialize(to: crossings[triangleEdges[kind * 16 + corner]])
                next += 1
            }
        }
    }

    /// Calls `body` for each cube that the surface cuts. One bit of `kind` for every
    /// corner says whether its value is below the level.
    @inline(__always)
    private func forEachCut(layer: Int, _ values: UnsafeBufferPointer<Float>,
                            _ body: (_ x: Int, _ y: Int, _ kind: Int) -> Void) {
        for y in 0..<points.y - 1 {
            let near = y * strides.y + layer * strides.z, far = near + strides.y
            let nearAbove = near + strides.z, farAbove = far + strides.z
            for x in 0..<points.x - 1 {
                var kind = 0
                if sign * values[near + x] < level { kind |= 1 }
                if sign * values[far + x] < level { kind |= 2 }
                if sign * values[far + x + 1] < level { kind |= 4 }
                if sign * values[near + x + 1] < level { kind |= 8 }
                if sign * values[nearAbove + x] < level { kind |= 16 }
                if sign * values[farAbove + x] < level { kind |= 32 }
                if sign * values[farAbove + x + 1] < level { kind |= 64 }
                if sign * values[nearAbove + x + 1] < level { kind |= 128 }
                if kind != 0, kind != 255 { body(x, y, kind) }
            }
        }
    }

    /// The point where the surface crosses an edge of a cube.
    private func crossing(_ edge: Int, of cube: SIMD3<Int>, _ values: UnsafeBufferPointer<Float>) -> MeshVertex {
        let (corner, axis) = edges[edge]
        let start = cube &+ corner
        var end = start
        end[axis] += 1
        let first = values[index(start)], second = values[index(end)]
        let share = min(max((level / sign - first) / (second - first), 0), 1)
        var place = SIMD3<Float>(Float(start.x), Float(start.y), Float(start.z))
        place[axis] += share

        let slope = slopes(at: start, values)
        let gradient = gradientFromSlopes * (slope + (slopes(at: end, values) - slope) * share)
        let length = simd_length(gradient)
        let isUsable = length > 0 && length.isFinite
        let normal = isUsable ? gradient * (sign < 0 ? 1 : -1) / length : SIMD3<Float>(0, 0, 1)
        return MeshVertex(origin + steps * place, normal: normal, color: color)
    }

    /// Change of the field per grid step, from the neighbors on both sides.
    private func slopes(at point: SIMD3<Int>, _ values: UnsafeBufferPointer<Float>) -> SIMD3<Float> {
        let here = index(point)
        var slope = SIMD3<Float>.zero
        for axis in 0..<3 {
            let back = point[axis] > 0 ? 1 : 0, ahead = point[axis] + 1 < points[axis] ? 1 : 0
            let change = values[here + ahead * strides[axis]] - values[here - back * strides[axis]]
            slope[axis] = change / Float(back + ahead)
        }
        return slope
    }

    private func index(_ point: SIMD3<Int>) -> Int {
        point.x + point.y * strides.y + point.z * strides.z
    }
}
