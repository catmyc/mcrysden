import Metal
import simd

/// Everything the renderer derives from the scene. An entry is nil until a frame
/// needs it, and again after a change to one of its inputs. Buffers are replaced
/// and never modified, so frames the GPU still works on keep the old ones.
struct SceneBuffers {
    var bounds: SceneBounds?
    var structure: StructureBuffers?
    /// Colors of the scene's atoms without the selection.
    var baseColors: [SIMD3<Float>]?
    /// Colors of the drawn atoms, in the order of `structure`.
    var atomColors: MTLBuffer?
    var occlusion: OcclusionFactors?
    var polyhedra: PolyhedraBuffer?
    var forceArrows: LineBuffer?
    var displacementArrows: LineBuffer?
    var trails: LineBuffer?
    var hydrogenBonds: LineBuffer?
    var measurement: LineBuffer?
    var cell: CellBuffers?
    var zone: ZoneData?
    var zoneLines: ZoneLines?
    var isosurfaces: [SurfaceBuffer]?
    var fermiSheets: [SurfaceBuffer]?
    var molecularSurface: SurfaceBuffer?
    var volumeSlices: [TexturedQuad]?
    var colorPlane: ColorPlaneBuffers?
    var backgroundImage: BackgroundImage?

    mutating func dropColors() {
        baseColors = nil
        atomColors = nil
    }

    mutating func dropStructure() {
        structure = nil
        atomColors = nil
        occlusion = nil
        polyhedra = nil
        forceArrows = nil
        hydrogenBonds = nil
        measurement = nil
    }
}

/// Extent of what is drawn, used for depth cueing.
struct SceneBounds {
    let center: SIMD3<Float>
    let radius: Float
}

/// Triangles in world space with a color per vertex (`MeshVertex` in the shaders).
struct SurfaceBuffer {
    let vertices: MTLBuffer?
    let vertexCount: Int
    /// The surface has too many triangles. Nothing is drawn then, because a part of it
    /// would mislead.
    var isTooLarge = false

    static let tooLarge = SurfaceBuffer(vertices: nil, vertexCount: 0, isTooLarge: true)
}

extension Renderer {
    /// The entry of `buffers` at `path`, built now if it is missing.
    func cached<Value>(_ path: WritableKeyPath<SceneBuffers, Value?>, _ build: () throws -> Value) rethrows -> Value {
        if let value = buffers[keyPath: path] { return value }
        let value = try build()
        buffers[keyPath: path] = value
        return value
    }

    /// A GPU copy of `values`, or nil when there are none.
    func makeBuffer<Element>(_ values: [Element]) throws -> MTLBuffer? {
        guard !values.isEmpty else { return nil }
        let buffer = values.withUnsafeBytes { bytes in
            bytes.baseAddress.flatMap { device.makeBuffer(bytes: $0, length: bytes.count) }
        }
        guard let buffer else { throw RenderError.makeBuffer }
        return buffer
    }

    var sceneBounds: SceneBounds {
        cached(\.bounds) { SceneBounds(center: scene.centroid, radius: scene.boundingSphereRadius()) }
    }

    /// Forgets the buffers whose inputs differ between `old` and the current scene.
    ///
    /// The controller assigns the scene for every step of every slider. Comparing
    /// is cheap then: arrays that share their storage are equal without a look at
    /// their elements.
    func dropStaleBuffers(old: Scene) {
        let new = scene
        let atoms = old.atoms != new.atoms
        let cell = old.cell != new.cell || old.periodicDim != new.periodicDim || old.isCrystal != new.isCrystal
        let shownAtoms = atoms || cell || old.clipPlane != new.clipPlane || old.slab != new.slab
            || old.superCell != new.superCell || old.repetitionMode != new.repetitionMode
        let overrides = old.elementOverrides != new.elementOverrides
        let field = old.scalarField != new.scalarField

        if atoms || field || old.fermiSurface != new.fermiSurface { buffers.bounds = nil }
        if shownAtoms || overrides || old.bonds != new.bonds || old.displayMode != new.displayMode {
            buffers.dropStructure()
        }
        if atoms || cell || overrides || old.slab != new.slab || old.atomColorScheme != new.atomColorScheme {
            buffers.dropColors()
        }
        if old.selectedAtoms != new.selectedAtoms { buffers.atomColors = nil }
        if occlusionInputs(of: old) != occlusionInputs(of: new) { buffers.occlusion = nil }
        if old.forceScale != new.forceScale { buffers.forceArrows = nil }
        if old.hbondPairs != new.hbondPairs { buffers.hydrogenBonds = nil }
        if measurementChanged(from: old) { buffers.measurement = nil }
        if atoms || cell || old.superCell != new.superCell { buffers.cell = nil }

        let zone = cell || old.baseAtoms != new.baseAtoms
        if zone { buffers.zone = nil }
        if zone || atoms || old.kPathPoints != new.kPathPoints || old.kPathBreaks != new.kPathBreaks {
            buffers.zoneLines = nil
        }

        dropStaleSurfaces(old: old, shownAtoms: shownAtoms, cell: cell, field: field, overrides: overrides)
        if old.backgroundImagePath != new.backgroundImagePath { buffers.backgroundImage = nil }
    }

    private func dropStaleSurfaces(old: Scene, shownAtoms: Bool, cell: Bool, field: Bool, overrides: Bool) {
        let new = scene
        let clip = cell || old.clipPlane != new.clipPlane
        if field || clip || old.isoLevel != new.isoLevel || old.isoSurfaces != new.isoSurfaces {
            buffers.isosurfaces = nil
        }
        if clip || old.fermiSurface != new.fermiSurface { buffers.fermiSheets = nil }

        let colormap = old.colorPlaneColormap != new.colorPlaneColormap
        // Slices are placed relative to the cell, so a new lattice moves them.
        if field || cell || colormap || old.volumeSlices != new.volumeSlices { buffers.volumeSlices = nil }
        if colormap || old.grid2D != new.grid2D || old.colorPlaneContourEnabled != new.colorPlaneContourEnabled
            || old.colorPlaneContourCount != new.colorPlaneContourCount {
            buffers.colorPlane = nil
        }
        let was = old.molecularSurfaceSettings, now = new.molecularSurfaceSettings
        if shownAtoms || overrides || was.enabled != now.enabled || was.probeRadius != now.probeRadius
            || was.colorHex != now.colorHex {
            buffers.molecularSurface = nil
        }
    }

    private func measurementChanged(from old: Scene) -> Bool {
        let was = old.measurementResult, now = scene.measurementResult
        return old.measurementMode != scene.measurementMode || old.selectedAtoms != scene.selectedAtoms
            || was?.mode != now?.mode || was?.atomIndices != now?.atomIndices || was?.value != now?.value
    }
}
