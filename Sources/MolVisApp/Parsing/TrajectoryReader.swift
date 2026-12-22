import Foundation

/// Random access to the frames of an animated file (AXSF, QE output, ORCA).
///
/// Immutable after creation, so frames may be read from any thread.
final class TrajectoryReader: Sendable {
    let url: URL
    let format: ParseFormat?
    let frameCount: Int

    /// Returns nil when the file is unreadable or holds fewer than two frames.
    init?(url: URL, format: ParseFormat?) {
        let count = Parser.frameCount(url, as: format)
        guard count > 1 else { return nil }
        self.url = url
        self.format = format
        frameCount = count
    }

    /// Decode one frame (0-based).
    func frame(at index: Int) throws -> LoadedScene {
        guard index >= 0, index < frameCount else {
            throw ParseError.parse(path: url.path, line: 0,
                                   reason: "frame \(index + 1) is out of range (1-\(frameCount))")
        }
        return try Parser.load(url, frameIndex: index, as: format)
    }
}
