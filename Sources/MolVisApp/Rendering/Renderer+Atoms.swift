import AppKit
import Metal
import MetalKit
import simd

/// Atom and bond instancing, colour schemes, culling and occlusion factors.
extension Renderer {
    /// Discrete, colorblind-readable colors indexed by coordination number. Values
    /// below zero and zero map to the first color; values >= the maximum valid
    /// palette index map to the last color. This keeps malformed or large inputs safe.
    static let coordinationPalette: [SIMD3<Float>] = [
        SIMD3<Float>(0.267, 0.005, 0.329),
        SIMD3<Float>(0.283, 0.141, 0.458),
        SIMD3<Float>(0.254, 0.265, 0.530),
        SIMD3<Float>(0.207, 0.372, 0.553),
        SIMD3<Float>(0.164, 0.471, 0.558),
        SIMD3<Float>(0.128, 0.567, 0.551),
        SIMD3<Float>(0.135, 0.659, 0.518),
        SIMD3<Float>(0.267, 0.749, 0.441),
        SIMD3<Float>(0.478, 0.821, 0.318),
        SIMD3<Float>(0.741, 0.873, 0.150),
    ]

    static func coordinationColor(_ number: Int) -> SIMD3<Float> {
        let index = max(0, min(number, coordinationPalette.count - 1))
        return coordinationPalette[index]
    }

    /// True when atom `index` is excluded by either the active structure clip or
    /// the translational-asymmetric-unit filter for this frame.
    func isAtomCulled(_ index: Int) -> Bool {
        if index < frameStructureCull.count && frameStructureCull[index] { return true }
        if index < frameRepetitionCull.count && frameRepetitionCull[index] { return true }
        return false
    }

    /// Shared direct-endpoint eligibility lives on Scene so every renderer path
    /// agrees with bond-distance labels about finite explicit image visibility.
    func displayedBondDisplacement(_ bond: Bond) -> SIMD3<Float>? {
        scene.directBondDisplacement(for: bond)
    }

    /// Pure base-color seam shared by every atom rendering path. The caller passes
    /// nil when the coordination array is not a complete match for the scene.
    static func baseAtomColor(atomicNumber: Int, coordinationNumber: Int?,
                              showCoordinationColors: Bool) -> SIMD3<Float> {
        guard showCoordinationColors, let coordinationNumber else {
            return ElementTable.color(atomicNumber)
        }
        return coordinationColor(coordinationNumber)
    }

    static func atomColor(atomicNumber: Int, coordinationNumber: Int?,
                          showCoordinationColors: Bool, selected: Bool) -> SIMD3<Float> {
        if selected { return SIMD3<Float>(1, 1, 0.2) }
        return baseAtomColor(atomicNumber: atomicNumber,
                             coordinationNumber: coordinationNumber,
                             showCoordinationColors: showCoordinationColors)
    }

    func atomColor(at index: Int, selected: Bool) -> SIMD3<Float> {
        if selected { return SIMD3<Float>(1, 1, 0.2) }
        if let scheme = colorSchemeColor(for: index) { return scheme }
        let z = scene.atoms[index].atomicNumber
        if showCoordinationColors, coordinationNumbers.count == scene.atoms.count {
            return Renderer.coordinationColor(coordinationNumbers[index])
        }
        return elementColor(z)
    }

    /// Runtime-only per-atom color for non-elemental schemes. Returns nil when the
    /// active scheme can't be resolved (analysis stubbed / over cap) so callers keep
    /// the elemental default. Bonds and the unlit line path ignore this.
    ///
    /// The coordination/slab arrays are computed once per distinct (atoms, cell,
    /// slab, scheme, periodicDim) and cached; without this, each per-atom call
    /// rebuilt the O(n) analysis, turning a frame into O(n²).
    func colorSchemeColor(for index: Int) -> SIMD3<Float>? {
        switch scene.atomColorScheme {
        case .elemental:
            return nil
        case .coordination:
            ensureSchemeMetrics()
            guard let cn = cachedSchemeMetrics?.coordination, cn.count > index else { return nil }
            return AtomSchemeMetrics.ramp(Float(cn[index]) / 10.0)
        case .slabFraction:
            ensureSchemeMetrics()
            guard let m = cachedSchemeMetrics?.slab, m.count > index else { return nil }
            return AtomSchemeMetrics.ramp(m[index].fraction)
        case .distanceProportional:
            ensureSchemeMetrics()
            guard let m = cachedSchemeMetrics?.slab, m.count > index else { return nil }
            let maxDist = cachedSchemeMetrics?.slabMaxDist ?? 0
            guard maxDist > 1e-6 else { return nil }
            let t = 0.5 + 0.5 * (m[index].distance / maxDist)
            return AtomSchemeMetrics.ramp(t)
        }
    }

    struct SchemeMetrics {
        var coordination: [Int]?
        var slab: [AtomSchemeMetrics.SlabPoint]?
        var slabMaxDist: Float
    }

    /// FNV-1a digest of everything the scheme metrics depend on: the atom set
    /// (reuses `atomFingerprint`), the active scheme, slab planes, cell, and the
    /// periodic dimension. Cheap to recompute and deterministic.
    func schemeFingerprint() -> UInt64 {
        var h = atomFingerprint()
        h ^= UInt64(bitPattern: Int64(scene.atomColorScheme.rawValue.hashValue)); h = h &* 0x100000001b3
        if let slab = scene.slab {
            for p in [slab.planeA, slab.planeB] {
                h ^= UInt64(bitPattern: Int64(p.h)); h = h &* 0x100000001b3
                h ^= UInt64(bitPattern: Int64(p.k)); h = h &* 0x100000001b3
                h ^= UInt64(bitPattern: Int64(p.l)); h = h &* 0x100000001b3
                h ^= UInt64(p.distance.bitPattern); h = h &* 0x100000001b3
            }
        }
        if let cell = scene.cell {
            for v in [cell.a, cell.b, cell.c] {
                h ^= UInt64(v.x.bitPattern); h = h &* 0x100000001b3
                h ^= UInt64(v.y.bitPattern); h = h &* 0x100000001b3
                h ^= UInt64(v.z.bitPattern); h = h &* 0x100000001b3
            }
        }
        h ^= UInt64(bitPattern: Int64(scene.periodicDim)); h = h &* 0x100000001b3
        return h
    }

    /// Compute the scheme metrics if the fingerprint changed since the last build.
    func ensureSchemeMetrics() {
        let fp = schemeFingerprint()
        if cachedSchemeMetrics != nil, fp == cachedSchemeMetricsFP { return }
        var cache = SchemeMetrics(coordination: nil, slab: nil, slabMaxDist: 0)
        switch scene.atomColorScheme {
        case .coordination:
            cache.coordination = AtomSchemeMetrics.coordinationNumbers(scene: scene)
        case .slabFraction, .distanceProportional:
            let slab = AtomSchemeMetrics.slabMetrics(scene: scene)
            cache.slab = slab
            cache.slabMaxDist = slab?.map { abs($0.distance) }.max() ?? 0
        case .elemental:
            break
        }
        cachedSchemeMetrics = cache
        cachedSchemeMetricsFP = fp
    }

    static let aoGlobalCap = 50_000   // max atoms analyzed

    static let aoNeighborCap = 64      // max neighbors per atom

    func computeAOShadowFactors() -> (ao: [Float], shadow: [Float]) {
        let n = scene.atoms.count
        if n == 0 { return ([], []) }
        // Shortcut based on STRENGTH (what the shader uses), not quality.
        // Default is strength=0, quality=2 -> returns unity immediately.
        if scene.aoStrength == 0 && scene.shadowStrength == 0 {
            // Empty arrays are the unity sentinel used by every draw path.
            return ([], [])
        }
        let coords = scene.atoms.map { $0.coord }
        let lightDir = currentLightDir
        // Cache key: quality affects search radius, light direction affects shadow.
        // Strength is applied in the shader, so it is NOT part of the cache key.
        let aoQuality = max(0, min(3, scene.aoQuality))
        let shadowQuality = max(0, min(3, scene.shadowQuality))
        let lightKey = SIMD3<UInt32>(
            UInt32(((lightDir.x + 1.0) * 0.5) * 1023.0),
            UInt32(((lightDir.y + 1.0) * 0.5) * 1023.0),
            UInt32(((lightDir.z + 1.0) * 0.5) * 1023.0))
        let aoEnabled = scene.aoStrength > 0
        let shadowEnabled = scene.shadowStrength > 0
        if let key = cachedAOShadowKey, key.atoms == n,
           key.aoQuality == aoQuality, key.shadowQuality == shadowQuality,
           key.aoEnabled == aoEnabled, key.shadowEnabled == shadowEnabled,
           key.lightDir == lightKey,
           let cached = cachedAOShadowFactors,
           zip(key.coords, coords).allSatisfy({ $0 == $1 }) {
            return cached
        }
        // Compute search radii only for enabled effects.
        let baseRadius: Float = 3.5
        let aoRadius = scene.aoStrength > 0 ? baseRadius * (0.6 + Float(aoQuality) * 0.4) : 0
        let shadowRadius = scene.shadowStrength > 0 ? baseRadius * (0.6 + Float(shadowQuality) * 0.4) : 0
        let searchRadius = max(aoRadius, shadowRadius)
        var ao = aoEnabled ? [Float](repeating: 1.0, count: n) : []
        var shadow = shadowEnabled ? [Float](repeating: 1.0, count: n) : []

        // Global cap: if exceeded, degrade safely to unity for all atoms.
        if searchRadius > 0 && n <= Self.aoGlobalCap {
            // Bin size = searchRadius guarantees all neighbors are within +/-1 bin,
            // so scanning 27 bins (3x3x3) is sufficient.
            let binSize = searchRadius
            var bmin = coords[0], bmax = coords[0]
            for i in 1..<n {
                bmin = min(bmin, coords[i])
                bmax = max(bmax, coords[i])
            }
            let extent = bmax - bmin + SIMD3<Float>(repeating: 1e-4)
            let binCountX = max(1, min(128, Int(ceil(extent.x / binSize))))
            let binCountY = max(1, min(128, Int(ceil(extent.y / binSize))))
            let binCountZ = max(1, min(128, Int(ceil(extent.z / binSize))))
            let totalBins = binCountX * binCountY * binCountZ
            // Bin heads: index into a linked-list array.
            var binHead = [Int](repeating: -1, count: totalBins)
            var binNext = [Int](repeating: -1, count: n)
            for i in 0..<n {
                let rel = coords[i] - bmin
                let bx = min(binCountX-1, max(0, Int(rel.x / binSize)))
                let by = min(binCountY-1, max(0, Int(rel.y / binSize)))
                let bz = min(binCountZ-1, max(0, Int(rel.z / binSize)))
                let binIndex = bx + binCountX * (by + binCountY * bz)
                binNext[i] = binHead[binIndex]
                binHead[binIndex] = i
            }
            // For each atom, scan the 27 neighboring bins.
            for i in 0..<n {
                let ci = coords[i]
                let rel = ci - bmin
                let bx = min(binCountX-1, max(0, Int(rel.x / binSize)))
                let by = min(binCountY-1, max(0, Int(rel.y / binSize)))
                let bz = min(binCountZ-1, max(0, Int(rel.z / binSize)))
                var aoSum: Float = 0
                var shadowSum: Float = 0
                var candidateChecks = 0
                atomScan: for dx in -1...1 {
                    for dy in -1...1 {
                        for dz in -1...1 {
                            let nx = bx + dx, ny = by + dy, nz = bz + dz
                            if nx < 0 || nx >= binCountX { continue }
                            if ny < 0 || ny >= binCountY { continue }
                            if nz < 0 || nz >= binCountZ { continue }
                            let binIndex = nx + binCountX * (ny + binCountY * nz)
                            var j = binHead[binIndex]
                            while j != -1 {
                                if j != i {
                                    // Candidate cap: count EVERY neighbor examined
                                    // (regardless of effect/distance) so shadow-only
                                    // dense scenes are also bounded.
                                    candidateChecks += 1
                                    if candidateChecks >= Self.aoNeighborCap { break atomScan }
                                    let d = coords[j] - ci
                                    let dist = simd_length(d)
                                    if dist < aoRadius, dist > 1e-5 {
                                        aoSum += 1.0 - dist / aoRadius
                                    }
                                    if dist < shadowRadius, dist > 1e-5 {
                                        let towardLight = simd_dot(d / dist, lightDir)
                                        if towardLight > 0 {
                                            shadowSum += towardLight * (1.0 - dist / shadowRadius)
                                        }
                                    }
                                }
                                j = binNext[j]
                            }
                        }
                    }
                }
                if aoSum > 0 {
                    ao[i] = max(0.15, 1.0 - aoSum * 0.18)
                }
                if shadowSum > 0 {
                    shadow[i] = max(0.15, 1.0 - shadowSum * 0.22)
                }
            }
        }
        // else: n > globalCap -> ao/shadow remain unity (safe degradation)
        cachedAOShadowFactors = (ao, shadow)
        cachedAOShadowKey = (atoms: n, coords: coords, aoQuality: aoQuality,
                             shadowQuality: shadowQuality, aoEnabled: aoEnabled,
                             shadowEnabled: shadowEnabled, lightDir: lightKey)
        return (ao, shadow)
    }

    func drawAtoms(_ enc: MTLRenderCommandEncoder, frameBuffer: MTLBuffer?) -> Bool {
        let selected = Set(scene.selectedAtoms)
        let aoShadow = computeAOShadowFactors()
        let view = sceneView(frameBuffer)
        var inst: [(depth: Float, data: InstanceData)] = []
        inst.reserveCapacity(scene.atoms.count)
        for (i, a) in scene.atoms.enumerated() {
            // Display-only clip + asymmetric-unit filter.
            if isAtomCulled(i) { continue }
            let radius = atomRadius(z: a.atomicNumber)
            if radius <= 0 { continue }
            let c = atomColor(at: i, selected: selected.contains(i))
            let ao = i < aoShadow.ao.count ? aoShadow.ao[i] : 1.0
            let sh = i < aoShadow.shadow.count ? aoShadow.shadow[i] : 1.0
            let data = InstanceData(model: float4x4(translation: a.coord),
                                    color: SIMD4(c.x, c.y, c.z, 1.0),
                                    radius: radius, metalness: 0.0,
                                    aoFactor: ao, shadowFactor: sh)
            let viewPos = view * SIMD4<Float>(a.coord, 1.0)
            inst.append((depth: -viewPos.z, data: data))
        }
        if inst.isEmpty { return true }
        if scene.opacity < 1.0 {
            inst.sort { $0.depth > $1.depth }
        }
        let instances = inst.map { $0.data }
        guard let buf = device.makeBuffer(bytes: instances,
                                          length: instances.count * MemoryLayout<InstanceData>.stride,
                                          options: []) else { return false }
        enc.setRenderPipelineState(atomPipeline)
        enc.setVertexBuffer(sphereVB, offset: 0, index: 0)
        enc.setVertexBuffer(buf, offset: 0, index: 1)
        enc.setVertexBuffer(frameBuffer, offset: 0, index: 2)
        enc.setFragmentBuffer(frameBuffer, offset: 0, index: 2)
        enc.drawIndexedPrimitives(type: .triangle,
                                  indexCount: sphereIB.length / MemoryLayout<UInt16>.stride,
                                  indexType: .uint16,
                                  indexBuffer: sphereIB,
                                  indexBufferOffset: 0,
                                  instanceCount: instances.count)
        return true
    }

    func atomRadius(z: Int) -> Float {
        switch scene.displayMode {
        case .spaceFill:
            return elementVdwRadius(z)
        case .wireFrame:
            return 0.06
        case .polyhedral:
            return 0
        default: // ballStick and any 2D mode
            return elementCovalentRadius(z) * scene.atomScale
        }
    }

    // MARK: - Bonds

    @discardableResult
    func drawBonds(_ enc: MTLRenderCommandEncoder, frameBuffer: MTLBuffer?) -> Bool {
        let bondsDrawn: [DisplayMode] = [.ballStick, .wireFrame, .line2D, .point2D, .ballStick2D]
        guard bondsDrawn.contains(scene.displayMode) else { return true }
        let atoms = scene.atoms
        guard atoms.count > 1 else { return true }
        let aoShadow = computeAOShadowFactors()

        var inst: [InstanceData] = []
        inst.reserveCapacity(scene.bonds.count)
        for b in scene.bonds {
            guard b.i >= 0, b.i < atoms.count, b.j >= 0, b.j < atoms.count else { continue }
            // Display-only clip: cull bonds where BOTH endpoints are culled.
            if b.i < frameStructureCull.count && b.j < frameStructureCull.count,
               frameStructureCull[b.i] && frameStructureCull[b.j] { continue }
            // Asymmetric-unit filter: drop bonds touching a dropped atom.
            if b.i < frameRepetitionCull.count && frameRepetitionCull[b.i] ||
               b.j < frameRepetitionCull.count && frameRepetitionCull[b.j] { continue }
            guard let dir = displayedBondDisplacement(b) else { continue }
            let a = atoms[b.i].coord
            let len = length(dir)
            guard len > 1e-5 else { continue }
            let mid = a + dir * 0.5
            let model = float4x4(translation: mid)
                * .rotation(fromYTo: dir / len)
                * float4x4(scale: SIMD3<Float>(scene.bondRadius, len, scene.bondRadius))
            // Coordination coloring is intentionally atom-only; bonds retain element
            // colors (with per-element overrides), or the unicolor bond color.
            let c: SIMD3<Float>
            if scene.unicolorBonds {
                c = ColorUtil.hexColor(scene.unicolorBondHex) ?? SIMD3<Float>(0.5, 0.5, 0.5)
            } else {
                c = elementColor(atoms[b.i].atomicNumber)
            }
            let aoI = b.i < aoShadow.ao.count ? aoShadow.ao[b.i] : 1.0
            let aoJ = b.j < aoShadow.ao.count ? aoShadow.ao[b.j] : 1.0
            let shI = b.i < aoShadow.shadow.count ? aoShadow.shadow[b.i] : 1.0
            let shJ = b.j < aoShadow.shadow.count ? aoShadow.shadow[b.j] : 1.0
            inst.append(InstanceData(model: model, color: SIMD4(c.x, c.y, c.z, 1.0), radius: 1.0, metalness: 0.0,
                                    aoFactor: (aoI + aoJ) * 0.5, shadowFactor: (shI + shJ) * 0.5))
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

    /// Transparent structure rendering: collects atoms and bonds, sorts them
    /// back-to-front by view depth, and draws them with depth writes disabled.
    /// This ensures correct alpha blending regardless of object type or draw
    /// order. Consecutive same-type objects are batched into instanced draws
    /// to minimize mesh switches.
    func drawTransparentStructure(enc: MTLRenderCommandEncoder, frameBuffer: MTLBuffer?) -> Bool {
        guard let transparentDepthState = transparentDepthState else { return false }
        enc.setDepthStencilState(transparentDepthState)
        defer { enc.setDepthStencilState(depthStencilState) }

        let view = sceneView(frameBuffer)
        let selected = Set(scene.selectedAtoms)
        let aoShadow = computeAOShadowFactors()

        // Build atom instances with depths.
        var atomInst: [(depth: Float, data: InstanceData)] = []
        atomInst.reserveCapacity(scene.atoms.count)
        for (i, a) in scene.atoms.enumerated() {
            if isAtomCulled(i) { continue }
            let radius = atomRadius(z: a.atomicNumber)
            if radius <= 0 { continue }
            let c = atomColor(at: i, selected: selected.contains(i))
            let ao = i < aoShadow.ao.count ? aoShadow.ao[i] : 1.0
            let sh = i < aoShadow.shadow.count ? aoShadow.shadow[i] : 1.0
            let data = InstanceData(model: float4x4(translation: a.coord),
                                    color: SIMD4(c.x, c.y, c.z, 1.0),
                                    radius: radius, metalness: 0.0,
                                    aoFactor: ao, shadowFactor: sh)
            let viewPos = view * SIMD4<Float>(a.coord, 1.0)
            atomInst.append((depth: -viewPos.z, data: data))
        }

        // Build bond instances with depths.
        var bondInst: [(depth: Float, data: InstanceData)] = []
        bondInst.reserveCapacity(scene.bonds.count)
        for b in scene.bonds {
            guard b.i >= 0, b.i < scene.atoms.count, b.j >= 0, b.j < scene.atoms.count else { continue }
            // Display-only clip: cull bonds where BOTH endpoints are culled.
            if b.i < frameStructureCull.count && b.j < frameStructureCull.count,
               frameStructureCull[b.i] && frameStructureCull[b.j] { continue }
            // Asymmetric-unit filter: drop bonds touching a dropped atom.
            if b.i < frameRepetitionCull.count && frameRepetitionCull[b.i] ||
               b.j < frameRepetitionCull.count && frameRepetitionCull[b.j] { continue }
            guard let dir = displayedBondDisplacement(b) else { continue }
            let a = scene.atoms[b.i].coord
            let len = length(dir)
            guard len > 1e-5 else { continue }
            let mid = a + dir * 0.5
            let model = float4x4(translation: mid)
                * .rotation(fromYTo: dir / len)
                * float4x4(scale: SIMD3<Float>(scene.bondRadius, len, scene.bondRadius))
            let c: SIMD3<Float>
            if scene.unicolorBonds {
                c = ColorUtil.hexColor(scene.unicolorBondHex) ?? SIMD3<Float>(0.5, 0.5, 0.5)
            } else {
                c = elementColor(scene.atoms[b.i].atomicNumber)
            }
            let aoI = b.i < aoShadow.ao.count ? aoShadow.ao[b.i] : 1.0
            let aoJ = b.j < aoShadow.ao.count ? aoShadow.ao[b.j] : 1.0
            let shI = b.i < aoShadow.shadow.count ? aoShadow.shadow[b.i] : 1.0
            let shJ = b.j < aoShadow.shadow.count ? aoShadow.shadow[b.j] : 1.0
            let data = InstanceData(model: model, color: SIMD4(c.x, c.y, c.z, 1.0),
                                    radius: 1.0, metalness: 0.0,
                                    aoFactor: (aoI + aoJ) * 0.5, shadowFactor: (shI + shJ) * 0.5)
            let viewPos = view * SIMD4<Float>(mid, 1.0)
            bondInst.append((depth: -viewPos.z, data: data))
        }

        // Unified back-to-front list: (depth, isAtom, index).
        var objects: [(depth: Float, isAtom: Bool, index: Int)] = []
        objects.reserveCapacity(atomInst.count + bondInst.count)
        for (i, atom) in atomInst.enumerated() {
            objects.append((depth: atom.depth, isAtom: true, index: i))
        }
        for (i, bond) in bondInst.enumerated() {
            objects.append((depth: bond.depth, isAtom: false, index: i))
        }
        objects.sort { $0.depth > $1.depth }

        // Draw in sorted order, grouping consecutive same-type objects into
        // instanced batches to minimize mesh switches.
        enc.setRenderPipelineState(atomPipeline)
        enc.setVertexBuffer(frameBuffer, offset: 0, index: 2)
        enc.setFragmentBuffer(frameBuffer, offset: 0, index: 2)

        var i = 0
        while i < objects.count {
            let isAtom = objects[i].isAtom
            var batch: [Int] = []
            while i < objects.count && objects[i].isAtom == isAtom {
                batch.append(objects[i].index)
                i += 1
            }
            guard !batch.isEmpty else { continue }
            let instances = batch.map { isAtom ? atomInst[$0].data : bondInst[$0].data }
            guard let buf = device.makeBuffer(bytes: instances,
                                              length: instances.count * MemoryLayout<InstanceData>.stride,
                                              options: []) else { return false }
            let meshVB = isAtom ? sphereVB : cylinderVB
            let meshIB = isAtom ? sphereIB : cylinderIB
            enc.setVertexBuffer(meshVB, offset: 0, index: 0)
            enc.setVertexBuffer(buf, offset: 0, index: 1)
            enc.drawIndexedPrimitives(type: .triangle,
                                      indexCount: meshIB.length / MemoryLayout<UInt16>.stride,
                                      indexType: .uint16,
                                      indexBuffer: meshIB,
                                      indexBufferOffset: 0,
                                      instanceCount: instances.count)
        }
        return true
    }

    /// Per-atom cull flags for the active structure clip plane. Empty array when
    /// no structure clip is active (so callers can skip the cull test entirely).
    /// Test-only seam: pure function of scene state, asserted by Phase2aTests.
    func structureCullFlags() -> [Bool] {
        guard let cull = structureClipParams() else { return [] }
        let eps: Float = 1e-4
        return scene.atoms.map { a in
            guard let f = scene.fractionalCoord(a.coord),
                  f.x.isFinite, f.y.isFinite, f.z.isFinite else { return false }
            let proj = f.x * cull.hkl.x + f.y * cull.hkl.y + f.z * cull.hkl.z
            guard proj.isFinite else { return false }
            return proj < cull.distance - eps
        }
    }

    // MARK: - Per-element display resolution

    /// Deterministic per-element display color: override colorHex wins over the
    /// CPK table, falling back to `ElementTable.color`.
    func elementColor(_ z: Int) -> SIMD3<Float> {
        AtomSchemeMetrics.elementColor(z: z, overrides: scene.elementOverrides)
    }

    /// Display covalent radius with per-element override support.
    func elementCovalentRadius(_ z: Int) -> Float {
        AtomSchemeMetrics.elementCovalentRadius(z: z, overrides: scene.elementOverrides)
    }

    /// Display van-der-Waals radius with per-element override support.
    func elementVdwRadius(_ z: Int) -> Float {
        AtomSchemeMetrics.elementVdwRadius(z: z, overrides: scene.elementOverrides)
    }

    /// FNV-1a fingerprint of the displayed atom set (coords + atomic numbers).
    /// Cheap incremental-style hash; good enough to detect content changes for
    /// the molecular-surface cache key.
    func atomFingerprint() -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        for a in scene.atoms {
            h ^= UInt64(bitPattern: Int64(a.atomicNumber)); h = h &* 0x100000001b3
            h ^= UInt64(a.coord.x.bitPattern); h = h &* 0x100000001b3
            h ^= UInt64(a.coord.y.bitPattern); h = h &* 0x100000001b3
            h ^= UInt64(a.coord.z.bitPattern); h = h &* 0x100000001b3
        }
        return h
    }

    /// Compact, deterministic digest of the per-element overrides that affect
    /// geometry/color: a small FNV of sorted (z, colorHex, covalentRadius,
    /// vdwRadius) tuples. Cheap to recompute; folded into cache keys so the
    /// polyhedral and molecular-surface meshes rebuild when an override changes.
    func elementOverridesFingerprint() -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        for z in scene.elementOverrides.keys.sorted() {
            h ^= UInt64(bitPattern: Int64(z)); h = h &* 0x100000001b3
            let o = scene.elementOverrides[z]!
            if let hex = o.colorHex {
                for b in hex.utf8 { h ^= UInt64(b); h = h &* 0x100000001b3 }
            }
            h ^= UInt64(o.covalentRadius?.bitPattern ?? 0); h = h &* 0x100000001b3
            h ^= UInt64(o.vdwRadius?.bitPattern ?? 0); h = h &* 0x100000001b3
        }
        return h
    }
}
