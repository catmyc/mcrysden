import simd
import CoreGraphics

/// Turns positions in the scene into points of the viewport, measured from its top left corner.
/// The matrices are worked out once for all labels of a picture.
struct LabelProjection {
    private let view: float4x4
    private let projection: float4x4
    private let size: SIMD2<Float>

    /// nil for a camera or a viewport that cannot show anything.
    init?(camera: Camera, viewport: SIMD2<Float>) {
        let aspect = viewport.x / viewport.y
        guard viewport.x > 0, viewport.y > 0, aspect.isFinite, aspect > 0,
              (try? Camera.validated(camera)) != nil else { return nil }
        view = camera.viewMatrix()
        projection = camera.projectionMatrix(aspect: aspect)
        size = viewport
    }

    /// nil for a position that is behind the camera or outside the viewport.
    func point(_ position: SIMD3<Float>) -> CGPoint? {
        let seen = view * SIMD4<Float>(position, 1)
        // The camera looks along -z.
        guard seen.z < -0.01, let place = normalized(seen), place.z >= 0, place.z <= 1 else { return nil }
        return pixel(place)
    }

    /// Where the label of a k-path node goes, and how far away the node is. A node behind the
    /// camera keeps its label, so that labels do not blink while the zone turns, but lies below
    /// all others.
    func node(_ position: SIMD3<Float>) -> (point: CGPoint, depth: Float)? {
        var seen = view * SIMD4<Float>(position, 1)
        let depth = -seen.z
        if depth > 0.01 {
            guard let place = normalized(seen), place.z >= 0, place.z <= 1 else { return nil }
            return (pixel(place), depth)
        }
        seen.z = -0.01
        guard let place = normalized(seen) else { return nil }
        return (pixel(place), 1000)
    }

    /// Coordinates from -1 to 1 across the viewport. The comparisons also reject NaN.
    private func normalized(_ seen: SIMD4<Float>) -> SIMD3<Float>? {
        let clip = projection * seen
        guard clip.w > 1e-10 else { return nil }
        let place = SIMD3<Float>(clip.x, clip.y, clip.z) / clip.w
        guard abs(place.x) <= 1, abs(place.y) <= 1 else { return nil }
        return place
    }

    private func pixel(_ place: SIMD3<Float>) -> CGPoint {
        let x = (place.x * 0.5 + 0.5) * size.x
        let y = (0.5 - place.y * 0.5) * size.y
        return CGPoint(x: CGFloat(x), y: CGFloat(y))
    }
}

/// Sizes of label texts. Measuring text is slow, and the same labels return with every redraw.
struct LabelSizes {
    private struct Key: Hashable {
        let text: String
        let style: LabelOverlayView.Label.Style
        let scale: CGFloat
    }

    private var known: [Key: CGSize] = [:]

    mutating func size(of label: LabelOverlayView.Label) -> CGSize {
        let key = Key(text: label.symbol, style: label.style, scale: label.fontScale)
        if let size = known[key] { return size }
        // Bond lengths in an animation hardly repeat, so do not collect them for ever.
        if known.count >= 2048 { known.removeAll(keepingCapacity: true) }
        let size = LabelOverlayView.measuredSize(for: label)
        known[key] = size
        return size
    }
}
