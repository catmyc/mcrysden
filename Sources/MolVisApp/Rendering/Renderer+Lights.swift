import Metal
import simd

/// A light that is far away, so that it shines in one direction everywhere.
struct DirectedLight: Equatable {
    /// Points towards the light, in world space.
    let direction: SIMD3<Float>
    /// Color times brightness.
    let color: SIMD3<Float>
}

/// The lights of one view and the shadows that the first of them casts.
struct LightSet {
    static let limit = 6

    var lights: [DirectedLight]
    var shadow: ShadowMap?

    /// Laid out like `Lights` in the shaders: a matrix, four numbers and six pairs of vectors.
    var packed: [SIMD4<Float>] {
        let matrix = shadow?.matrix ?? matrix_identity_float4x4
        var values = [matrix.columns.0, matrix.columns.1, matrix.columns.2, matrix.columns.3]
        values.append(SIMD4(Float(lights.count), shadow?.pixelWidth ?? 0, 0, 0))
        for light in lights { values += [SIMD4(light.direction, 0), SIMD4(light.color, 0)] }
        let unused = LightSet.limit - lights.count
        return values + [SIMD4<Float>](repeating: .zero, count: 2 * unused)
    }
}

extension Renderer {
    /// The lights that are switched on, the brightest first because it casts the shadows.
    /// A scene without a list of lights has a white one in the direction of `lighting`.
    ///
    /// Azimuth and elevation are relative to the viewer. The lights are turned into world
    /// space here, for every frame, so they do not follow the structure when it is rotated.
    func lights(view: float4x4) -> [DirectedLight] {
        let sources = scene.lights.isEmpty
            ? [SceneLightSource(azimuth: scene.lighting.azimuth, elevation: scene.lighting.elevation)]
            : scene.lights.filter(\.enabled)
        var lights = sources.prefix(LightSet.limit).map { source -> DirectedLight in
            let direction = Renderer.viewDirection(azimuth: source.azimuth, elevation: source.elevation)
            let color = ColorUtil.hexColor(source.colorHex) ?? .one
            let inWorld = view.transpose * SIMD4<Float>(direction, 0)
            return DirectedLight(direction: normalize(inWorld.xyz), color: color * max(0, min(source.intensity, 4)))
        }
        let brightest = lights.indices.max { simd_reduce_add(lights[$0].color) < simd_reduce_add(lights[$1].color) }
        if let brightest { lights.swapAt(0, brightest) }
        return lights
    }

    /// Direction towards a light, relative to the viewer. Angles are in degrees.
    private static func viewDirection(azimuth: Float, elevation: Float) -> SIMD3<Float> {
        let around = azimuth * .pi / 180
        let up = elevation * .pi / 180
        return SIMD3(cos(up) * cos(around), cos(up) * sin(around), sin(up))
    }
}
