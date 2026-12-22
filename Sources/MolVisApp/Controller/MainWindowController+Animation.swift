import AppKit
import MetalKit
import simd
import SwiftUI
import UniformTypeIdentifiers

/// Frame loading, playback, trails, metrics and animation export.
extension MainWindowController {
    /// Decode AXSF frame `index` and swap it into the current scene, preserving
    /// the camera and all UI-controllable state (display mode, scales, lighting,
    /// background, supercell, slab, show flags). Each frame is parsed fresh
    /// from sourceURL via Parser.load(frameIndex:).
    func reloadFrame(_ index: Int) {
        guard let url = sourceURL else { return }
        let wasReciprocalEditing = state.editKPathOnBZ || lastEditKPathOnBZ
        guard index >= 0, index < state.frameCount else {
            isReloadingFrame = true
            state.isPlaying = false
            state.frameIndex = scene.currentFrame
            isReloadingFrame = false
            stopPlayback()
            return
        }
        guard let loaded = try? Parser.load(url, frameIndex: index, as: forcedFormat) else {
            print("[mcrysden] failed to load frame \(index)")
            // Roll back the requested index and STOP playback so a corrupt tail
            // frame doesn't spin the timer retrying a frame that never loads.
            // Raise isReloadingFrame BEFORE mutating state so the synchronous
            // onChange -> syncFromState early-returns instead of reloading again.
            isReloadingFrame = true
            state.isPlaying = false
            state.frameIndex = scene.currentFrame
            isReloadingFrame = false
            stopPlayback()
            return
        }
        // Start from the freshly parsed frame but carry the LIVE UI state over
        // (not state.*, which lags by one onChange) so scrolling frames never
        // resets the view, supercell, slab, or appearance settings.
        var next = Scene(loaded: loaded)
        // When trajectory alignment is on, substitute the centroid-aligned atom
        // coordinates for this frame (applied before supercell/slab so the
        // expanded structure stays aligned). Other Scene fields come from the
        // freshly parsed frame below.
        if state.alignTrajectory, let aligned = alignedFrames, aligned.indices.contains(index) {
            next.atoms = aligned[index].atoms
        }
        let restoredDisplayMode = wasReciprocalEditing
            ? (reciprocalStructureDisplayMode ?? scene.displayMode)
            : scene.displayMode
        let restoredShowBZ = wasReciprocalEditing
            ? (reciprocalStructureShowBZ ?? scene.showBrillouinZone)
            : scene.showBrillouinZone
        let restoredOrthographic = wasReciprocalEditing
            ? (reciprocalStructureOrthographic ?? state.orthographic)
            : state.orthographic
        // Carry every appearance/display/quality setting from the previous
        // frame so scrubbing never silently resets the view. This replaces a
        // hand-maintained field list that silently drifted out of sync with
        // Scene. hbondPairs are NOT carried — they index the previous frame's
        // atoms — they are re-derived after install via hbondGeometryDidChange.
        next.adoptAppearance(from: scene)
        // adoptAppearance copies displayMode/showBrillouinZone from the old
        // frame; restore the reciprocal-editing overrides on top when active.
        next.displayMode = restoredDisplayMode
        next.showBrillouinZone = restoredShowBZ
        // Lighting + background are read from the live sidebar (the source of
        // truth), not the old frame the adopt call just copied.
        next.lighting = state.lighting
        next.backgroundType = state.backgroundType
        next.background = state.backgroundHex
        next.backgroundBottom = state.backgroundBottomHex
        // The freshly parsed scene already owns the right generated route for
        // its current structure/input reciprocal basis.  Transfer only a user
        // route, remapping fractional coordinates through Cartesian reciprocal
        // space when this frame changed that basis.  (Supercell/slab are applied
        // later and intentionally do not affect this base-cell decision.)
        next.transferKPathAcrossGeometryChange(from: scene)
        // Re-apply the CLI electronic-structure display flags (--bands/--dos/--band-surf)
        // to the freshly parsed frame so derived data survives frame changes.
        applyElectronicStructureFlags(to: &next)
        // The freshly parsed frame may carry a scalar field whose value range differs
        // from the frame we carried the level over (e.g. animated XSF). Clamp the
        // carried level into the new field's range so it stays meaningful; when the
        // level already fits, its value and iso-surface visibility both pass through
        // unchanged. With a no-field frame the level is inert (the renderer gates on
        // scalarField), so leave it untouched.
        if let field = next.scalarField {
            next.isoLevel = min(field.maxValue, max(field.minValue, next.isoLevel))
        }
        next.selectedAtoms = []                 // selection is per-frame
        next.measurementResult = nil
        next.measurementMode = state.measurementMode  // mode survives frame changes
        // Re-apply the current supercell and slab so the new frame matches the
        // framing the user had before the reload.
        next = next.widenSuperCell(SuperCell(n1: state.n1, n2: state.n2, n3: state.n3))
        if state.slabEnabled {
            let slab = Slab(planeA: Plane(h: state.slabA_h, k: state.slabA_k, l: state.slabA_l, distance: state.slabA_dist),
                            planeB: Plane(h: state.slabB_h, k: state.slabB_k, l: state.slabB_l, distance: state.slabB_dist))
            next = next.applySlab(slab)
        }
        next.currentFrame = index
        // Apply the live sidebar's preserved orbital selection and clamp the carried
        // isoLevel to the new field's range. Note: the multi-orbital branch below is
        // unreachable for AXSF animations (which yield no multi-orbital frames) but is the
        // source of truth for Gaussian-style multi-orbital cubes; it's covered by a
        // focused unit test (testMultiOrbitalSelectionAppliedDuringReload).
        let nOrbitals = next.multiOrbitalFields.count
        applySelectedOrbitalAndClampIso(scene: &next, currentOrbital: state.currentOrbital)
        if wasReciprocalEditing {
            // A reciprocal editor camera is tied to the old frame's BZ. Leave the
            // replacement in its normal structure framing instead of carrying it.
            next.camera = next.defaultCamera()
            next.camera.perspective = !restoredOrthographic
        } else {
            next.camera = camera
        }
        // ---- Side-bar per-frame metadata transaction ----
        // Hold BOTH isSyncingState AND isReloadingFrame true for the metadata writes
        // below so (a) the @Published didSet -> onChange -> syncFromState short-circuits
        // at the isSyncingState guard there, and (b) syncFromState's frame-recursion
        // branch (state.frameIndex != scene.currentFrame) does not re-enter reloadFrame
        // with the OLD scene still in place. We have not yet assigned self.scene = next,
        // so that branch WOULD otherwise loop until the stack overflows. Save/restore
        // both flags — isReloadingFrame is initialized true to fence the
        // frameIndex = index assignment below; isSyncingState is what we add on top.
        let outerSyncingState = isSyncingState
        isSyncingState = true
        isReloadingFrame = true
        defer {
            isReloadingFrame = false
            isSyncingState = outerSyncingState
        }
        state.frameIndex = index     // keep the two in sync; guarded from re-entry
        if wasReciprocalEditing {
            state.editKPathOnBZ = false
            state.displayMode = restoredDisplayMode
            state.showBrillouinZone = restoredShowBZ
            state.orthographic = restoredOrthographic
        }
        state.clearReciprocalEditorStatus()
        // Presence gates (no @Published, but harmlessly inside the held guard).
        state.hasScalarField = (next.scalarField != nil)
        state.hasFermiSurface = (next.fermiSurface != nil)
        state.hasGrid2D = (next.grid2D != nil)
        // Grid presence controls whether the plane can be shown, not the user's
        // preference. Carry the live scene's preference so it survives frames
        // without a grid, then mirror into state so the two agree.
        let resolvedShowColorPlane = scene.showColorPlane
        next.showColorPlane = resolvedShowColorPlane
        state.showColorPlane = resolvedShowColorPlane
        state.hasForceSet = (next.forceSet != nil)
        state.isCrystal = next.isCrystal
        state.crystalSymmetry = next.crystalSymmetry
        state.structureSummary = StructureSummary(next, symmetry: next.crystalSymmetry)
        // The route can have been regenerated (generated provenance) or
        // reciprocal-basis-remapped (user provenance). Mirror BOTH pieces while
        // the synchronous @Published callbacks are fenced; otherwise a later
        // unrelated sidebar change would push the old fractional coordinates
        // back into the newly installed frame and misclassify its provenance.
        state.replaceKPath(points: next.kPathPoints, breaks: next.kPathBreaks,
                           provenance: next.kPathProvenance, signature: next.kPathSignature)
        state.refreshKPathMetrics(for: next.cell)
        // The frame's route replaced the previous one wholesale; clear any stale
        // node highlight (the held isSyncingState guard fences syncFromState from
        // detecting the generation bump here, so clear directly and resync the token).
        renderer?.selectedKPathNode = nil
        renderer2D?.selectedKPathNode = nil
        selectedRouteNodeIndex = nil
        lastRouteGeneration = state.routeGeneration
        // Orbital picker: mirror the preserved & validated scene selection exactly
        // (applySelectedOrbitalAndClampIso already clamped + bounded it) so the
        // sidebar always agrees with the rendered frame, even for negative injected
        // state that has not yet been sanitized by syncFromState.
        state.orbitalCount = nOrbitals
        state.currentOrbital = next.currentOrbital
        // iso level: the just-carried next.isoLevel (already field-range-clamped above)
        // is mirrored so the slider matches the rendered frame's level.
        state.isoLevel = next.isoLevel
        // Slider range: use the field's actual bounds when present, otherwise clear
        // stale slider bounds back to the neutral default so they don't leak across.
        if let field = next.scalarField {
            state.isoRange = field.minValue...field.maxValue
        } else {
            state.isoRange = 0...1
        }
        // ---- end of held-guard transaction ----
        reciprocalStructureCamera = nil
        reciprocalStructureDisplayMode = nil
        reciprocalStructureShowBZ = nil
        reciprocalStructureOrthographic = nil
        reciprocalHoverCandidate = nil
        reciprocalHoverCursor = nil
        selectedRouteNodeIndex = nil
        lastEditKPathOnBZ = false
        renderer?.showBZLandmarks = false
        canvas.invalidateReciprocalAccessibilityFocus()
        loadGeneration += 1   // cancel any pending background drop loads
        self.scene = next
        // Refresh the graph views so the reloaded frame reflects the electronic-structure
        // flags (bands/DOS/band-surface) carried over from the previous frame.
        bandGrapher.bandStructure = next.bandStructure
        bandGrapher.highSymmetryIndices = next.bandStructure.map { bs in
            bs.kPoints.indices.filter { !bs.kPoints[$0].label.isEmpty }
        } ?? []
        dosGrapher.densityOfStates = next.densityOfStates
        linkedGraphs.bandView.bandStructure = next.bandStructure
        linkedGraphs.dosView.densityOfStates = next.densityOfStates
        bandSurfaceView.bandSurface = next.bandSurface
        state.electronicStructureEnabled = next.bandStructure != nil || next.densityOfStates != nil || next.bandSurface != nil
        if let mesh = next.bandStructure, mesh.isMesh, next.bandSurface != nil {
            state.bandSurfaceCandidates = BandSurfaceBuilder.bandInfos(mesh,
                                                                       bandOffset: next.bandSurface?.bandOffset ?? 0)
        }
        lastBandSurfaceBuildKey = nil
        rebuildBandSurface()
        bzEpoch += 1   // freshly parsed frame: cell/baseAtoms may differ, rebuild the editor BZ
        if wasReciprocalEditing {
            camera = scene.defaultCamera()
            camera.perspective = !restoredOrthographic
            scene.camera = camera
        }
        refreshStandardCrystalViewAvailability()
        // The color-plane is now drawn by the renderer in the Metal scene; frame
        // reloads update scene.grid2D which the renderer reads directly.
        updateContentVisibility()
        // A frame reload replaces the displayed atom ordering, invalidating any
        // installed two-structure comparison. This path renders later, so
        // suppress the invalidation render.
        invalidateComparisonRequest(render: false)
        coordinationGeometryDidChange()
        // The frame's atom set replaced the previous one: the carried settings are
        // already in `scene`, so mirror them back to the sidebar (a no-op in the
        // steady state) and re-derive the H-bond pairs for the new coordinates.
        mirrorTier1AppearanceToState(from: scene)
        hbondGeometryDidChange()
        refreshAtomTable()
        setNeedsRender()
        documentDidChange()
    }

    /// Apply a sidebar's preserved orbital selection to a freshly reloaded frame, and
    /// clamp the carried isoLevel into the selected field's range. Mirrors the logic
    /// `syncFromState()` uses for a multi-orbital scene but operates on the new frame
    /// before it is installed, so the renderer and the slider agree on which orbital
    /// is shown. Called from `reloadFrame` just before the metadata transaction.
    internal func applySelectedOrbitalAndClampIso(scene: inout Scene, currentOrbital: Int) {
        let nOrbitals = scene.multiOrbitalFields.count
        if nOrbitals > 0 {
            let idx = min(max(0, currentOrbital), nOrbitals - 1)
            scene.currentOrbital = idx
            scene.scalarField = scene.multiOrbitalFields[idx]
        }
        if let field = scene.scalarField {
            scene.isoLevel = min(field.maxValue, max(field.minValue, scene.isoLevel))
        }
    }

    /// Begin (or restart) the playback timer. Repeating at ~10 Hz; each tick
    /// advances frameIndex by one, wrapping to 0 at the end (or stopping — here
    /// we stop at the end and clear isPlaying for predictability).
    func startPlayback() {
        stopPlayback()
        let clamped = min(20.0, max(0.1, state.playbackSpeed))
        playTimer = Timer.scheduledTimer(withTimeInterval: 0.1 / Double(clamped), repeats: true) { [weak self] _ in
            guard let self else { return }
            if let next = SideBarState.nextFrame(after: self.state.frameIndex,
                                                count: self.state.frameCount,
                                                loop: self.state.loopPlayback) {
                self.state.frameIndex = next
            } else {
                self.state.isPlaying = false
            }
        }
    }

    func stopPlayback() {
        playTimer?.invalidate()
        playTimer = nil
    }

    /// True while a playback timer is installed and not yet invalidated. Test
    /// seam for playback-lifecycle assertions.
    var hasActivePlayTimer: Bool { playTimer != nil }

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

    // MARK: - Animation timeline + per-frame metrics

    /// Decode every frame of the current animation from sourceURL via Parser.
    /// Returns nil when there is no multi-frame source or any frame fails to load.
    func loadAllFrames() -> [Scene]? {
        guard let url = sourceURL, state.frameCount > 1 else { return nil }
        let count = state.frameCount
        guard count <= AnimationExporter.maxFrameCount else { return nil }
        var frames: [Scene] = []
        frames.reserveCapacity(count)
        for i in 0..<count {
            guard let loaded = try? Parser.load(url, frameIndex: i, as: forcedFormat) else {
                return nil
            }
            frames.append(Scene(loaded: loaded))
        }
        return frames
    }

    /// Pure snapshot-based frame decode for background use. Takes the source
    /// URL, frame count, and format as explicit parameters so the caller can
    /// snapshot them on the main thread before dispatching — never reads
    /// instance state (sourceURL / state.frameCount / forcedFormat) directly.
    static func loadAllFrames(from url: URL, count: Int, format: ParseFormat?) -> [Scene]? {
        guard count > 1, count <= AnimationExporter.maxFrameCount else { return nil }
        var frames: [Scene] = []
        frames.reserveCapacity(count)
        for i in 0..<count {
            guard let loaded = try? Parser.load(url, frameIndex: i, as: format) else {
                return nil
            }
            frames.append(Scene(loaded: loaded))
        }
        return frames
    }

    /// Flatten each atom's per-frame coordinates into a line-strip vertex array:
    /// for atom k the strip is [frame0.coord, frame1.coord, ...], concatenated
    /// for every atom index. Empty when frames have differing atom counts.
    /// Pure function of `frames` — safe to call from any thread.
    static func trajectoryTrailVertices(frames: [Scene]) -> [SIMD3<Float>] {
        guard let atomCount = frames.first?.atoms.count, atomCount > 0,
              frames.allSatisfy({ $0.atoms.count == atomCount }) else { return [] }
        var verts: [SIMD3<Float>] = []
        verts.reserveCapacity(atomCount * frames.count)
        for k in 0..<atomCount {
            for frame in frames {
                verts.append(frame.atoms[k].coord)
            }
        }
        return verts
    }

    /// Build timeline thumbnails and per-frame metrics for the current
    /// multi-frame source on a background queue, then publish on main. Cached by
    /// sourceURL + frameCount; stale generations are discarded by token.
    func refreshAnimationData() {
        guard let url = sourceURL, state.frameCount > 1 else {
            cancelAnimationDataRequest()
            let generation = animationDataGeneration
            DispatchQueue.main.async { [weak self] in
                guard let self, self.animationDataGeneration == generation,
                      (!self.state.timelineThumbnails.isEmpty || !self.state.frameMetrics.isEmpty) else { return }
                self.state.setTimelineThumbnails([])
                self.state.frameMetrics = []
                self.state.trajectoryTrailsAvailable = false
            }
            return
        }
        let key = (url: url, count: state.frameCount)
        if let existing = lastAnimationDataKey, existing == key { return }
        lastAnimationDataKey = key

        cancelAnimationDataRequest()
        let token = animationDataGeneration
        let cancellationToken = CoordinationCancellationToken()
        animationDataCancellationToken = cancellationToken
        let thumbSize = CGSize(width: 128, height: 96)
        // Snapshot ALL main-thread inputs before dispatch so the background
        // closure never touches self.state / self.camera off the main thread.
        let cam = camera
        let showTrails = state.showTrajectoryTrails
        let count = state.frameCount
        let format = forcedFormat
        DispatchQueue.global(qos: .userInitiated).async {
            guard !cancellationToken.isCancelled() else { return }
            guard let frames = Self.loadAllFrames(from: url, count: count, format: format) else {
                return
            }
            var images: [CGImage] = []
            var metrics: [FrameMetric] = []
            var trails: [SIMD3<Float>] = []
            var ok = true
            do {
                images = try TimelineThumbnails.render(frames: frames, camera: cam, size: thumbSize)
            } catch {
                ok = false
            }
            if ok {
                metrics = FrameMetrics.compute(frames: frames)
                if showTrails && !cancellationToken.isCancelled() {
                    trails = Self.trajectoryTrailVertices(frames: frames)
                }
            }
            guard !cancellationToken.isCancelled() else { return }
            DispatchQueue.main.async { [weak self] in
                // Re-check the token ON THE MAIN THREAD: a generation bump between
                // the background read and this block must discard stale data.
                guard let self, !cancellationToken.isCancelled(),
                      self.animationDataGeneration == token,
                      self.animationDataCancellationToken === cancellationToken else { return }
                self.state.setTimelineThumbnails(images)
                self.state.frameMetrics = metrics
                if self.state.showTrajectoryTrails {
                    self.state.trajectoryTrailsAvailable = true
                    self.renderer?.trajectoryTrails = trails
                }
                self.animationDataCancellationToken = nil
            }
        }
    }

    /// Load all frames, centroid-align them to frame 0, and cache the result in
    /// `alignedFrames`. Then reload the currently-displayed frame so the aligned
    /// coordinates take effect immediately. No-op (leaving the cache nil) when
    /// there is no multi-frame source.
    func refreshAlignedFrames() {
        guard let url = sourceURL, state.frameCount > 1 else {
            alignedFrames = nil
            return
        }
        guard let frames = loadAllFrames() else {
            alignedFrames = nil
            return
        }
        alignedFrames = FrameMetrics.alignCentroid(frames: frames, to: 0)
        // Take effect on the currently displayed frame without disturbing playback.
        reloadFrame(state.frameIndex)
    }

    /// Recompute the trajectory-trail strip and push it to the renderer. Called
    /// when the user toggles the trail overlay on. Uses the centroid-aligned
    /// frames when alignment is on, so trails and alignment compose.
    func refreshTrajectoryTrails() {
        guard state.showTrajectoryTrails else {
            renderer?.showTrajectoryTrails = false
            return
        }
        guard let url = sourceURL, state.frameCount > 1 else { return }
        if state.trajectoryTrailsAvailable {
            renderer?.showTrajectoryTrails = true
            return
        }
        cancelAnimationDataRequest()
        let token = animationDataGeneration
        let cancellationToken = CoordinationCancellationToken()
        animationDataCancellationToken = cancellationToken
        // Snapshot ALL main-thread inputs before dispatch. alignedFrames is
        // main-thread-owned; reading it off-main is a race, so capture it (or
        // nil) here. When nil, the background path decodes from the snapshots.
        let prealigned = state.alignTrajectory ? alignedFrames : nil
        let count = state.frameCount
        let format = forcedFormat
        DispatchQueue.global(qos: .userInitiated).async {
            guard !cancellationToken.isCancelled() else { return }
            guard let frames = prealigned ?? Self.loadAllFrames(from: url, count: count, format: format) else {
                return
            }
            let trails = Self.trajectoryTrailVertices(frames: frames)
            guard !cancellationToken.isCancelled() else { return }
            DispatchQueue.main.async { [weak self] in
                // Re-check the token ON THE MAIN THREAD: a generation bump between
                // the background read and this block must discard stale data.
                guard let self, !cancellationToken.isCancelled(),
                      self.animationDataGeneration == token,
                      self.animationDataCancellationToken === cancellationToken else { return }
                guard self.state.showTrajectoryTrails else {
                    self.animationDataCancellationToken = nil
                    return
                }
                self.state.trajectoryTrailsAvailable = true
                self.renderer?.trajectoryTrails = trails
                self.renderer?.showTrajectoryTrails = true
                self.animationDataCancellationToken = nil
            }
        }
    }

    func exportFrameMetricsCSV(_ csv: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "frame_metrics.csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.beginSheetModal(for: window) { result in
            guard result == .OK, let url = panel.url else { return }
            do { try csv.write(to: url, atomically: true, encoding: .utf8) }
            catch { print("[mcrysden] frame metrics CSV export failed: \(error)") }
        }
    }

    func exportAnimation(to url: URL) {
        let ext = url.pathExtension.lowercased()
        let format: AnimationExportFormat
        switch ext {
        case "apng": format = .apng
        case "mp4": format = .mp4
        default: format = .gif
        }
        // Guard against overwriting the loaded source BEFORE dispatching: a
        // successful background export would otherwise destroy the scene source.
        do {
            try App.validateGUIWriteDestination(url, source: sourceURL)
        } catch {
            presentExportError(error, title: "Animation export failed")
            return
        }
        cancelAnimationDataRequest()
        let token = animationDataGeneration
        let cancellationToken = CoordinationCancellationToken()
        animationDataCancellationToken = cancellationToken
        // Snapshot main-thread inputs for the background closure.
        let cam = camera
        let count = state.frameCount
        let forced = forcedFormat
        DispatchQueue.global(qos: .userInitiated).async {
            guard !cancellationToken.isCancelled() else { return }
            do {
                guard let frames = Self.loadAllFrames(from: url, count: count, format: forced) else {
                    throw ParseError.io(path: url.path, reason: "failed to load animation frames")
                }
                guard !cancellationToken.isCancelled() else { return }
                try AnimationExporter.export(frames: frames, camera: cam,
                                             size: CGSize(width: 640, height: 480),
                                             fps: 10, format: format, to: url)
            } catch {
                DispatchQueue.main.async { [weak self] in
                    guard let self, !cancellationToken.isCancelled(),
                          self.animationDataGeneration == token,
                          self.animationDataCancellationToken === cancellationToken else { return }
                    self.animationDataCancellationToken = nil
                    self.presentExportError(error, title: "Animation export failed")
                }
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
