import AppKit
import MetalKit
import simd
import SwiftUI
import UniformTypeIdentifiers

/// Opening, installing, reverting and saving documents.
extension MainWindowController {
    /// Apply a freshly-loaded scene: reframe the camera ONCE (spec §6 — the
    /// camera resets on file open) and sync the sidebar so the next sidebar
    /// change does not clobber the loaded state with defaults. Records the
    /// source URL/format so AXSF animation can re-parse individual frames, and
    /// populates the animation controls (frameCount > 1 => show playback).
    /// A normal structure load passes no bookmarks and therefore starts empty;
    /// App passes restored slots when opening a companion `.mvis-state` file.
    func loadFile(_ scene: Scene, from url: URL? = nil, format: ParseFormat? = nil,
                  frameIndex: Int = 0, cameraBookmarks: [CameraBookmark?] = []) {
        loadGeneration += 1   // cancel any pending background drop loads
        clearReciprocalFocusForSceneReplacement()
        installCameraBookmarks(cameraBookmarks)
        // A new document invalidates any two-structure comparison: the reference
        // was matched against the previous atom ordering. Drop readouts, panel
        // content, and displacement arrows before installing the new scene.
        // loadFile renders later, so suppress the invalidation render.
        invalidateComparisonRequest(render: false)
        self.scene = scene
        self.sourceURL = url
        self.forcedFormat = format
        if let url {
            // Record in the standard recent-documents list and persist the path so
            // the file can be reopened on the next launch when no CLI input is given.
            NSDocumentController.shared.noteNewRecentDocumentURL(url)
            UserDefaults.standard.set(url.path, forKey: App.lastOpenedURLKey)
            startFileWatching(url)
        }
        // Basis transforms are session-only; a fresh file open restores the input
        // representation regardless of any transform applied to the previous scene.
        currentCellRepresentation = .input
        installScene(scene, frameIndex: frameIndex,
                     frameCount: url.map { Parser.frameCount($0, as: format) } ?? 1)
    }

    /// Shows a document read by `App.loadDocument`, with what its state restores besides the scene.
    func show(_ document: LoadedDocument) {
        loadFile(document.scene, from: document.sourceURL, format: document.format,
                 frameIndex: document.scene.currentFrame, cameraBookmarks: document.cameraBookmarks)
        // The scene does not hold the sampling density, so it did not reach the sidebar yet.
        state.kPathSampling = document.kPathSampling
        guard let camera = document.camera else { return }
        self.camera = camera
        scene.camera = camera
        // Set the switch from the restored camera, or the next sidebar change would undo it.
        state.orthographic = !camera.perspective
        setNeedsRender()
    }

    /// Re-apply the CLI electronic-structure display flags (--bands/--dos/--band-surf)
    /// to a scene that is about to be installed, so derived data survives GUI
    /// re-parses (revert, frame changes). Failures are non-fatal here: the GUI
    /// already reported them at open time; a reload leaves the scene unchanged.
    func applyElectronicStructureFlags(to scene: inout Scene) {
        let flags = electronicStructureFlags
        guard flags.isAny else { return }
        do {
            try App.applyElectronicStructureFlags(scene: &scene, flags: flags,
                                                  kPathSampling: state.kPathSampling)
        } catch {
            print("[mcrysden] warning: electronic-structure flags failed on reload: \(error)")
        }
    }

    /// Everything that follows the source/url bookkeeping in `loadFile`: installs the
    /// scene, rebuilds the editor BZ, syncs the sidebar, reframes the camera, installs
    /// graph data, and initialises the animation controls. Extracted so that in-scene
    /// transforms (basis/deformation/cluster/surface) can reinstall a derived scene
    /// through the exact same path without re-opening the source file. Byte-identical
    /// to the former tail of `loadFile` for the primary open/revert/drop paths.
    func installScene(_ scene: Scene, frameIndex: Int, frameCount: Int) {
        var scene = scene
        applyElectronicStructureFlags(to: &scene)
        self.scene = scene
        bzEpoch += 1   // new scene: cell/baseAtoms may differ, rebuild the editor BZ
        state.syncFromScene(scene)
        mirrorTier1AppearanceToState(from: scene)
        refreshBasisTransformAvailability()
        // syncFromScene exits edit mode (editKPathOnBZ -> false); mirror that into the
        // renderer so a freshly-loaded scene can't leave stale landmark crosses drawn.
        renderer?.showBZLandmarks = state.editKPathOnBZ
        // A freshly-loaded scene has its own route; clear any stale node highlight
        // left over from the previous scene (its index may now be out of range).
        // syncFromScene installed that route via replaceKPath (bumping routeGeneration);
        // resync the token so the next syncFromState does not treat the fresh route as
        // a wholesale replacement and clear a newly-set selection.
        renderer?.selectedKPathNode = nil
        renderer2D?.selectedKPathNode = nil
        selectedRouteNodeIndex = nil
        lastRouteGeneration = state.routeGeneration
        applyCameraForNewSceneIfNeeded()
        // Graph data replaces the Metal canvas. DOS takes precedence if a loaded
        // scene ever contains both DOS and band data.
        let hasBands = scene.bandStructure != nil
        bandGrapher.bandStructure = scene.bandStructure
        bandGrapher.highSymmetryIndices = scene.bandStructure.map { bs in
            bs.kPoints.indices.filter { !bs.kPoints[$0].label.isEmpty }
        } ?? []
        dosGrapher.densityOfStates = scene.densityOfStates
        bandSurfaceView.bandSurface = scene.bandSurface
        if let o = scene.bandSurfaceOrientation {
            bandSurfaceView.azimuthDegrees = o.azimuthDegrees
            bandSurfaceView.elevationDegrees = o.elevationDegrees
        } else {
            // A scene without a persisted orientation must not inherit the previous
            // document's angles: reset to the view defaults.
            bandSurfaceView.azimuthDegrees = 30
            bandSurfaceView.elevationDegrees = 24
        }
        // Electronic-structure section is available when any graph/surface is populated.
        // (Not a @Published scene field — set directly, not via state, to avoid
        // persisting view-only availability into the scene.)
        //
        // The picker comes first: setting the flag triggers a sync that rebuilds
        // the band surface from the picker's selection.
        refreshBandSurfaceBandUI()
        state.electronicStructureEnabled = hasBands || scene.densityOfStates != nil || scene.bandSurface != nil
        updateElectronicStructureGraphs()
        updatePowderXRD()
        // A 2D scalar grid: the color-plane is now drawn as a textured quad in the
        // Metal scene by the renderer (gated on scene.showColorPlane). No separate
        // canvas swap needed.
        updateContentVisibility()
        // A freshly installed scene owns a new atom set: drop the cached H-bond
        // fingerprint and re-derive the pairs for it (a no-op when disabled).
        hbondGeometryDidChange()
        // Initialise the animation controls WITHOUT triggering onChange (which
        // would otherwise try to reload frame 0 on top of this fresh load).
        let saved = state.onChange
        state.onChange = nil
        state.frameIndex = frameIndex
        state.frameCount = frameCount
        state.isPlaying = false
        state.onChange = saved
        stopPlayback()
        // A fresh scene may have a different source/frame count — invalidate the
        // cached thumbnails/metrics/alignment so the next refresh rebuilds for this document.
        lastAnimationDataKey = nil
        state.trajectoryTrailsAvailable = false
        alignedFrames = nil
        state.alignTrajectory = false
        refreshAnimationData()
        coordinationGeometryDidChange()
        refreshAtomTable()
        // The readout stays hidden until the user selects an atom.
        setNeedsRender()
        documentDidChange()
    }

    /// File > Revert To Saved: re-read the current source file (with the same
    /// forced format, if any) and reload it, exactly as Open does. No-op when no
    /// file is loaded.
    func revertToSource() {
        guard let url = sourceURL else { return }
        do {
            let scene = Scene(loaded: try Parser.load(url, as: forcedFormat))
            currentCellRepresentation = .input
            loadFile(scene, from: url, format: forcedFormat, frameIndex: 0)
        } catch {
            print("[mcrysden] revert failed: \(error)")
        }
    }

    /// Scene -> sidebar mirror for the Tier-1 appearance fields, the exact
    /// inverse of the `syncFromState` block that pushes them the other way.
    /// `SideBarState.syncFromScene` owns the pre-Tier-1 fields; these live here
    /// instead so the sidebar-state file stays untouched by this wiring.
    ///
    /// onChange is suspended for the duration (the same pattern the lattice and
    /// animation prefills use): every assignment below is a @Published didSet
    /// that would otherwise synchronously re-enter `syncFromState` and push the
    /// half-mirrored sidebar back into the scene we are reading from.
    static func mirrorTier1Appearance(_ scene: Scene, into state: SideBarState) {
        let saved = state.onChange
        state.onChange = nil
        defer { state.onChange = saved }
        state.lights = Array(scene.lights.prefix(maxSceneLights))
        state.hbondSettings = scene.hbondSettings
        state.molecularSurfaceSettings = scene.molecularSurfaceSettings
        state.atomColorScheme = scene.atomColorScheme
        state.elementOverrides = scene.elementOverrides
        state.repetitionMode = scene.repetitionMode
        state.cellRodsEnabled = scene.cellRodsEnabled
        state.cellRodFactor = scene.cellRodFactor
        state.unicolorBonds = scene.unicolorBonds
        state.unicolorBondHex = scene.unicolorBondHex
        state.tessellationFactor = scene.tessellationFactor
    }

    /// Instance form of the Tier-1 scene -> sidebar mirror, used by the scene
    /// installation paths (`installScene`, `reloadFrame`).
    func mirrorTier1AppearanceToState(from scene: Scene) {
        MainWindowController.mirrorTier1Appearance(scene, into: state)
    }

    /// Parse and load a structure file dropped onto the viewer (drag-and-drop).
    /// Mirrors the Open workflow: parse, load, non-fatal console error on failure.
    /// Parsing runs off the main thread so a large structure never blocks the drag
    /// session; a generation counter guards against out-of-order async completion.
    func loadDroppedFile(_ url: URL) {
        loadGeneration += 1
        let gen = loadGeneration
        let capturedURL = url
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                let scene = Scene(loaded: try Parser.load(capturedURL))
                Task { @MainActor in
                    guard let self, self.loadGeneration == gen else { return }
                    self.loadFile(scene, from: capturedURL, format: nil, frameIndex: 0)
                }
            } catch {
                print("[mcrysden] drop open failed: \(error)")
            }
        }
    }

    // MARK: - XCrySDen script (.tcl) save / load

    /// Mirror the live scene into the XCrySDen dialect's view-state projection.
    /// The mapping is a documented simplification (see XcryViewState): azimuth
    /// and elevation come from the camera-relative light direction, zoom from
    /// the camera distance (20 Å at zoom 1), background colors from whichever
    /// of the solid/gradient channels are active, cell/bonds from the display
    /// toggles, and atomScale from the atom scale.
    func currentXcrysdenViewState() -> XcrysdenViewState {
        XcrysdenViewState(
            azimuth: state.lighting.azimuth,
            elevation: state.lighting.elevation,
            zoom: camera.distance > 0 ? 20 / camera.distance : 1,
            backgroundTopHex: state.backgroundHex,
            backgroundBottomHex: state.backgroundBottomHex,
            showCell: state.showCellFrame,
            showBonds: state.showStructure,
            atomScale: state.atomScale)
    }

    /// Apply an XCrySDen-dialect view state to the side bar + camera. Exact
    /// inverse of `currentXcrysdenViewState()`. Assignments go through @Published
    /// state (whose onChange mirrors into the scene), so the camera distance is
    /// the only field set directly.
    func apply(_ view: XcrysdenViewState) {
        state.lighting.azimuth = view.azimuth
        state.lighting.elevation = view.elevation
        state.backgroundHex = view.backgroundTopHex
        state.backgroundBottomHex = view.backgroundBottomHex
        state.showCellFrame = view.showCell
        state.showStructure = view.showBonds
        state.atomScale = view.atomScale
        camera.distance = view.zoom > 0 ? 20 / view.zoom : 20
        scene.camera = camera
        setNeedsRender()
    }

    /// File > Save XCrySDen Script…: present a save panel and write the current
    /// view state as an XCrySDen-dialect .tcl script.
    @objc func saveXcrysdenScript(_ sender: Any?) {
        let panel = NSSavePanel()
        let base = scene.title.isEmpty ? "view" : scene.title
        panel.nameFieldStringValue = "\(base).tcl"
        panel.allowedContentTypes = [UTType(filenameExtension: "tcl") ?? .plainText]
        panel.canCreateDirectories = true
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            do {
                try XcrysdenScript.save(self.currentXcrysdenViewState())
                    .write(to: url, atomically: true, encoding: .utf8)
            } catch {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = "Script Save Failed"
                alert.informativeText = error.localizedDescription
                alert.addButton(withTitle: "OK")
                alert.beginSheetModal(for: self.window)
            }
        }
    }

    /// Open an XCrySDK-dialect .tcl view script and apply it. Skipped lines are
    /// reported to the console but never fail the open.
    func loadXcrydenScript(_ url: URL) {
        do {
            let text = try readCappedText(url, cap: 16 * 1024 * 1024)
            guard let (state, skipped) = XcrysdenScript.load(text, base: currentXcrysdenViewState()) else {
                throw ParseError.parse(path: url.path, line: 0, reason: "no mapped XCrySDen script commands")
            }
            apply(state)
            if !skipped.isEmpty {
                let max = 5
                let summary = skipped.prefix(max)
                    .map { "line \($0.line): \($0.text)" }
                    .joined(separator: "; ")
                let tail = skipped.count > max ? "; +\(skipped.count - max) more" : ""
                print("[mcrysden] xcrysden script: skipped \(skipped.count) unmapped line(s): \(summary)\(tail)")
            }
        } catch {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Script Load Failed"
            alert.informativeText = (error as? LocalizedError)?.errorDescription
                ?? error.localizedDescription
            alert.addButton(withTitle: "OK")
            alert.beginSheetModal(for: window)
        }
    }

    /// Present an open panel for choosing a background image. On OK, sets
    /// state.backgroundImagePath and state.backgroundType = .image so the
    /// normal onChange propagation applies it to the scene.
    func pickBackgroundImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsOtherFileTypes = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.beginSheetModal(for: window) { [weak self] result in
            guard let self, result == .OK, let url = panel.url else { return }
            self.state.backgroundImagePath = url.path
            self.state.backgroundType = .image
        }
    }

    /// Capture the live scene, camera, and current source URL and persist the
    /// view-state to `url` via StateStore. Wired to AppDelegate save actions.
    /// The band-surface plot's live rotation is snapshotted into the scene first
    /// so the saved state restores the exact interactive view (WYSIWYG).
    @MainActor
    internal func saveState(to url: URL) throws {
        var snapshot = scene
        snapshot.bandSurfaceOrientation = BandSurfaceOrientation(
            azimuthDegrees: bandSurfaceView.azimuthDegrees,
            elevationDegrees: bandSurfaceView.elevationDegrees)
        try StateStore.save(snapshot, camera: camera, sourceURL: sourceURL, to: url,
                            kPathSampling: state.kPathSampling,
                            cameraBookmarks: cameraBookmarks)
    }

    /// The loaded source is needed by file actions to protect it from overwrite.
    @MainActor
    internal var currentSourceURL: URL? { sourceURL }
}
