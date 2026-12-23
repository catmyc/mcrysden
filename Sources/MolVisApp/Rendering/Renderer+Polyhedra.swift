import Metal
import simd

/// Matches `PolyhedronVertex` in the shaders, which has no padding.
struct PolyhedronVertex {
    var x, y, z: Float
    var normalX, normalY, normalZ: Float
    var atom: UInt32

    init(_ position: SIMD3<Float>, normal: SIMD3<Float>, atom: Int) {
        (x, y, z) = (position.x, position.y, position.z)
        (normalX, normalY, normalZ) = (normal.x, normal.y, normal.z)
        self.atom = UInt32(atom)
    }
}

struct PolyhedraBuffer {
    let vertices: MTLBuffer?
    let vertexCount: Int
}

/// The polyhedral display mode: one convex cell around every atom with at least
/// three bonded neighbors, bounded by the planes halfway to them.
extension Renderer {
    func drawPolyhedra(_ pass: ViewPass) throws {
        let polyhedra = try cached(\.polyhedra, makePolyhedra)
        guard polyhedra.vertexCount > 0 else { return }
        pass.encoder.setRenderPipelineState(pass.pipelines.polyhedron)
        pass.encoder.setVertexBuffer(polyhedra.vertices, offset: 0, index: 0)
        pass.encoder.setVertexBuffer(try atomColorBuffer(), offset: 0, index: 4)
        pass.encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: polyhedra.vertexCount)
    }

    private func makePolyhedra() throws -> PolyhedraBuffer {
        let neighbors = neighborPositions()
        var vertices: [PolyhedronVertex] = []
        for (place, source) in try structureBuffers().sources.enumerated() {
            guard let corners = Geometry.polyhedronFaces(center: scene.atoms[source].coord,
                                                         neighbors: neighbors[source]) else { continue }
            for first in stride(from: 0, to: corners.count, by: 3) {
                let triangle = corners[first..<first + 3]
                let normal = normalize(cross(corners[first + 1] - corners[first], corners[first + 2] - corners[first]))
                vertices += triangle.map { PolyhedronVertex($0, normal: normal, atom: place) }
            }
        }
        return PolyhedraBuffer(vertices: try makeBuffer(vertices), vertexCount: vertices.count)
    }

    /// Bonded neighbors of every atom, the nearest first.
    private func neighborPositions() -> [[SIMD3<Float>]] {
        let atoms = scene.atoms
        var neighbors = [[SIMD3<Float>]](repeating: [], count: atoms.count)
        for bond in scene.bonds {
            guard let displacement = scene.directBondDisplacement(for: bond) else { continue }
            neighbors[bond.i].append(atoms[bond.i].coord + displacement)
            neighbors[bond.j].append(atoms[bond.j].coord - displacement)
        }
        for index in neighbors.indices {
            let center = atoms[index].coord
            neighbors[index].sort { simd_distance_squared($0, center) < simd_distance_squared($1, center) }
        }
        return neighbors
    }
}
