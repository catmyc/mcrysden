import AppKit
import Metal
import MetalKit
import simd

/// Unit-cell frame and rods.
extension Renderer {
    // MARK: - Cell frame + axes

    /// The 12 edges of a parallelepiped in terms of its 8 corner indices:
    /// corners = [o, a, a+b, b, c, a+c, b+c, a+b+c].
    static let cellEdges: [(Int, Int)] = [
        (0,1),(1,2),(2,3),(3,0), // bottom face (o,a,a+b,b)
        (4,5),(5,7),(7,6),(6,4), // top face   (c,a+c,a+b+c,b+c)
        (0,4),(1,5),(2,7),(3,6), // verticals
    ]

    /// Overflow-safe, strictly-positive supercell replica count; nil if any factor is
    /// non-positive or the product overflows. Mirrors `Scene.positiveProduct` (kept
    /// file-private there) so `drawCell` can bound its box reserve and nested loops
    /// without importing the GUI's widenSuperCell path.
    static func cellBoxCount(_ sc: SuperCell) -> Int? {
        guard sc.n1 > 0, sc.n2 > 0, sc.n3 > 0 else { return nil }
        let ab = sc.n1.multipliedReportingOverflow(by: sc.n2)
        guard !ab.overflow else { return nil }
        let abc = ab.partialValue.multipliedReportingOverflow(by: sc.n3)
        return abc.overflow ? nil : abc.partialValue
    }

    @discardableResult
    func drawCell(_ enc: MTLRenderCommandEncoder, frameBuffer: MTLBuffer?) -> Bool {
        guard let cell = scene.cell else { return true }
        let a = cell.a, b = cell.b, c = cell.c
        // Center the displayed cells on the structure centroid so the set of
        // supercell boxes encloses the atoms (otherwise atoms at negative
        // fractional coords, e.g. ZnS, would fall outside the origin box).
        let n = max(1, scene.atoms.count)
        var centroid = SIMD3<Float>.zero
        for at in scene.atoms { centroid += at.coord }
        centroid /= Float(n)

        // Draw one unit-cell box per supercell replica.  The base origin of
        // the box array is chosen so the AVERAGE of all box centres equals
        // the structure centroid (single-box formula for n1=n2=n3=1).
        let sc = scene.superCell
        let base = centroid - (Float(sc.n1) * 0.5) * a
                          - (Float(sc.n2) * 0.5) * b
                          - (Float(sc.n3) * 0.5) * c
        if scene.showCellFrame {
            let edges = Renderer.cellEdges
            // A direct Scene construction can carry a pathological supercell (a product
            // that overflows Int, or a zero/negative factor) that the GUI's widenSuperCell
            // refuses — bound the replica count by the same atom cap the GUI enforces so
            // the reserve + loops never allocate gigabytes or hang. Any legitimately-built
            // scene stays under that ceiling, so normal rendering is unaffected.
            guard let replicas = Renderer.cellBoxCount(sc),
                  replicas <= Scene.superCellAtomCap else { return false }
            var edgePairs: [(SIMD3<Float>, SIMD3<Float>)] = []
            edgePairs.reserveCapacity(replicas * 12)
            for i in 0..<sc.n1 {
                for j in 0..<sc.n2 {
                    for k in 0..<sc.n3 {
                        let t = a * Float(i) + b * Float(j) + c * Float(k)
                        let o = base + t
                        let corners = [o, a + o, a + b + o, b + o, c + o, a + c + o, b + c + o, a + b + c + o]
                        for (ci, cj) in edges { edgePairs.append((corners[ci], corners[cj])) }
                    }
                }
            }
            if scene.cellRodsEnabled {
                return drawCellRods(enc, frameBuffer: frameBuffer, edgePairs: edgePairs)
            }
            var frameVerts: [SIMD3<Float>] = []
            frameVerts.reserveCapacity(edgePairs.count * 2)
            for (p, q) in edgePairs { frameVerts.append(p); frameVerts.append(q) }
            return drawLineBuffer(frameVerts, color: SIMD3<Float>(0.75, 0.75, 0.75), enc: enc, frameBuffer: frameBuffer)
        }
        return true
    }

    /// Draw the cell frame edges as lit rods (XCrySDen "Crystal Cells As Rods")
    /// using the shared cylinder mesh + atom pipeline. Radius derives from the
    /// hydrogen covalent radius scaled by `scene.cellRodFactor`.
    func drawCellRods(_ enc: MTLRenderCommandEncoder, frameBuffer: MTLBuffer?,
                              edgePairs: [(SIMD3<Float>, SIMD3<Float>)]) -> Bool {
        let radius = scene.cellRodFactor * elementCovalentRadius(1)
        if radius <= 0 { return true }
        let color = SIMD3<Float>(0.75, 0.75, 0.75)
        var inst: [InstanceData] = []
        inst.reserveCapacity(edgePairs.count)
        for (p, q) in edgePairs {
            let dir = q - p
            let len = length(dir)
            guard len > 1e-5 else { continue }
            let mid = (p + q) * 0.5
            let model = float4x4(translation: mid)
                * .rotation(fromYTo: dir / len)
                * float4x4(scale: SIMD3<Float>(radius, len, radius))
            inst.append(InstanceData(model: model, color: SIMD4(color, 1.0), radius: 1.0,
                                     metalness: 0.0, aoFactor: 1.0, shadowFactor: 1.0))
        }
        if inst.isEmpty { return true }
        guard let buf = device.makeBuffer(bytes: inst,
                                          length: inst.count * MemoryLayout<InstanceData>.stride,
                                          options: []) else { return false }
        enc.setRenderPipelineState(atomPipeline)
        enc.setVertexBuffer(cylinderVB, offset: 0, index: 0)
        enc.setVertexBuffer(buf, offset: 0, index: 1)
        enc.setVertexBuffer(frameBuffer, offset: 0, index: 2)
        enc.setFragmentBuffer(frameBuffer, offset: 0, index: 2)
        enc.drawIndexedPrimitives(type: .triangle,
                                  indexCount: cylinderIB.length / MemoryLayout<UInt16>.stride,
                                  indexType: .uint16,
                                  indexBuffer: cylinderIB,
                                  indexBufferOffset: 0,
                                  instanceCount: inst.count)
        return true
    }
}
