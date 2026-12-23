import Metal
import simd

/// The atoms and bonds of the scene as the GPU draws them, sorted into clusters.
struct StructureBuffers {
    /// Center and radius (before `Scene.atomScale`) of every drawn atom.
    let atoms: MTLBuffer?
    /// Pairs of places in `atoms`.
    let bonds: MTLBuffer?
    let bondCount: Int
    let clusters: [AtomCluster]
    /// The drawn atoms in the order of `atoms`.
    let shown: [DisplayedAtom]
    /// Place in `shown` of the copy that stands for each scene atom, -1 for hidden ones.
    let homes: [Int]
    let largestRadius: Float
    let longestBond: Float
    /// Encloses all drawn atoms, nil without any.
    let bounds: SceneBounds?

    /// Where a scene atom is drawn, or nil when it is hidden.
    func position(of atom: Int) -> SIMD3<Float>? {
        guard homes.indices.contains(atom), homes[atom] >= 0 else { return nil }
        return shown[homes[atom]].position
    }
}

/// Matches `StructureStyle` in the shaders.
private struct StructureStyle {
    var radiusScale: Float
    var minimumRadius: Float
    var bondRadius: Float
    var usesBondColor: Float
    var bondColor: SIMD4<Float>
    var usesOcclusion: Float
}

/// Atoms and bonds, as solids or as flat discs and lines.
extension Renderer {
    // MARK: Drawing

    func drawAtoms(_ pass: ViewPass) throws {
        let structure = try structureBuffers()
        guard structure.atoms != nil else { return }
        let style = structureStyle
        pass.encoder.setRenderPipelineState(pass.pipelines.atom)
        try bind(structure, style, pass)
        let radius = max(structure.largestRadius * style.radiusScale, style.minimumRadius)
        let runs = visibleRuns(\.atoms, of: structure, reach: radius, pass) { pixelsPerUnit in
            LevelOfDetail.sphere(pixelRadius: radius * pixelsPerUnit, tessellation: scene.tessellationFactor)
        }
        for run in runs { draw(run, mesh: try roundMeshes.sphere(division: run.division), pass) }
    }

    func drawBonds(_ pass: ViewPass) throws {
        guard scene.displayMode == .ballStick || scene.displayMode == .wireFrame else { return }
        let structure = try structureBuffers()
        guard structure.bonds != nil else { return }
        pass.encoder.setRenderPipelineState(pass.pipelines.bond)
        try bind(structure, structureStyle, pass)
        let radius = scene.bondRadius
        let runs = visibleRuns(\.bonds, of: structure, reach: structure.longestBond + radius, pass) { pixelsPerUnit in
            LevelOfDetail.cylinder(pixelRadius: radius * pixelsPerUnit, tessellation: scene.tessellationFactor)
        }
        for run in runs { draw(run, mesh: try roundMeshes.cylinder(division: run.division), pass) }
    }

    /// Draws cylinders of one thickness with round joints, such as the cell rods.
    func drawSticks(atoms: MTLBuffer?, atomCount: Int, colors: MTLBuffer?, bonds: MTLBuffer?, bondCount: Int,
                    radius: Float, _ pass: ViewPass) throws {
        guard atomCount > 0, bondCount > 0 else { return }
        var style = StructureStyle(radiusScale: 0, minimumRadius: radius, bondRadius: radius,
                                   usesBondColor: 0, bondColor: .zero, usesOcclusion: 0)
        let encoder = pass.encoder
        encoder.setVertexBuffer(atoms, offset: 0, index: 1)
        encoder.setVertexBytes(&style, length: MemoryLayout<StructureStyle>.stride, index: 3)
        encoder.setVertexBuffer(colors, offset: 0, index: 4)
        encoder.bindNoOcclusion()
        encoder.setVertexBuffer(bonds, offset: 0, index: 6)
        let pixels = radius * pass.pixelsPerUnit(depth: pass.depth(of: sceneBounds.center) - sceneBounds.radius)
        let factor = scene.tessellationFactor
        encoder.setRenderPipelineState(pass.pipelines.atom)
        let ball = try roundMeshes.sphere(division: LevelOfDetail.sphere(pixelRadius: pixels, tessellation: factor))
        draw(Run(instances: 0..<atomCount, division: 0), mesh: ball, pass)
        encoder.setRenderPipelineState(pass.pipelines.bond)
        let rod = try roundMeshes.cylinder(division: LevelOfDetail.cylinder(pixelRadius: pixels, tessellation: factor))
        draw(Run(instances: 0..<bondCount, division: 0), mesh: rod, pass)
    }

    /// The flat display modes: atoms are discs and bonds are lines.
    func drawFlatStructure(_ pass: ViewPass) throws {
        let structure = try structureBuffers()
        guard structure.atoms != nil else { return }
        try bind(structure, structureStyle, pass)
        var line = LineStyle(color: .zero, viewport: pass.viewportSize, width: scene.lineWidth + 3,
                             minimumDisc: scene.displayMode == .point2D ? 2.5 : 3)
        pass.encoder.setVertexBytes(&line, length: MemoryLayout<LineStyle>.stride, index: 7)
        if structure.bondCount > 0, scene.displayMode != .point2D {
            pass.encoder.setRenderPipelineState(pass.pipelines.flatBond)
            pass.encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4,
                                        instanceCount: structure.bondCount)
        }
        pass.encoder.setRenderPipelineState(pass.pipelines.disc)
        pass.encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4,
                                    instanceCount: structure.shown.count)
    }

    private func bind(_ structure: StructureBuffers, _ style: StructureStyle, _ pass: ViewPass) throws {
        var style = style
        let encoder = pass.encoder
        encoder.setVertexBuffer(structure.atoms, offset: 0, index: 1)
        encoder.setVertexBytes(&style, length: MemoryLayout<StructureStyle>.stride, index: 3)
        encoder.setVertexBuffer(try atomColorBuffer(), offset: 0, index: 4)
        if style.usesOcclusion > 0 {
            encoder.setVertexBuffer(try occlusionBuffer(), offset: 0, index: 5)
        } else {
            encoder.bindNoOcclusion()
        }
        encoder.setVertexBuffer(structure.bonds, offset: 0, index: 6)
    }

    private var structureStyle: StructureStyle {
        let mode = scene.displayMode
        let scale: Float
        switch mode {
        case .ballStick, .ballStick2D: scale = scene.atomScale
        case .line2D, .point2D: scale = 0   // dots of a fixed size
        case .spaceFill, .wireFrame, .polyhedral: scale = 1
        }
        let hasSticks = mode == .ballStick || mode == .wireFrame
        let bondColor = ColorUtil.hexColor(scene.unicolorBondHex) ?? SIMD3(repeating: 0.5)
        // Bonds are open at their ends. An atom as thick as its bonds closes them.
        return StructureStyle(radiusScale: scale, minimumRadius: hasSticks ? scene.bondRadius : 0,
                              bondRadius: scene.bondRadius, usesBondColor: scene.unicolorBonds ? 1 : 0,
                              bondColor: SIMD4(bondColor, 1),
                              usesOcclusion: scene.aoStrength > 0 ? 1 : 0)
    }

    // MARK: Level of detail

    /// Consecutive instances that one draw call covers.
    private struct Run {
        var instances: Range<Int>
        let division: Int
    }

    /// The clusters in view, joined where neighbors need the same level of detail.
    /// `reach` is how far an instance extends beyond the centers of its cluster.
    private func visibleRuns(_ items: KeyPath<AtomCluster, Range<Int>>, of structure: StructureBuffers,
                             reach: Float, _ pass: ViewPass, division: (Float) -> Int) -> [Run] {
        let volume = ViewVolume(view: pass.frame.view, proj: pass.frame.proj)
        var runs: [Run] = []
        for cluster in structure.clusters {
            let instances = cluster[keyPath: items]
            let radius = cluster.radius + reach
            guard !instances.isEmpty, volume.intersects(center: cluster.center, radius: radius) else { continue }
            let nearest = pass.depth(of: cluster.center) - radius
            let level = division(pass.pixelsPerUnit(depth: nearest))
            if let last = runs.last, last.division == level, last.instances.upperBound == instances.lowerBound {
                runs[runs.count - 1].instances = last.instances.lowerBound..<instances.upperBound
            } else {
                runs.append(Run(instances: instances, division: level))
            }
        }
        return runs
    }

    private func draw(_ run: Run, mesh: RoundMeshes.Mesh, _ pass: ViewPass) {
        pass.encoder.setVertexBuffer(mesh.vertices, offset: 0, index: 0)
        pass.encoder.drawIndexedPrimitives(type: .triangle, indexCount: mesh.indexCount, indexType: .uint16,
                                           indexBuffer: mesh.indices, indexBufferOffset: 0,
                                           instanceCount: run.instances.count, baseVertex: 0,
                                           baseInstance: run.instances.lowerBound)
    }

    // MARK: Buffers

    func structureBuffers() throws -> StructureBuffers {
        try cached(\.structure, makeStructure)
    }

    private func makeStructure() throws -> StructureBuffers {
        let displayed = scene.displayedAtoms()
        let (order, groups) = AtomClusters.make(displayed.map(\.position))
        var clusters = groups
        let shown = order.map { displayed[$0] }
        let styles = ElementStyles(overrides: scene.elementOverrides)
        let atoms = shown.map { SIMD4($0.position, radius(of: scene.atoms[$0.atom].atomicNumber, styles)) }
        var places = [UInt32](repeating: 0, count: order.count)
        for (place, index) in order.enumerated() { places[index] = UInt32(place) }
        let pairs = scene.displayedBonds(between: displayed).map { SIMD2(places[$0.first], places[$0.second]) }
        let bonds = sortedBonds(pairs, into: &clusters, atomCount: atoms.count)
        var longest: Float = 0
        for bond in bonds {
            longest = max(longest, simd_distance(atoms[Int(bond.x)].xyz, atoms[Int(bond.y)].xyz))
        }
        var homes = [Int](repeating: -1, count: scene.atoms.count)
        for (index, item) in displayed.enumerated().reversed() { homes[item.atom] = Int(places[index]) }
        let largest = atoms.map(\.w).max() ?? 0
        return StructureBuffers(atoms: try makeBuffer(atoms), bonds: try makeBuffer(bonds), bondCount: bonds.count,
                                clusters: clusters, shown: shown, homes: homes,
                                largestRadius: largest, longestBond: longest,
                                bounds: Self.bounds(of: atoms, margin: max(largest, scene.bondRadius)))
    }

    private static func bounds(of atoms: [SIMD4<Float>], margin: Float) -> SceneBounds? {
        guard let first = atoms.first else { return nil }
        let low = atoms.reduce(first.xyz) { simd_min($0, $1.xyz) }
        let high = atoms.reduce(first.xyz) { simd_max($0, $1.xyz) }
        let center = (low + high) / 2
        let radius = atoms.reduce(0) { max($0, simd_distance($1.xyz, center)) }
        return SceneBounds(center: center, radius: radius + margin)
    }

    /// Light from all sides that the neighbors of each drawn atom keep away from it. Small
    /// balls and thin wires count with the size of the atom they stand for.
    private func occlusionBuffer() throws -> MTLBuffer? {
        if let buffer = buffers.occlusion { return buffer }
        let styles = ElementStyles(overrides: scene.elementOverrides)
        let isFilled = scene.displayMode == .spaceFill
        let balls = try structureBuffers().shown.map { item -> SIMD4<Float> in
            let number = scene.atoms[item.atom].atomicNumber
            return SIMD4(item.position, isFilled ? styles.vdwRadius(number) : styles.covalentRadius(number))
        }
        buffers.occlusion = try makeBuffer(AmbientOcclusion.factors(of: balls))
        return buffers.occlusion
    }

    /// Sorts the bonds by the cluster of their first atom and notes the ranges.
    private func sortedBonds(_ bonds: [SIMD2<UInt32>], into clusters: inout [AtomCluster],
                             atomCount: Int) -> [SIMD2<UInt32>] {
        guard clusters.count > 1 else {
            if !clusters.isEmpty { clusters[0].bonds = bonds.indices }
            return bonds
        }
        var home = [Int](repeating: 0, count: atomCount)
        for (index, cluster) in clusters.enumerated() {
            for atom in cluster.atoms { home[atom] = index }
        }
        let (order, starts) = AtomClusters.sorted(count: bonds.count, groups: clusters.count) { home[Int(bonds[$0].x)] }
        for index in clusters.indices { clusters[index].bonds = starts[index]..<starts[index + 1] }
        return order.map { bonds[$0] }
    }

    private func radius(of atomicNumber: Int, _ styles: ElementStyles) -> Float {
        switch scene.displayMode {
        case .spaceFill: return styles.vdwRadius(atomicNumber)
        case .wireFrame: return 0   // as thick as the bonds
        default: return styles.covalentRadius(atomicNumber)
        }
    }
}

private extension MTLRenderCommandEncoder {
    /// For drawings without occlusion. The shaders do not read it then, but Metal wants every
    /// argument bound.
    func bindNoOcclusion() {
        var none = SIMD4<Float>.zero
        setVertexBytes(&none, length: MemoryLayout<SIMD4<Float>>.stride, index: 5)
    }
}
