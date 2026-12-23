import AppKit
import Metal

/// Small pictures of frames spread evenly over an animation.
enum TimelineThumbnails {
    static let maxCount = 24

    /// Frames that get a picture: all of them, or every nth one of a long animation.
    static func frameIndices(count: Int) -> [Int] {
        guard count > 0 else { return [] }
        let step = max(1, (count + maxCount - 1) / maxCount)
        return Array(stride(from: 0, to: count, by: step))
    }

    static func render(frames: [Scene], camera: Camera?, size: CGSize) throws -> [CGImage] {
        try render(count: frames.count, camera: camera, size: size) { frames[$0] } ?? []
    }

    /// Asks `scene` only for the frames that get a picture, one at a time. Returns nil when cancelled.
    static func render(count: Int, camera: Camera?, size: CGSize, isCancelled: () -> Bool = { false },
                       scene: (Int) throws -> Scene) throws -> [CGImage]? {
        var images: [CGImage] = []
        var renderer: Renderer?
        for index in frameIndices(count: count) {
            guard !isCancelled() else { return nil }
            images.append(try PngExporter.render(scene: try scene(index), camera: camera, size: size,
                                                 reusing: &renderer))
        }
        return images
    }
}
