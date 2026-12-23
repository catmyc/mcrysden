import Foundation
import simd

/// State of the work that keeps the window up to date: redraws, the frames of the open animation,
/// playback, and background work whose results belong to the shown scene.
final class LiveUpdates {
    let redraw = RedrawScheduler()
    var labelSizes = LabelSizes()
    /// Radius of what the camera was last fitted to. The zoom goes from a part of it to a multiple.
    var framedRadius: Float = 10

    // MARK: - Animation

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

    // MARK: - Analysis of the shown scene

    let bonds = LatestJob()
    /// The reason for missing bonds that is on screen.
    var bondProblem: String?
    /// The atoms and criteria behind `scene.hbondPairs`.
    var hbondInputs: HbondInputs?

    // Each pair is a job and what its latest result was worked out from.
    let xrd = LatestJob()
    var xrdInputs: PowderXRDInputs?
    let region = LatestJob()
    var regionInputs: RegionInputs?
    /// The field whose integral over all of space is on screen.
    var wholeField: FieldSamples?

    let comparison = LatestJob()
    /// The atoms and matches that the comparison arrows were worked out from.
    var arrowSource: (atoms: [Atom], matches: [AtomMatch])?
    // Both start from a finished coordination analysis.
    let distribution = LatestJob()
    let polyhedra = LatestJob()

    deinit { cancelAll() }

    /// Stops playback and drops all work in progress. Nothing is delivered afterwards.
    func cancelAll() {
        redraw.cancel()
        playback?.timer.invalidate()
        playback = nil
        frames?.cancelPrefetch()
        let jobs = [symmetry, indexing, thumbnails, metrics, trails, bonds, xrd, region,
                    distribution, polyhedra, comparison]
        for job in jobs { job.cancel() }
    }
}

/// A scalar field that can be compared. Copies of a field share their samples, so this is quick.
struct FieldSamples: Equatable {
    let field: ScalarField

    static func == (a: FieldSamples, b: FieldSamples) -> Bool {
        a.field.nx == b.field.nx && a.field.ny == b.field.ny && a.field.nz == b.field.nz
            && a.field.origin == b.field.origin && a.field.vec == b.field.vec && a.field.values == b.field.values
    }
}

/// What hydrogen bonds are worked out from. Comparing two of these is quick as long as the atoms did
/// not change, because both then share one array.
struct HbondInputs: Equatable {
    let settings: HbondSettings
    let atoms: [Atom]
    let cell: Cell?
    let periodicDim: Int

    init(_ scene: Scene) {
        settings = scene.hbondSettings
        atoms = scene.atoms
        cell = scene.cell
        periodicDim = scene.periodicDim
    }
}
