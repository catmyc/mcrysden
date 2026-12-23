import Metal
import simd

/// Matches `MeshVertex` in the shaders, which has no padding.
struct MeshVertex {
    var x, y, z: Float
    var normalX, normalY, normalZ: Float
    var red, green, blue: Float

    init(_ position: SIMD3<Float>, normal: SIMD3<Float>, color: SIMD3<Float>) {
        (x, y, z) = (position.x, position.y, position.z)
        (normalX, normalY, normalZ) = (normal.x, normal.y, normal.z)
        (red, green, blue) = (color.x, color.y, color.z)
    }
}

/// Isosurfaces, the Fermi surface and the molecular surface.
extension Renderer {
    /// One color per band, so that sheets that lie close together can be told apart.
    static let fermiPalette: [SIMD3<Float>] = [
        SIMD3<Float>(0.95, 0.30, 0.30),  // red
        SIMD3<Float>(0.30, 0.85, 0.40),  // green
        SIMD3<Float>(0.35, 0.55, 0.95),  // blue
        SIMD3<Float>(0.95, 0.75, 0.20),  // amber
        SIMD3<Float>(0.75, 0.35, 0.95),  // violet
        SIMD3<Float>(0.30, 0.85, 0.85),  // teal
    ]

    // MARK: Drawing

    func drawIsosurfaces(_ pass: ViewPass) throws {
        guard let field = scene.scalarField, scene.showIsoSurface else { return }
        let shells = try cached(\.isosurfaces) { try makeIsosurfaces(field) }
        try drawLayer(pass, opacity: scene.opacity) { layer in shells.forEach { draw($0, layer) } }
    }

    func drawFermiSurface(_ pass: ViewPass) throws {
        guard let surface = scene.fermiSurface, scene.showFermiSurface else { return }
        let sheets = try cached(\.fermiSheets) { try makeFermiSheets(surface) }
        try drawLayer(pass, opacity: scene.opacity) { layer in sheets.forEach { draw($0, layer) } }
    }

    func drawMolecularSurface(_ pass: ViewPass) throws {
        guard scene.molecularSurfaceSettings.enabled, !scene.displayMode.is2D else { return }
        let surface = try cached(\.molecularSurface, makeMolecularSurface)
        try drawLayer(pass, opacity: scene.molecularSurfaceSettings.opacity) { layer in draw(surface, layer) }
    }

    private func draw(_ surface: SurfaceBuffer, _ pass: ViewPass) {
        guard surface.vertexCount > 0 else { return }
        pass.encoder.setRenderPipelineState(pass.pipelines.surface)
        pass.encoder.setVertexBuffer(surface.vertices, offset: 0, index: 0)
        if let indices = surface.indices {
            pass.encoder.drawIndexedPrimitives(type: .triangle, indexCount: surface.indexCount, indexType: .uint16,
                                               indexBuffer: indices, indexBufferOffset: 0)
        } else {
            pass.encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: surface.vertexCount)
        }
    }

    // MARK: Meshes

    /// The enabled surfaces, or one at the positive and one at the negative level
    /// while the user has not configured any.
    private func makeIsosurfaces(_ field: ScalarField) throws -> [SurfaceBuffer] {
        guard scene.isoSurfaces.isEmpty else {
            return try scene.isoSurfaces.filter(\.enabled).map { spec in
                let color = ColorUtil.hexColor(spec.colorHex) ?? SIMD3(0.30, 0.62, 0.95)
                return try makeSurface(field, level: spec.level, sign: spec.sign, color: color)
            }
        }
        return [try makeSurface(field, level: scene.isoLevel, sign: 1, color: SIMD3(0.30, 0.62, 0.95)),
                try makeSurface(field, level: scene.isoLevel, sign: -1, color: SIMD3(0.95, 0.45, 0.25))]
    }

    private func makeFermiSheets(_ surface: FermiSurface) throws -> [SurfaceBuffer] {
        try surface.bands.enumerated().map { index, band in
            let color = Renderer.fermiPalette[index % Renderer.fermiPalette.count]
            return try makeSurface(band, level: surface.fermiEnergy, sign: 1, color: color)
        }
    }

    /// The surface where `sign * field` equals `level`, cut by the clip plane.
    private func makeSurface(_ field: ScalarField, level: Float, sign: Float,
                             color: SIMD3<Float>) throws -> SurfaceBuffer {
        let mesh = IsoMesh(field: field, isoLevel: level, sign: sign, color: color)
        guard !mesh.overflow else { throw RenderError.surfaceTooLarge }
        var vertices = mesh.vertices
        if let plane = isoClipPlane() {
            let clipped = FieldSlice.clipTrianglesWithOverflow(vertices, plane: plane, keepSide: 1)
            guard !clipped.overflow else { throw RenderError.surfaceTooLarge }
            vertices = clipped.vertices
        }
        let floatsPerVertex = MemoryLayout<MeshVertex>.stride / MemoryLayout<Float>.stride
        return SurfaceBuffer(vertices: try makeBuffer(vertices), vertexCount: vertices.count / floatsPerVertex)
    }

    /// An empty surface when the structure is too large or has no atoms.
    private func makeMolecularSurface() throws -> SurfaceBuffer {
        let settings = scene.molecularSurfaceSettings
        let color = ColorUtil.hexColor(settings.colorHex) ?? SIMD3(0.69, 0.74, 0.77)
        guard let mesh = MolecularSurface.mesh(atoms: scene.atoms, probeRadius: settings.probeRadius,
                                               overrides: scene.elementOverrides) else {
            return SurfaceBuffer(vertices: nil, vertexCount: 0)
        }
        let vertices = zip(mesh.positions, mesh.normals).map { MeshVertex($0, normal: $1, color: color) }
        return SurfaceBuffer(vertices: try makeBuffer(vertices), vertexCount: vertices.count,
                             indices: try makeBuffer(mesh.indices), indexCount: mesh.indices.count)
    }

    /// The clip plane in world space, or nil when it does not apply to isosurfaces.
    private func isoClipPlane() -> SlicePlane? {
        guard let clip = scene.clipPlane, clip.enabled, clip.applyToIsosurfaces,
              let cell = scene.cell else { return nil }
        return SlicePlane.fromFractional(h: clip.h, k: clip.k, l: clip.l, distance: clip.distance, cell: cell)
    }
}
