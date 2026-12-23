import XCTest
import simd
@testable import MolVisApp

/// Frames shown in the window, playback, and what is read from a whole trajectory.
final class AnimationFrameTests: XCTestCase {
    typealias Scene = MolVisApp.Scene

    /// A cubic crystal of `atoms` carbon atoms that drifts, deforms and grows a little in every frame.
    private func trajectory(atoms: Int = 8, frames: Int = 6) throws -> URL {
        var text = "ANIMSTEPS \(frames)\nCRYSTAL\n"
        for frame in 1...frames {
            let side = 8 + Double(frame) * 0.1
            text += "PRIMVEC \(frame)\n\(side) 0 0\n0 \(side) 0\n0 0 \(side)\nPRIMCOORD \(frame)\n\(atoms) 1\n"
            for atom in 0..<atoms {
                let x = Double(atom % 2) * 1.5 + Double(frame) * 0.1
                let y = Double((atom / 2) % 2) * 1.5 + (atom == 0 ? Double(frame) * 0.05 : 0)
                text += "6 \(x) \(y) \(Double(atom / 4) * 1.5)\n"
            }
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("frames-\(UUID().uuidString).axsf")
        try text.write(to: url, atomically: true, encoding: .utf8)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func open(_ url: URL) throws -> MainWindowController {
        let controller = MainWindowController(scene: Scene(), showWindow: false)
        controller.loadFile(Scene(loaded: try Parser.load(url, frameIndex: 0, as: nil)), from: url)
        return controller
    }

    /// Runs the main run loop until `condition` holds, so that timers and background results arrive.
    private func wait(_ what: String, timeout: TimeInterval = 20, until condition: () -> Bool) {
        let end = Date(timeIntervalSinceNow: timeout)
        while !condition(), Date() < end { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005)) }
        XCTAssertTrue(condition(), "timed out waiting for \(what)")
    }

    /// Scrubbing back and forth, playback and the cache must all show what opening that frame shows.
    func testAnyWayToAFrameShowsTheSameSceneAsOpeningIt() throws {
        let url = try trajectory()
        let controller = try open(url)
        controller.state.showBrillouinZone = true
        controller.state.opacity = 0.5

        func check(_ index: Int, _ route: String) throws {
            let direct = Scene(loaded: try Parser.load(url, frameIndex: index, as: nil))
            XCTAssertEqual(controller.scene.currentFrame, index, route)
            XCTAssertEqual(controller.state.frameIndex, index, route)
            XCTAssertEqual(controller.scene.atoms, direct.atoms, route)
            XCTAssertEqual(controller.scene.bonds, direct.bonds, route)
            XCTAssertEqual(controller.scene.cell, direct.cell, route)
            XCTAssertEqual(controller.state.latticeA, direct.cellParameters?.a, route)
            XCTAssertEqual(controller.scene.opacity, 0.5, route)
            // The symmetry follows a moment later, and with it the path through the Brillouin zone.
            wait("the symmetry after \(route)") { controller.scene.crystalSymmetry != nil }
            XCTAssertEqual(controller.scene.crystalSymmetry?.symmetry?.spaceGroupNumber,
                           direct.crystalSymmetry?.symmetry?.spaceGroupNumber, route)
            XCTAssertEqual(controller.state.structureSummary, StructureSummary(direct, symmetry: direct.crystalSymmetry), route)
            XCTAssertEqual(controller.scene.kPathPoints, direct.kPathPoints, route)
            XCTAssertEqual(controller.state.kPathPoints, direct.kPathPoints, route)
        }
        for index in [3, 1, 2, 3] {
            controller.state.frameIndex = index
            try check(index, "scrubbing to \(index)")
        }

        // The geometry settings of the window apply to every frame.
        controller.state.n1 = 2
        controller.state.frameIndex = 4
        XCTAssertEqual(controller.scene.superCell, SuperCell(n1: 2, n2: 1, n3: 1))
        XCTAssertEqual(controller.scene.atoms, Scene(loaded: try Parser.load(url, frameIndex: 4, as: nil))
            .widenSuperCell(SuperCell(n1: 2, n2: 1, n3: 1)).atoms)
        controller.state.n1 = 1

        // Playback ends on the last frame and leaves nothing running.
        controller.state.frameIndex = 1
        controller.state.playbackSpeed = 10
        controller.state.isPlaying = true
        XCTAssertTrue(controller.hasActivePlayTimer)
        wait("the end of playback") { !controller.state.isPlaying }
        XCTAssertFalse(controller.hasActivePlayTimer)
        try check(5, "playback")
    }

    func testPlaybackClockFollowsTheTimeAndSkipsFrames() {
        let once = PlaybackClock(startFrame: 2, startTime: 100, frameDuration: 0.1, frameCount: 10, loops: false)
        XCTAssertEqual(once.frame(at: 99), 2)
        XCTAssertEqual(once.frame(at: 100.05), 2)
        XCTAssertEqual(once.frame(at: 100.35), 5, "three frames are due, however many were drawn")
        XCTAssertFalse(once.isFinished(at: 100.75), "the last frame stays for its full time")
        XCTAssertTrue(once.isFinished(at: 100.85))
        XCTAssertEqual(once.frame(at: 500), 9)
        XCTAssertEqual(once.upcoming(from: 100.55, every: 0.1, count: 8), [7, 8, 9])

        let loop = PlaybackClock(startFrame: 8, startTime: 0, frameDuration: 0.5, frameCount: 10, loops: true)
        XCTAssertEqual(loop.upcoming(from: 0.25, every: 0.5, count: 4), [8, 9, 0, 1])
        XCTAssertFalse(loop.isFinished(at: 1e9))
    }

    func testFrameStoreKeepsRecentFramesWithinItsLimit() throws {
        let reader = try XCTUnwrap(TrajectoryReader(url: try trajectory(atoms: 8, frames: 12), format: nil))
        let size = FrameRecipe().build(try reader.frame(at: 0), frame: 0).byteCount
        let small = FrameStore(reader: reader, byteLimit: size * 3)
        for index in 0..<12 { XCTAssertEqual(try small.frame(at: index).scene.currentFrame, index) }
        XCTAssertLessThanOrEqual(small.readyFrameCount, 3)
        XCTAssertNil(small.newestReadyFrame(due: 5, shown: 4), "frame 5 was used longest ago")
        XCTAssertEqual(small.newestReadyFrame(due: 11, shown: 4)?.index, 11)

        // Building differently must not hand out frames that were built before.
        let store = FrameStore(reader: reader)
        _ = try store.frame(at: 11)
        var recipe = FrameRecipe()
        recipe.superCell = SuperCell(n1: 2, n2: 1, n3: 1)
        store.use(recipe)
        XCTAssertEqual(store.readyFrameCount, 0)
        XCTAssertEqual(try store.frame(at: 11).scene.atoms.count, 16)

        store.prefetch([3, 4])
        wait("frames built ahead") { store.readyFrameCount == 3 }
        XCTAssertEqual(store.newestReadyFrame(due: 5, shown: 2)?.index, 4, "the closest frame before the one that is due")
        XCTAssertThrowsError(try store.frame(at: 12))
    }

    /// Opening a file while a later frame of another one is shown must start at its first frame.
    func testOpeningAnotherAnimationStartsAtItsFirstFrame() throws {
        let controller = try open(try trajectory(frames: 6))
        controller.state.frameIndex = 4
        let other = try trajectory(atoms: 4, frames: 6)
        let first = Scene(loaded: try Parser.load(other, frameIndex: 0, as: nil))
        controller.loadFile(first, from: other)
        XCTAssertEqual(controller.state.frameIndex, 0)
        XCTAssertEqual(controller.scene.currentFrame, 0)
        XCTAssertEqual(controller.scene.atoms, first.atoms)
    }

    /// The timeline, the plots, the alignment and the trails read the file frame by frame.
    func testAlignmentAndTrailsKeepTheCentroidInPlace() throws {
        let url = try trajectory(frames: 6)
        let controller = try open(url)
        wait("thumbnails and metrics") {
            controller.state.timelineThumbnails.count == 6 && controller.state.frameMetrics.count == 6
        }
        let frames = try (0..<6).map { Scene(loaded: try Parser.load(url, frameIndex: $0, as: nil), analyzeSymmetry: false) }
        XCTAssertEqual(controller.state.frameMetrics, FrameMetrics.compute(frames: frames))

        controller.state.showTrajectoryTrails = true
        wait("trails") { controller.state.trajectoryTrailsAvailable }
        let raw = try XCTUnwrap(controller.renderer?.trajectoryTrails)
        XCTAssertEqual(raw.count, 8 * 7, "six positions and a gap for each of the eight atoms")
        XCTAssertEqual(Array(raw[0..<6]), frames.map { $0.atoms[0].coord })
        XCTAssertTrue(raw[6].x.isNaN, "without a gap the last position of one atom joins the first of the next")

        controller.state.frameIndex = 5
        let centroid = try XCTUnwrap(FrameMetrics.centroid(frames[0].atoms.map(\.coord)))
        controller.state.alignTrajectory = true
        let aligned = try XCTUnwrap(FrameMetrics.centroid(controller.scene.atoms.map(\.coord)))
        XCTAssertLessThan(distance(aligned, centroid), 1e-4, "alignment must also move the atoms of a crystal")
        wait("aligned trails") { controller.state.trajectoryTrailsAvailable }
        let last = try XCTUnwrap(controller.renderer?.trajectoryTrails[5])
        XCTAssertLessThan(distance(last, controller.scene.atoms[0].coord), 1e-4)

        controller.state.alignTrajectory = false
        XCTAssertEqual(controller.scene.atoms, frames[5].atoms)
    }
}
