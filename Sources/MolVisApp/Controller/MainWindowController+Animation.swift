import AppKit
import MetalKit
import simd
import SwiftUI
import UniformTypeIdentifiers

/// Animations: showing a frame, playback, the timeline, trails and export.
extension MainWindowController {
    // MARK: - Showing a frame

    /// Shows frame `index` of the open file. The view stays as it is: camera, supercell, slab and
    /// every setting of the sidebar.
    func reloadFrame(_ index: Int) {
        guard sourceURL != nil else { return }
        guard (0..<state.frameCount).contains(index) else {
            rejectFrame()
            return
        }
        do {
            let frames = try openFrames()
            frames.use(frameRecipe())
            install(try frames.frame(at: index), at: index)
            if live.playback == nil { frames.prefetch([index + 1, index - 1, index + 2]) }
        } catch {
            rejectFrame()
            reportProblem(error, title: "Frame \(index + 1) could not be read")
            return
        }
        // After a jump during playback, continue from the chosen frame.
        restartPlaybackClock()
        analyzeSymmetryWhenSettled()
    }

    /// Goes back to the frame on screen and stops playback, so that a damaged frame is not
    /// requested over and over.
    private func rejectFrame() {
        holdingSync {
            state.isPlaying = false
            state.frameIndex = scene.currentFrame
        }
        stopPlayback()
    }

    /// The frames of the open file. Normally they are indexed in the background after opening; if
    /// they are needed earlier, that happens now.
    private func openFrames() throws -> FrameStore {
        if let frames = live.frames { return frames }
        guard let url = sourceURL else { throw ParseError.io(path: "", reason: "no file is open") }
        guard let reader = TrajectoryReader(url: url, format: forcedFormat) else {
            throw ParseError.io(path: url.path, reason: "the file no longer contains several frames")
        }
        let frames = FrameStore(reader: reader)
        live.frames = frames
        return frames
    }

    /// How frames have to be built to match the window.
    private func frameRecipe() -> FrameRecipe {
        var recipe = FrameRecipe()
        recipe.superCell = SuperCell(n1: state.n1, n2: state.n2, n3: state.n3)
        recipe.slab = requestedSlab
        recipe.bondFactor = state.bondFactor
        recipe.hbondSettings = state.hbondSettings
        recipe.alignedCenter = live.alignedCenter
        // The path that --bands plots follows from the symmetry.
        recipe.includesSymmetry = electronicStructureFlags != ElectronicStructureFlags()
        return recipe
    }

    /// Replaces the shown frame. Everything that takes long was done when the frame was built.
    private func install(_ frame: AnimationFrame, at index: Int) {
        // Held until the end: the sidebar is written before the scene, and a sync in between would
        // push the old frame's values into the new one, or load the old frame again.
        holdingSync {
            var previous = scene
            let editorWasOpen = state.editKPathOnBZ || lastEditKPathOnBZ
            if editorWasOpen {
                // The k-path editor shows the Brillouin zone of the old frame. Close it.
                previous.displayMode = reciprocalStructureDisplayMode ?? scene.displayMode
                previous.showBrillouinZone = reciprocalStructureShowBZ ?? scene.showBrillouinZone
            }
            var next = frame.scene
            next.continueView(of: previous, orbital: state.currentOrbital)
            applyElectronicStructureFlags(to: &next)
            next.camera = camera
            if editorWasOpen { closeKPathEditor(for: &next) }

            showInSidebar(next)
            live.symmetryInput = frame.symmetryInput
            scene = next
            if editorWasOpen { camera = next.camera }
            showGraphs(of: next, after: previous)
            if editorWasOpen || previous.cell != next.cell { refreshStandardCrystalViewAvailability() }
            refreshBasisTransformAvailability()
            updateContentVisibility()
            // The comparison was matched against the previous frame. The render follows below.
            invalidateComparisonRequest(render: false)
            coordinationGeometryDidChange()
            // The frame came with its hydrogen bonds.
            lastHbondFingerprint = Self.hbondFingerprint(for: next)
            updatePowderXRD()
            refreshAtomTable()
        }
        setNeedsRender()
        documentDidChange()
    }

    /// Runs `body` without pushing the sidebar into the scene for each value that `body` shows there.
    private func holdingSync(_ body: () -> Void) {
        let wasSyncing = isSyncingState
        let wasReloading = isReloadingFrame
        isSyncingState = true
        isReloadingFrame = true
        body()
        isSyncingState = wasSyncing
        isReloadingFrame = wasReloading
    }

    /// Restores the view from before the k-path editor was opened. Its camera belongs to the
    /// Brillouin zone of the old frame, so the new frame gets the default camera.
    private func closeKPathEditor(for next: inout Scene) {
        let orthographic = reciprocalStructureOrthographic ?? state.orthographic
        next.camera = next.defaultCamera()
        next.camera.perspective = !orthographic
        state.editKPathOnBZ = false
        state.show(next.displayMode, in: \.displayMode)
        state.show(next.showBrillouinZone, in: \.showBrillouinZone)
        state.show(orthographic, in: \.orthographic)
        reciprocalStructureCamera = nil
        reciprocalStructureDisplayMode = nil
        reciprocalStructureShowBZ = nil
        reciprocalStructureOrthographic = nil
        reciprocalHoverCandidate = nil
        reciprocalHoverCursor = nil
        lastEditKPathOnBZ = false
        renderer?.showBZLandmarks = false
        canvas.invalidateReciprocalAccessibilityFocus()
    }

    /// Shows what the file says about this frame. Runs for every frame of a playback, so it writes
    /// only what changed.
    private func showInSidebar(_ next: Scene) {
        state.show(next.currentFrame, in: \.frameIndex)
        if state.reciprocalEditorStatusText != nil { state.clearReciprocalEditorStatus() }
        state.show(next.isCrystal, in: \.isCrystal)
        state.show(next.fermiSurface != nil, in: \.hasFermiSurface)
        state.show(next.grid2D != nil, in: \.hasGrid2D)
        state.show(next.showColorPlane, in: \.showColorPlane)
        state.show(next.forceSet != nil, in: \.hasForceSet)
        state.show(next.scalarField != nil, in: \.hasScalarField)
        state.show(next.multiOrbitalFields.count, in: \.orbitalCount)
        state.show(next.currentOrbital, in: \.currentOrbital)
        state.show(next.isoLevel, in: \.isoLevel)
        var isoRange: ClosedRange<Float> = 0...1
        if let field = next.scalarField { isoRange = field.minValue...field.maxValue }
        state.show(isoRange, in: \.isoRange)
        // A supercell can have too many atoms for one frame and not for another.
        state.show(next.superCell.n1, in: \.n1)
        state.show(next.superCell.n2, in: \.n2)
        state.show(next.superCell.n3, in: \.n3)
        showSymmetryInSidebar(next)
    }

    private func showSymmetryInSidebar(_ next: Scene) {
        if state.crystalSymmetry != nil || next.crystalSymmetry != nil {
            state.crystalSymmetry = next.crystalSymmetry
        }
        state.show(StructureSummary(next, symmetry: next.crystalSymmetry), in: \.structureSummary)
        let routeChanged = state.kPathPoints != next.kPathPoints || state.kPathBreaks != next.kPathBreaks
            || state.kPathProvenance != next.kPathProvenance || state.kPathSignature != next.kPathSignature
        if routeChanged {
            state.replaceKPath(points: next.kPathPoints, breaks: next.kPathBreaks,
                               provenance: next.kPathProvenance, signature: next.kPathSignature)
            clearRouteSelectionAfterReplacement()
        }
        if routeChanged || scene.cell != next.cell { state.refreshKPathMetrics(for: next.cell) }
    }

    // MARK: - Symmetry

    /// Searches the symmetry of the shown frame once the user has stayed on it for a moment. While
    /// the animation plays no frame stays, and the sidebar shows no symmetry rather than an old one.
    func analyzeSymmetryWhenSettled() {
        live.symmetry.cancel()
        guard live.playback == nil, state.frameCount > 1, scene.crystalSymmetry == nil else { return }
        let shown = scene
        let input = live.symmetryInput
        live.symmetry.start(after: 0.15, work: { _ -> Scene in
            var analyzed = shown
            analyzed.findSymmetry(input: input)
            return analyzed
        }, deliver: { [weak self] analyzed in
            self?.installSymmetry(of: analyzed)
        })
    }

    private func installSymmetry(of analyzed: Scene) {
        // An edit can have changed the atoms, and found the symmetry itself, in the meantime.
        guard scene.currentFrame == analyzed.currentFrame, scene.crystalSymmetry == nil,
              scene.baseAtoms == analyzed.baseAtoms, scene.cell == analyzed.cell else { return }
        func adopt(_ target: inout Scene) {
            target.crystalSymmetry = analyzed.crystalSymmetry
            guard target.kPathProvenance == .generated else { return }
            target.kPathPoints = analyzed.kPathPoints
            target.kPathBreaks = analyzed.kPathBreaks
            target.kPathSignature = analyzed.kPathSignature
        }
        live.frames?.update(analyzed.currentFrame, with: adopt)
        var next = scene
        adopt(&next)
        holdingSync { showSymmetryInSidebar(next) }
        scene = next
        refreshBasisTransformAvailability()
        updatePowderXRD()
        setNeedsRender()
    }

    // MARK: - Playback

    /// Starts playback at the shown frame, or at the first one when the last frame is shown.
    func startPlayback() {
        let isRestart = live.playback != nil
        stopPlayback()
        if !isRestart, !state.loopPlayback, state.frameCount > 1, scene.currentFrame == state.frameCount - 1 {
            reloadFrame(0)
        }
        let duration = Self.playbackInterval(speed: state.playbackSpeed)
        // No display shows much more than this, so skip frames instead of drawing them unseen. The
        // timer fires a little late, so that the next frame is due for certain.
        let tick = max(duration, 1.0 / 60)
        let timer = Timer(fire: Date(timeIntervalSinceNow: tick + 0.002), interval: tick, repeats: true) { [weak self] _ in
            self?.showDueFrame()
        }
        let clock = PlaybackClock(startFrame: scene.currentFrame, startTime: ProcessInfo.processInfo.systemUptime,
                                  frameDuration: duration, frameCount: state.frameCount, loops: state.loopPlayback)
        live.playback = LiveUpdates.Playback(clock: clock, timer: timer)
        live.symmetry.cancel()
        // The common modes keep playback running while the user drags a slider or opens a menu.
        RunLoop.main.add(timer, forMode: .common)
        if let frames = live.frames { prefetchUpcomingFrames(of: frames) }
    }

    func stopPlayback() {
        live.playback?.timer.invalidate()
        live.playback = nil
        live.frames?.cancelPrefetch()
    }

    /// True while the animation plays. For tests.
    var hasActivePlayTimer: Bool { live.playback != nil }

    /// Called by the playback timer. Shows the frame that is due if it is ready, or the closest one
    /// before it. It never waits for a frame, so a slow file skips frames and stays on time.
    private func showDueFrame() {
        guard let clock = live.playback?.clock else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard !clock.isFinished(at: now), let frames = try? openFrames() else {
            // The last frame can have been skipped. Playback always ends on it.
            if state.frameCount > 1, scene.currentFrame != state.frameCount - 1 { reloadFrame(state.frameCount - 1) }
            state.isPlaying = false
            return
        }
        frames.use(frameRecipe())
        let due = clock.frame(at: now)
        if due != scene.currentFrame {
            if let error = frames.failure(at: due) {
                rejectFrame()
                reportProblem(error, title: "Frame \(due + 1) could not be read")
                return
            }
            if let ready = frames.newestReadyFrame(due: due, shown: scene.currentFrame) {
                install(ready.frame, at: ready.index)
            }
        }
        prefetchUpcomingFrames(of: frames)
    }

    private func prefetchUpcomingFrames(of frames: FrameStore) {
        guard let playback = live.playback else { return }
        // Start with the frame that is due when the first build ends, and leave enough time between
        // the frames for two builds running side by side.
        let buildTime = frames.buildTime
        let interval = max(playback.timer.timeInterval, buildTime / 2)
        let start = ProcessInfo.processInfo.systemUptime + buildTime
        frames.prefetch(playback.clock.upcoming(from: start, every: interval, count: frames.prefetchLimit))
    }

    private func restartPlaybackClock() {
        guard let clock = live.playback?.clock else { return }
        live.playback?.clock = PlaybackClock(startFrame: scene.currentFrame,
                                             startTime: ProcessInfo.processInfo.systemUptime,
                                             frameDuration: clock.frameDuration,
                                             frameCount: clock.frameCount, loops: clock.loops)
    }

    /// Follows the play button, the speed and the loop switch of the sidebar.
    func syncPlayback() {
        if state.isPlaying {
            let duration = Self.playbackInterval(speed: state.playbackSpeed)
            let clock = live.playback?.clock
            if clock?.frameDuration != duration || clock?.loops != state.loopPlayback { startPlayback() }
        } else if live.playback != nil {
            stopPlayback()
            analyzeSymmetryWhenSettled()
        }
    }

    /// Clamp `index` into the valid frame range and jump to it. Mirrors the
    /// sidebar Prev/Next buttons, which simply assign `state.frameIndex`; the
    /// resulting `onChange` → `syncFromState` → `reloadFrame` advances the scene.
    func seekToFrame(_ index: Int) {
        guard state.frameCount > 0 else { return }
        let clamped = min(max(0, index), state.frameCount - 1)
        state.frameIndex = clamped
    }

    /// Pure interval math for the playback timer, exposed for testing. 10 Hz
    /// scaled by `speed`, clamped to the 0.1...20 defensive range.
    static func playbackInterval(speed: Float) -> TimeInterval {
        let clamped = min(20.0, max(0.1, Double(speed)))
        return 0.1 / clamped
    }

    // MARK: - Timeline, alignment and trails

    /// Forgets the animation that was open before and prepares the new one. A structure without
    /// frames has a `frameCount` of 0 or 1.
    func animationSourceDidChange(frameIndex: Int, frameCount: Int) {
        live.cancelAll()
        live.frames = nil
        live.alignedCenter = nil
        live.trailRequest = nil
        renderer?.trajectoryTrails = []
        renderer?.showTrajectoryTrails = false
        holdingSync {
            state.frameIndex = frameIndex
            state.frameCount = frameCount
            state.isPlaying = false
            state.alignTrajectory = false
            state.trajectoryTrailsAvailable = false
            showTimeline(thumbnails: [], metrics: [])
        }
        guard let url = sourceURL, frameCount > 1 else { return }
        let format = forcedFormat
        live.indexing.start(work: { _ in TrajectoryReader(url: url, format: format) }, deliver: { [weak self] reader in
            guard let self, let reader else { return }
            if self.live.frames == nil { self.live.frames = FrameStore(reader: reader) }
            self.loadTimeline(from: reader)
            self.syncTrails()
        })
    }

    /// Draws the thumbnails, then reads all frames for the plots.
    private func loadTimeline(from reader: TrajectoryReader) {
        let camera = self.camera
        let size = CGSize(width: 128, height: 96)
        live.thumbnails.start(work: { isCancelled -> [CGImage]? in
            let images = try? TimelineThumbnails.render(count: reader.frameCount, camera: camera, size: size,
                                                        isCancelled: isCancelled) { index in
                Scene(loaded: try reader.frame(at: index), analyzeSymmetry: false)
            }
            return images ?? nil
        }, deliver: { [weak self] images in
            if let images { self?.state.setTimelineThumbnails(images) }
        })
        live.metrics.start(work: { isCancelled in
            TrajectoryScan.metrics(of: reader, isCancelled: isCancelled)
        }, deliver: { [weak self] metrics in
            guard let self, let metrics else { return }
            self.showTimeline(thumbnails: nil, metrics: metrics)
        })
    }

    private func showTimeline(thumbnails: [CGImage]?, metrics: [FrameMetric]) {
        if let thumbnails { state.setTimelineThumbnails(thumbnails) }
        state.show(metrics, in: \.frameMetrics)
        framePlotsView?.metrics = metrics
        framePlotsView?.needsDisplay = true
    }

    /// Follows the alignment switch: with alignment, the centroid of every frame stays where it is
    /// in the first one.
    func syncAlignment() {
        guard state.alignTrajectory != (live.alignedCenter != nil) else { return }
        live.alignedCenter = nil
        if state.alignTrajectory {
            if let first = try? openFrames().reader.frame(at: 0) {
                live.alignedCenter = FrameMetrics.centroid(first.atoms.map(\.coord))
            }
            if live.alignedCenter == nil {
                state.alignTrajectory = false
                return
            }
        }
        reloadFrame(scene.currentFrame)
    }

    /// Follows the trail switch. The paths are read once and kept until the document or the
    /// alignment changes.
    func syncTrails() {
        guard state.showTrajectoryTrails, state.frameCount > 1 else {
            if live.trails.isRunning {
                live.trails.cancel()
                live.trailRequest = nil
            }
            renderer?.showTrajectoryTrails = false
            return
        }
        let request = LiveUpdates.TrailRequest(alignedCenter: live.alignedCenter)
        guard live.trailRequest != request else {
            renderer?.showTrajectoryTrails = state.trajectoryTrailsAvailable
            return
        }
        guard let reader = try? openFrames().reader else { return }
        live.trailRequest = request
        // Paths of another alignment must not stay on screen.
        renderer?.showTrajectoryTrails = false
        state.show(false, in: \.trajectoryTrailsAvailable)
        live.trails.start(work: { isCancelled in
            TrajectoryScan.trails(of: reader, alignedCenter: request.alignedCenter, isCancelled: isCancelled)
        }, deliver: { [weak self] points in
            guard let self, let points else { return }
            self.showTrails(points)
        })
    }

    private func showTrails(_ points: [SIMD3<Float>]) {
        guard !points.isEmpty else {
            state.showTrajectoryTrails = false
            let reason = "Trails need the same atoms in every frame, and at most "
                + "\(TrajectoryScan.maxTrailPoints / 3) of them."
            reportProblem(ParseError.io(path: sourceURL?.path ?? "", reason: reason), title: "Trails are not available")
            return
        }
        renderer?.trajectoryTrails = points
        renderer?.showTrajectoryTrails = true
        state.show(true, in: \.trajectoryTrailsAvailable)
        setNeedsRender()
    }

    // MARK: - Export

    func exportFrameMetricsCSV(_ csv: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "frame_metrics.csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.beginSheetModal(for: window) { result in
            guard result == .OK, let url = panel.url else { return }
            do { try csv.write(to: url, atomically: true, encoding: .utf8) }
            catch { self.presentExportError(error, title: "Frame metrics export failed") }
        }
    }

    func exportAnimation(to url: URL) {
        let format: AnimationExportFormat
        switch url.pathExtension.lowercased() {
        case "apng", "png": format = .apng
        case "mp4": format = .mp4
        default: format = .gif
        }
        let reader: TrajectoryReader
        do {
            // Writing onto the open file would destroy it.
            try App.validateGUIWriteDestination(url, source: sourceURL)
            reader = try openFrames().reader
        } catch {
            presentExportError(error, title: "Animation export failed")
            return
        }
        // The movie shows what the window shows now, whatever the user changes while it is written.
        let recipe = frameRecipe()
        let shown = scene
        let camera = self.camera
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                try AnimationExporter.export(frameCount: reader.frameCount, camera: camera,
                                             size: CGSize(width: 640, height: 480), fps: 10,
                                             format: format, to: url) { index in
                    var frame = recipe.build(try reader.frame(at: index), frame: index).scene
                    frame.continueView(of: shown, orbital: shown.currentOrbital)
                    return frame
                }
            } catch {
                DispatchQueue.main.async { self?.presentExportError(error, title: "Animation export failed") }
            }
        }
    }

    func saveProject(to url: URL) {
        do {
            try App.validateGUIWriteDestination(url, source: sourceURL)
            try ProjectStore.save(scene, to: url)
        } catch {
            presentExportError(error, title: "Save project failed")
        }
    }

    /// Lazily create and show the per-frame metrics plot window. Hosts a
    /// `FrameMetricsPlotView` with a metric picker (NSSegmentedControl) and a CSV
    /// export button. The plot is repopulated from `state.frameMetrics` each time
    /// the window is shown.
    func showFramePlots() {
        if framePlotsWindow == nil {
            let plot = FrameMetricsPlotView(frame: NSRect(x: 0, y: 0, width: 640, height: 360))
            plot.autoresizingMask = [.width, .height]
            plot.metrics = state.frameMetrics
            plot.metric = .volume
            framePlotsView = plot

            // Metric picker (one segment per FrameMetricField).
            let seg = NSSegmentedControl(frame: NSRect(x: 8, y: 4, width: 320, height: 24))
            seg.segmentCount = FrameMetricField.allCases.count
            for (i, field) in FrameMetricField.allCases.enumerated() {
                seg.setLabel(field.label, forSegment: i)
                seg.setWidth(80, forSegment: i)
            }
            seg.selectedSegment = FrameMetricField.volume.rawValue
            seg.autoresizingMask = .maxXMargin
            seg.target = self
            seg.action = #selector(framePlotMetricChanged(_:))

            // CSV export button.
            let exportButton = NSButton(frame: NSRect(x: 340, y: 4, width: 96, height: 24))
            exportButton.title = "Export CSV"
            exportButton.bezelStyle = .rounded
            exportButton.autoresizingMask = .maxXMargin
            exportButton.target = self
            exportButton.action = #selector(framePlotExportCSV(_:))

            // Container: picker + export on top, plot filling below.
            let container = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 360))
            container.addSubview(plot)
            container.addSubview(seg)
            container.addSubview(exportButton)
            plot.frame = NSRect(x: 0, y: 32, width: 640, height: 328)

            let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 360),
                               styleMask: [.titled, .closable, .miniaturizable, .resizable],
                               backing: .buffered, defer: false)
            win.title = "Frame Metrics"
            win.isReleasedWhenClosed = false
            win.contentView = container
            framePlotsWindow = win
        }
        framePlotsView?.metrics = state.frameMetrics
        framePlotsWindow?.makeKeyAndOrderFront(nil)
    }

    /// Switch the displayed metric of the live plot window.
    @objc func framePlotMetricChanged(_ sender: NSSegmentedControl) {
        let field = FrameMetricField(rawValue: sender.selectedSegment) ?? .volume
        framePlotsView?.metric = field
        framePlotsView?.setNeedsDisplay(framePlotsView?.bounds ?? .zero)
    }

    /// Export the displayed metrics CSV via a save panel.
    @objc func framePlotExportCSV(_ sender: Any) {
        guard let csv = framePlotsView?.csv(), !csv.isEmpty else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "frame_metrics.csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.beginSheetModal(for: window) { result in
            guard result == .OK, let url = panel.url else { return }
            do { try csv.write(to: url, atomically: true, encoding: .utf8) }
            catch { self.presentExportError(error, title: "Frame metrics export failed") }
        }
    }
}
