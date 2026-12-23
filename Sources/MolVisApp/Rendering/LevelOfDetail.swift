import Metal
import simd

/// Chooses how finely spheres and cylinders are divided from their size on
/// screen, so that small shapes stay cheap and large ones stay round.
enum LevelOfDetail {
    /// Accepted distance in pixels between a drawn outline and the true circle.
    static let tolerance: Float = 0.1
    /// Available divisions of a full turn. A short list keeps the meshes reusable.
    static let steps = [6, 8, 12, 16, 24, 32, 48, 64, 96, 128]

    /// Divisions of a sphere's outline. `tessellation` is the user's setting, 0 for
    /// automatic; it is not exceeded, and applies as long as it can be seen.
    static func sphere(pixelRadius: Float, tessellation: Int) -> Int {
        guard tessellation > 0 else { return division(pixelRadius: pixelRadius, tolerance: tolerance) }
        let chosen = min(max(2 * tessellation + 4, steps[0]), 100)
        return min(chosen, division(pixelRadius: pixelRadius, tolerance: tolerance / 10))
    }

    /// Divisions of a bond around its axis. Its outline is exact in any case, so
    /// only the shading depends on this number.
    static func cylinder(pixelRadius: Float, tessellation: Int) -> Int {
        guard tessellation > 0 else { return division(pixelRadius: pixelRadius, tolerance: tolerance * 2) }
        let chosen = min(max(tessellation, steps[0]), 48)
        return min(chosen, division(pixelRadius: pixelRadius, tolerance: tolerance / 10))
    }

    /// Smallest division whose polygon stays within `tolerance` of a circle. The
    /// polygon straddles the circle, so only half of its sagitta shows.
    private static func division(pixelRadius: Float, tolerance: Float) -> Int {
        guard pixelRadius.isFinite, pixelRadius > 0 else { return steps[0] }
        let needed = Float.pi * (pixelRadius / (4 * tolerance)).squareRoot()
        return steps.first { Float($0) >= needed } ?? steps[steps.count - 1]
    }
}

/// Meshes for the half of a sphere or cylinder that faces the viewer. The vertex
/// functions `atom_v` and `bond_v` place them.
final class RoundMeshes {
    struct Mesh {
        let vertices: MTLBuffer
        let indices: MTLBuffer
        let indexCount: Int
    }

    private let device: MTLDevice
    private var spheres: [Int: Mesh] = [:]
    private var cylinders: [Int: Mesh] = [:]

    init(device: MTLDevice) { self.device = device }

    func sphere(division: Int) throws -> Mesh {
        if let mesh = spheres[division] { return mesh }
        let mesh = try upload(Self.halfSphere(division: division))
        spheres[division] = mesh
        return mesh
    }

    func cylinder(division: Int) throws -> Mesh {
        if let mesh = cylinders[division] { return mesh }
        let mesh = try upload(Self.halfCylinder(division: division))
        cylinders[division] = mesh
        return mesh
    }

    typealias Shape = (vertices: [SIMD4<Float>], indices: [UInt16])

    /// Rings around the view axis, from the middle vertex to the rim.
    static func halfSphere(division: Int) -> Shape {
        let rings = max(1, (division + 5) / 6)
        // Puts the corners of the outline as far outside the circle as its edges lie inside.
        let outline = 2 / (1 + cos(Float.pi / Float(division)))
        var vertices = [SIMD4<Float>(1, 0, 0, 1)]
        for ring in 1...rings {
            for step in 0..<division {
                let angle = 2 * Float.pi * Float(step) / Float(division)
                vertices.append(SIMD4(cos(angle), sin(angle), Float(ring) / Float(rings), outline))
            }
        }
        var indices: [UInt16] = []
        func vertex(_ ring: Int, _ step: Int) -> UInt16 {
            ring == 0 ? 0 : UInt16(1 + (ring - 1) * division + step % division)
        }
        for step in 0..<division {
            indices += [vertex(0, 0), vertex(1, step), vertex(1, step + 1)]
            for ring in 1..<rings {
                indices += [vertex(ring, step), vertex(ring + 1, step), vertex(ring + 1, step + 1)]
                indices += [vertex(ring, step), vertex(ring + 1, step + 1), vertex(ring, step + 1)]
            }
        }
        return (vertices, indices)
    }

    /// Strips along the axis, from one side of the outline to the other.
    static func halfCylinder(division: Int) -> Shape {
        let strips = max(2, division / 2)
        var vertices: [SIMD4<Float>] = []
        for step in 0...strips {
            let angle = Float.pi * (Float(step) / Float(strips) - 0.5)
            vertices.append(SIMD4(cos(angle), sin(angle), 0, 0))
            vertices.append(SIMD4(cos(angle), sin(angle), 1, 0))
        }
        var indices: [UInt16] = []
        for strip in 0..<strips {
            let first = UInt16(strip * 2)
            indices += [first, first + 1, first + 2, first + 2, first + 1, first + 3]
        }
        return (vertices, indices)
    }

    private func upload(_ shape: Shape) throws -> Mesh {
        let vertexBytes = shape.vertices.count * MemoryLayout<SIMD4<Float>>.stride
        let indexBytes = shape.indices.count * MemoryLayout<UInt16>.stride
        guard let vertices = device.makeBuffer(bytes: shape.vertices, length: vertexBytes),
              let indices = device.makeBuffer(bytes: shape.indices, length: indexBytes)
        else { throw RenderError.makeBuffer }
        return Mesh(vertices: vertices, indices: indices, indexCount: shape.indices.count)
    }
}
