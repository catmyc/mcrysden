import Foundation
import simd

/// State of the work that keeps the window up to date: the frames of the open animation, playback,
/// and background searches whose results belong to the shown scene.
final class LiveUpdates {
    /// The frames of the open animation, once they have been indexed.
    var frames: FrameStore?
    /// Set while the animation plays.
    var playback: Playback?
    /// Where the centroid of every frame is moved to while the trajectory is aligned.
    var alignedCenter: SIMD3<Float>?
    /// What the trails on screen, or on their way, were worked out for.
    var trailRequest: TrailRequest?
    /// Whether the atoms of the shown frame are enough to search its symmetry.
    var symmetryInput = SymmetryInputCompleteness.complete

    let symmetry = LatestJob()
    let indexing = LatestJob()
    let thumbnails = LatestJob(quality: .utility)
    let metrics = LatestJob(quality: .utility)
    let trails = LatestJob(quality: .utility)

    struct Playback {
        var clock: PlaybackClock
        let timer: Timer
    }

    struct TrailRequest: Equatable {
        let alignedCenter: SIMD3<Float>?
    }

    /// Stops playback and drops all work in progress. Nothing is delivered afterwards.
    func cancelAll() {
        playback?.timer.invalidate()
        playback = nil
        frames?.cancelPrefetch()
        for job in [symmetry, indexing, thumbnails, metrics, trails] { job.cancel() }
    }
}
