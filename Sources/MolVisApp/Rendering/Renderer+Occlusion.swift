import Metal
import simd

/// Ambient occlusion and shadow factor per drawn atom, for one light direction.
struct OcclusionFactors {
    let factors: MTLBuffer?
    let light: SIMD3<Int32>
}

extension Renderer {
    static let aoGlobalCap = 50_000   // max atoms analyzed

    static let aoNeighborCap = 64      // max neighbors per atom

    struct OcclusionInputs: Equatable {
        let ao: Int
        let shadow: Int
    }

    func occlusionInputs(of scene: Scene) -> OcclusionInputs {
        OcclusionInputs(ao: scene.aoStrength > 0 ? max(0, min(3, scene.aoQuality)) : -1,
                        shadow: scene.shadowStrength > 0 ? max(0, min(3, scene.shadowQuality)) : -1)
    }

    /// Factors for the drawn atoms, or nil when neither effect is on.
    func occlusionBuffer(lightDirection: SIMD3<Float>) throws -> MTLBuffer? {
        let inputs = occlusionInputs(of: scene)
        guard inputs.ao >= 0 || inputs.shadow >= 0 else { return nil }
        let steps = inputs.shadow >= 0 ? lightDirection * 512 : .zero
        let light = SIMD3<Int32>(steps, rounding: .toNearestOrAwayFromZero)
        if let cached = buffers.occlusion, cached.light == light { return cached.factors }
        let sources = try structureBuffers().sources
        let values = computeAOShadowFactors(inputs, lightDir: lightDirection)
        let factors = try makeBuffer(sources.map { values[$0] })
        buffers.occlusion = OcclusionFactors(factors: factors, light: light)
        return factors
    }

    private func computeAOShadowFactors(_ inputs: OcclusionInputs, lightDir: SIMD3<Float>) -> [SIMD2<Float>] {
        let coords = scene.atoms.map(\.coord)
        let n = coords.count
        var factors = [SIMD2<Float>](repeating: SIMD2(1, 1), count: n)
        guard n > 1, n <= Self.aoGlobalCap, coords.allSatisfy(\.isFinite) else { return factors }
        let baseRadius: Float = 3.5
        let aoRadius = inputs.ao >= 0 ? baseRadius * (0.6 + Float(inputs.ao) * 0.4) : 0
        let shadowRadius = inputs.shadow >= 0 ? baseRadius * (0.6 + Float(inputs.shadow) * 0.4) : 0
        let binSize = max(aoRadius, shadowRadius)
        var low = coords[0], high = coords[0]
        for coord in coords { low = simd_min(low, coord); high = simd_max(high, coord) }
        let counts = SIMD3<Int>(clamping: high - low, binSize: binSize)
        func bin(_ position: SIMD3<Float>) -> SIMD3<Int> {
            let place = (position - low) / binSize
            return SIMD3(min(Int(place.x), counts.x - 1), min(Int(place.y), counts.y - 1), min(Int(place.z), counts.z - 1))
        }
        func index(_ x: Int, _ y: Int, _ z: Int) -> Int { x + counts.x * (y + counts.y * z) }
        var head = [Int](repeating: -1, count: counts.x * counts.y * counts.z)
        var next = [Int](repeating: -1, count: n)
        for i in 0..<n {
            let b = bin(coords[i])
            next[i] = head[index(b.x, b.y, b.z)]
            head[index(b.x, b.y, b.z)] = i
        }
        for i in 0..<n {
            let b = bin(coords[i])
            var aoSum: Float = 0, shadowSum: Float = 0
            var checks = 0
            scan: for x in max(0, b.x - 1)...min(counts.x - 1, b.x + 1) {
                for y in max(0, b.y - 1)...min(counts.y - 1, b.y + 1) {
                    for z in max(0, b.z - 1)...min(counts.z - 1, b.z + 1) {
                        var j = head[index(x, y, z)]
                        while j != -1 {
                            defer { j = next[j] }
                            guard j != i else { continue }
                            checks += 1
                            if checks >= Self.aoNeighborCap { break scan }
                            let offset = coords[j] - coords[i]
                            let distance = simd_length(offset)
                            guard distance > 1e-5 else { continue }
                            if distance < aoRadius { aoSum += 1 - distance / aoRadius }
                            let towardLight = simd_dot(offset / distance, lightDir)
                            if distance < shadowRadius, towardLight > 0 {
                                shadowSum += towardLight * (1 - distance / shadowRadius)
                            }
                        }
                    }
                }
            }
            factors[i] = SIMD2(max(0.15, 1 - aoSum * 0.18), max(0.15, 1 - shadowSum * 0.22))
        }
        return factors
    }
}

private extension SIMD3 where Scalar == Int {
    init(clamping extent: SIMD3<Float>, binSize: Float) {
        func count(_ length: Float) -> Int { Int(Swift.min(Swift.max((length / binSize).rounded(.up), 1), 128)) }
        self.init(count(extent.x), count(extent.y), count(extent.z))
    }
}
