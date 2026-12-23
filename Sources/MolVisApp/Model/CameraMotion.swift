import CoreGraphics
import simd

/// Moves of the camera, described by what the viewer sees: the structure turns, moves or grows.
extension Camera {
    /// Turns the structure to the right and up by these angles, around the axes of the picture.
    mutating func turn(right: Float, up: Float) {
        let sideways = simd_quatf(angle: -right, axis: SIMD3<Float>(0, 1, 0))
        let upwards = simd_quatf(angle: up, axis: SIMD3<Float>(1, 0, 0))
        rotation = simd_normalize(rotation * sideways * upwards)
    }

    /// Turns the picture counterclockwise.
    mutating func roll(by angle: Float) {
        rotation = simd_normalize(rotation * simd_quatf(angle: -angle, axis: SIMD3<Float>(0, 0, 1)))
    }

    /// Moves the structure across the picture. `shift` is in Å, to the right and up.
    mutating func move(by shift: SIMD2<Float>) {
        center -= rotation.act(SIMD3<Float>(shift.x, shift.y, 0))
    }

    /// Enlarges the picture `factor` times. The place `point`, in Å to the right of and above the
    /// middle, stays where it is, so that zooming leads to what is under the pointer.
    mutating func zoom(by factor: Float, at point: SIMD2<Float> = .zero, within limits: ClosedRange<Float>) {
        guard factor.isFinite, factor > 0 else { return }
        let next = min(max(distance / factor, limits.lowerBound), limits.upperBound)
        let share = 1 - next / distance
        center += rotation.act(SIMD3<Float>(point.x, point.y, 0)) * share
        distance = next
    }

    /// Distances from a close look at a single atom to ten times as far away as needed to show
    /// a structure of this radius. The present distance is always included, because a saved view
    /// may lie outside.
    func zoomLimits(radius: Float) -> ClosedRange<Float> {
        var close = self
        close.fit(radius: min(0.5, radius / 20))
        var far = self
        far.fit(radius: radius * 10)
        return min(close.distance, distance)...max(far.distance, distance)
    }

    /// How many Å a point of the screen covers in a view of this size, at the depth of the center.
    func unitsPerPoint(in size: CGSize) -> Float {
        2 * halfShorterSide / max(1, Float(min(size.width, size.height)))
    }
}
