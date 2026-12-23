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
        var fixedCamera = camera
        for index in frameIndices(count: count) {
            guard !isCancelled() else { return nil }
            let frame = try scene(index)
            // Like the exported animation, all pictures are seen from the same place.
            let camera = fixedCamera ?? frame.defaultCamera()
            fixedCamera = camera
            images.append(try PngExporter.render(scene: frame, camera: camera, size: size, reusing: &renderer))
        }
        return images
    }
}
