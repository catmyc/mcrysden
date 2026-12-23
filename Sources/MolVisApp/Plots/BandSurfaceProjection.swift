import Foundation
import simd

/// Where the points of a band surface appear in the plot, for one direction of view. The view keeps
/// parallel lines parallel. An elevation of 0° looks along the reciprocal plane, 90° down on it.
struct BandSurfaceProjection {
    private let right: SIMD3<Float>
    private let up: SIMD3<Float>
    private let nearer: SIMD3<Float>
    private(set) var scale: CGFloat = 1
    private(set) var origin = CGPoint.zero

    /// Fits the box of `model` into `area`.
    init(_ model: BandSurfaceModel, azimuth: Float, elevation: Float, fitting area: CGRect) {
        let turn = (azimuth.isFinite ? azimuth : 0) * .pi / 180
        let tilt = (elevation.isFinite ? elevation : 0) * .pi / 180
        let away = SIMD3<Float>(-sin(turn), cos(turn), 0)
        let upwards = SIMD3<Float>(0, 0, 1)
        right = SIMD3(cos(turn), sin(turn), 0)
        up = upwards * cos(tilt) + away * sin(tilt)
        nearer = upwards * sin(tilt) - away * cos(tilt)

        let corners = model.corners.flatMap { corner in
            [-model.halfHeight, model.halfHeight].map { turned(SIMD3(corner.x, corner.y, $0)) }
        }
        let width = CGFloat(2 * (corners.map { abs($0.x) }.max() ?? 1))
        let height = CGFloat(2 * (corners.map { abs($0.y) }.max() ?? 1))
        scale = min(area.width / max(width, 1e-3), area.height / max(height, 1e-3))
        origin = CGPoint(x: area.midX, y: area.midY)
    }

    /// To the right, up, and towards the viewer, in units of the model.
    func turned(_ point: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3(simd_dot(right, point), simd_dot(up, point), simd_dot(nearer, point))
    }

    /// The place in the plot, where y grows downwards.
    func place(_ point: SIMD3<Float>) -> CGPoint {
        let turned = self.turned(point)
        return CGPoint(x: origin.x + CGFloat(turned.x) * scale, y: origin.y - CGFloat(turned.y) * scale)
    }

    func place(_ corner: SIMD2<Float>, height: Float) -> CGPoint {
        place(SIMD3(corner.x, corner.y, height))
    }

    /// How near the corner of the floor is to the viewer, compared with the other corners.
    func nearness(_ corner: SIMD2<Float>) -> Float {
        let away = SIMD3<Float>(-right.y, right.x, 0)
        return -simd_dot(away, SIMD3(corner.x, corner.y, 0))
    }
}
