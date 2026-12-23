import Metal
import simd

/// Colors of the atoms: the selection first, then the color scheme, coordination
/// numbers and finally the element.
extension Renderer {
    static let selectionColor = SIMD3<Float>(1, 1, 0.2)

    /// Colors by coordination number, distinguishable without red-green vision. The
    /// last one also stands for all higher numbers.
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
        coordinationPalette[max(0, min(number, coordinationPalette.count - 1))]
    }

    /// Colors of the drawn atoms. The fourth component is the covalent radius, by
    /// which the two colors of a bond share its length.
    func atomColorBuffer() throws -> MTLBuffer? {
        if let buffer = buffers.atomColors { return buffer }
        let shown = try structureBuffers().shown
        var colors = cached(\.baseColors, makeBaseColors)
        for index in scene.selectedAtoms where colors.indices.contains(index) {
            colors[index] = Renderer.selectionColor
        }
        let styles = ElementStyles(overrides: scene.elementOverrides)
        let buffer = try makeBuffer(shown.map { item in
            SIMD4<Float>(colors[item.atom], styles.covalentRadius(scene.atoms[item.atom].atomicNumber))
        })
        buffers.atomColors = buffer
        return buffer
    }

    private func makeBaseColors() -> [SIMD3<Float>] {
        if let colors = schemeColors() { return colors }
        if showCoordinationColors, coordinationNumbers.count == scene.atoms.count {
            return coordinationNumbers.map(Renderer.coordinationColor)
        }
        let styles = ElementStyles(overrides: scene.elementOverrides)
        return scene.atoms.map { styles.color($0.atomicNumber) }
    }

    /// Colors of the chosen scheme, or nil when atoms keep their element's color
    /// because that is the scheme or because the scheme cannot be computed.
    private func schemeColors() -> [SIMD3<Float>]? {
        switch scene.atomColorScheme {
        case .elemental:
            return nil
        case .coordination:
            return AtomSchemeMetrics.coordinationNumbers(scene: scene)?.map { AtomSchemeMetrics.ramp(Float($0) / 10) }
        case .slabFraction:
            return AtomSchemeMetrics.slabMetrics(scene: scene)?.map { AtomSchemeMetrics.ramp($0.fraction) }
        case .distanceProportional:
            guard let points = AtomSchemeMetrics.slabMetrics(scene: scene) else { return nil }
            let largest = points.map { abs($0.distance) }.max() ?? 0
            guard largest > 1e-6 else { return nil }
            return points.map { AtomSchemeMetrics.ramp(0.5 + 0.5 * $0.distance / largest) }
        }
    }
}

/// Colors and radii of the elements with the user's changes applied.
struct ElementStyles {
    private let overrides: [Int: ElementOverride]
    private let colors: [Int: SIMD3<Float>]

    init(overrides: [Int: ElementOverride]) {
        self.overrides = overrides
        colors = overrides.compactMapValues { $0.colorHex.flatMap(ColorUtil.hexColor) }
    }

    func color(_ atomicNumber: Int) -> SIMD3<Float> {
        colors.isEmpty ? ElementTable.color(atomicNumber) : colors[atomicNumber] ?? ElementTable.color(atomicNumber)
    }

    func covalentRadius(_ atomicNumber: Int) -> Float {
        AtomSchemeMetrics.elementCovalentRadius(z: atomicNumber, overrides: overrides)
    }

    func vdwRadius(_ atomicNumber: Int) -> Float {
        AtomSchemeMetrics.elementVdwRadius(z: atomicNumber, overrides: overrides)
    }
}
