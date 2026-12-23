import Metal
import simd

/// Meshes of the orientation axes.
struct GizmoMeshes {
    let shaft: Mesh
    let head: Mesh

    struct Mesh {
        let vertices: MTLBuffer
        let indices: MTLBuffer
        let indexCount: Int
    }

    init(device: MTLDevice) throws {
        shaft = try Self.upload(Geometry.unitCylinder(radialSegments: 24), device)
        head = try Self.upload(Geometry.unitCone(radialSegments: 24), device)
    }

    private static func upload(_ mesh: MolVisApp.Mesh, _ device: MTLDevice) throws -> Mesh {
        let vertices = zip(mesh.positions, mesh.normals).map { MeshVertex($0, normal: $1, color: .zero) }
        guard let vertexBuffer = device.makeBuffer(bytes: vertices,
                                                   length: vertices.count * MemoryLayout<MeshVertex>.stride),
              let indexBuffer = device.makeBuffer(bytes: mesh.indices,
                                                  length: mesh.indices.count * MemoryLayout<UInt16>.stride)
        else { throw RenderError.makeBuffer }
        return Mesh(vertices: vertexBuffer, indices: indexBuffer, indexCount: mesh.indices.count)
    }
}

/// Matches `SolidInstance` in the shaders.
private struct SolidInstance {
    var model: float4x4
    var color: SIMD4<Float>
}

/// The orientation axes in the lower left corner. They turn with the structure but
/// keep their size, and are lit like it.
extension Renderer {
    static let gizmoShaft: Float = 0.62
    static let gizmoHead: Float = 0.22

    private static let axisColors = [SIMD3<Float>(1, 0.2, 0.2), SIMD3<Float>(0.2, 1, 0.2), SIMD3<Float>(0.2, 0.2, 1)]

    /// Strokes of the letters X, Y and Z.
    private static let axisLetters: [[SIMD2<Float>]] = [
        [SIMD2(-1, -1), SIMD2(1, 1), SIMD2(-1, 1), SIMD2(1, -1)],
        [SIMD2(-1, 1), SIMD2(0, 0), SIMD2(1, 1), SIMD2(0, 0), SIMD2(0, 0), SIMD2(0, -1)],
        [SIMD2(-1, 1), SIMD2(1, 1), SIMD2(1, 1), SIMD2(-1, -1), SIMD2(-1, -1), SIMD2(1, -1)]
    ]

    /// The last part of a view: it brings its own projection and lights without shadows.
    func drawOrientationGizmo(_ pass: ViewPass, lights: [DirectedLight]) {
        let encoder = pass.encoder
        let size = max(72, min(pass.viewport.width, pass.viewport.height) * 0.16)
        let margin = 14.0
        // The nearest sliver of the depth range puts the axes in front of the scene
        // and still lets them cover each other.
        let corner = MTLViewport(originX: pass.viewport.originX + margin,
                                 originY: pass.viewport.originY + pass.viewport.height - size - margin,
                                 width: size, height: size, znear: 0, zfar: 1e-4)
        encoder.setViewport(corner)
        let worldToView = float4x4(pass.camera.rotation).transpose
        let half: Float = 1.05
        let proj = float4x4(orthographicLeft: -half, right: half, bottom: -half, top: half, near: -10, far: 10)
        let arrows = Renderer.makeFrame(view: matrix_identity_float4x4, proj: proj, lighting: scene.lighting,
                                        eye: SIMD3(0, 0, 100))
        pass.bind(arrows)
        // The arrows are placed in the viewer's space, so the lights go there as well.
        pass.bind(LightSet(lights: lights.map { light in
            let direction = (pass.frame.view * SIMD4<Float>(light.direction, 0)).xyz
            return DirectedLight(direction: direction, color: light.color)
        }))
        encoder.setRenderPipelineState(pass.pipelines.solid)
        let shaftScale = SIMD3<Float>(0.05, Renderer.gizmoShaft, 0.05)
        drawAxes(gizmoMeshes.shaft, scale: shaftScale, center: Renderer.gizmoShaft / 2, worldToView, encoder)
        let headScale = SIMD3<Float>(0.13, Renderer.gizmoHead, 0.13)
        drawAxes(gizmoMeshes.head, scale: headScale, center: Renderer.gizmoShaft, worldToView, encoder)

        let labelPass = ViewPass(encoder: encoder, pipelines: pass.pipelines, sampleCount: pass.sampleCount,
                                 viewport: corner, camera: pass.camera, frame: arrows)
        // A tint that stands out from the background and from the arrow behind it.
        let backdrop = pass.frame.backgroundColor
        let isDark = backdrop.x + backdrop.y + backdrop.z < 1.5
        let tint = SIMD3<Float>(repeating: isDark ? 1 : 0)
        for axis in 0..<3 {
            // The letters face the viewer at the tips of the axes.
            let tip = worldToView[axis].xyz * (Renderer.gizmoShaft + Renderer.gizmoHead + 0.09)
            let strokes = Renderer.axisLetters[axis].map { tip + SIMD3($0 * 0.05, 0) }
            let color = (Renderer.axisColors[axis] + tint) / 2
            drawLines(strokes, color: color, width: 1, labelPass)
        }
    }

    /// Draws one copy of `mesh` along each axis, `center` away from the origin.
    private func drawAxes(_ mesh: GizmoMeshes.Mesh, scale: SIMD3<Float>, center: Float, _ worldToView: float4x4,
                          _ encoder: MTLRenderCommandEncoder) {
        var instances = Renderer.axisColors.enumerated().map { index, color -> SolidInstance in
            var axis = SIMD3<Float>.zero
            axis[index] = 1
            let direction = (worldToView * SIMD4<Float>(axis, 0)).xyz
            let rotation = Renderer.gizmoArrowRotation(worldToView: worldToView, worldAxis: axis)
            let placed = float4x4(translation: direction * center) * rotation
            return SolidInstance(model: placed * float4x4(scale: scale), color: SIMD4(color, 1))
        }
        encoder.setVertexBuffer(mesh.vertices, offset: 0, index: 0)
        encoder.setVertexBytes(&instances, length: instances.count * MemoryLayout<SolidInstance>.stride, index: 1)
        encoder.drawIndexedPrimitives(type: .triangle, indexCount: mesh.indexCount, indexType: .uint16,
                                      indexBuffer: mesh.indices, indexBufferOffset: 0,
                                      instanceCount: instances.count)
    }

    /// Rotation of an arrow of the orientation axes. They are drawn in the viewer's
    /// space, so the rotation that points +Y along the world axis is followed by the
    /// one into that space. Rotating +Y straight to the final direction would turn
    /// the arrow around its own axis and light it differently from the structure.
    static func gizmoArrowRotation(worldToView: float4x4, worldAxis: SIMD3<Float>) -> float4x4 {
        worldToView * .rotation(fromYTo: worldAxis)
    }
}
