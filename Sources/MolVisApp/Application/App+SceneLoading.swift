import Foundation
import simd

/// The files that the app saves itself, by their extension.
enum SavedFormat: String {
    /// The view and its settings, with a reference to the structure file.
    case state = "mvis-state"
    /// The structure together with its settings.
    case project = "mvis"

    init?(_ url: URL) { self.init(rawValue: url.pathExtension.lowercased()) }
}

/// A file that has been read, with what a saved state restores besides the scene.
struct LoadedDocument {
    var scene: Scene
    /// The structure file, read again for other frames. nil for a project, which holds everything.
    var sourceURL: URL?
    var format: ParseFormat?
    /// The state or project the user opened, if it was not the structure file itself.
    var savedURL: URL?
    var camera: Camera?
    var cameraBookmarks = [CameraBookmark?](repeating: nil, count: CameraBookmark.slotCount)
    var kPathSampling = 20
}

/// The plots requested on the command line: `--bands`, `--dos` and `--band-surf`. The window
/// controller keeps them, because the derived data must survive a change of frame and a revert.
struct ElectronicStructureFlags: Equatable {
    var bandPlot = false
    var dosPlot = false
    var bandSurf = false

    var isAny: Bool { bandPlot || dosPlot || bandSurf }
}

/// Scene loading shared by the CLI and the GUI.
extension App {
    /// Apply the electronic-structure display flags to a freshly-loaded scene.
    /// --dos reconstructs the total DOS from a uniform band mesh (kept if a table
    /// DOS is already present); --bands interpolates a mesh along the scene's
    /// k-path route (default simple-cubic route when the scene has no route);
    /// --band-surf builds the 3D band-surface sheets near the Fermi level.
    static func applyElectronicStructureFlags(scene: inout Scene, flags: ElectronicStructureFlags,
                                              kPathSampling: Int) throws {
        guard let bs = scene.bandStructure else {
            if flags.bandPlot {
                throw CLIError.invalid("--bands: input contains no QE band data (no `bands (ev):` sections)")
            }
            if flags.dosPlot {
                if scene.densityOfStates != nil { return }   // direct DOS table input satisfies --dos
                throw CLIError.invalid("--dos: input contains no band energies (use a QE output with a k-mesh, or a DOS table file)")
            }
            if flags.bandSurf {
                // fs.x BXSF input carries per-band full-grid eigenvalues without
                // QE `bands (ev):` sections; slice the 2D slab grid directly.
                if let fs = scene.fermiSurface {
                    do {
                        scene.bandSurface = try BXSFBandSurface.build(from: fs, cell: scene.cell)
                    } catch {
                        throw CLIError.invalid("--band-surf: \(error)")
                    }
                    scene.showBandSurface = true
                    return
                }
                throw CLIError.invalid("--band-surf: input contains no QE band energies on a k-point mesh")
            }
            return
        }
        if flags.dosPlot {
            guard bs.isMesh else {
                throw CLIError.invalid("--dos: DOS reconstruction requires a uniform k-point mesh; this calculation is a band path")
            }
            if scene.densityOfStates == nil {
                scene.densityOfStates = try DOSCalculator.make(from: bs)
            }
        }
        if flags.bandPlot {
            if bs.isMesh {
                let route: KPath = scene.kPathPoints.isEmpty
                    ? KPath.defaultPath(lattice: .sc)
                    : KPath(points: scene.kPathPoints, pointsPerSegment: kPathSampling, breaks: scene.kPathBreaks)
                scene.bandStructure = try BandMeshInterpolator.interpolateAlongPath(
                    bands: bs, path: route, pointsPerSegment: kPathSampling)
            }
        }
        if flags.bandSurf {
            guard bs.isMesh else {
                // A QE irreducible wedge carries symmetry-multiplicity weights,
                // which the uniform-weight mesh test cannot classify. Point at
                // the canonical fixes instead of calling it a band path.
                let distinctWeights = Set(bs.kPoints.map(\.weight))
                if bs.kPoints.count > 2, distinctWeights.count > 1 {
                    throw CLIError.invalid(
                        "--band-surf: the k-points are symmetry-reduced (irreducible wedge with multiplicity weights). Rerun pw.x with verbosity='high' so the symmetry matrices are printed (mcrysden then expands the full grid), or use nosym/noinv, or postprocess with fs.x and pass the resulting .bxsf.")
                }
                throw CLIError.invalid("--band-surf: requires a uniform k-point mesh; this calculation is a band path")
            }
            do {
                // Prefer the metric-aware presentation region (the Gamma-X-M
                // quadrant of a square/rectangular BZ, or the full hexagonal
                // reciprocal cell, with high-symmetry corner labels) when the
                // mesh origin is exactly Gamma; shifted Monkhorst-Pack grids
                // keep the full reciprocal primitive cell from the active mesh
                // axes and its descriptive origin labels.
                let grid = try BandMeshInterpolator.meshGrid(from: bs)
                let active = (0..<3).filter { grid.dims[$0] > 1 }
                let gammaCentered = active.allSatisfy { abs(grid.nodes[$0][0]) < 1e-4 }
                let region: (region: [SIMD3<Float>], labels: [String])
                if gammaCentered, let cell = scene.cell,
                   let presentation = BandSurfaceRegion.presentationRegion(for: cell) {
                    region = presentation
                } else {
                    region = try BandSurfaceBuilder.meshRegion(from: bs)
                }
                scene.bandSurface = try BandSurfaceBuilder.build(
                    bands: bs, region: region.region,
                    regionLabels: region.labels,
                    options: BandSurfaceOptions())
            } catch {
                throw CLIError.invalid("--band-surf: \(error)")
            }
            scene.showBandSurface = true
        }
    }

    static func canOpen(_ url: URL) -> Bool {
        if url.hasDirectoryPath { return false }
        return SavedFormat(url) != nil || url.pathExtension.lowercased() == "tcl" || ParseFormat.from(url: url) != nil
    }

    /// Reads a file that the user opens in a window: a structure, or a state or project saved by
    /// this app.
    static func readDocument(_ url: URL, as format: ParseFormat? = nil) throws -> LoadedDocument {
        var options = LaunchOptions()
        switch SavedFormat(url) {
        case .project?:
            return LoadedDocument(scene: try ProjectStore.load(from: url), savedURL: url)
        case .state?:
            options.stateURL = url
            var document = try loadDocument(try structureFile(ofState: url), options: options)
            document.savedURL = url
            return document
        case nil:
            options.format = format
            return try loadDocument(url, options: options)
        }
    }

    /// A state names the structure file it belongs to. If that has moved, look next to the state.
    private static func structureFile(ofState state: URL) throws -> URL {
        let text = try readCappedText(state, cap: 64 * 1024 * 1024)
        let object = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
        guard let path = object?["source"] as? String, !path.isEmpty else {
            throw ParseError.io(path: state.path, reason: "it does not name a structure file")
        }
        let file = URL(fileURLWithPath: path)
        let neighbour = state.deletingLastPathComponent().appendingPathComponent(file.lastPathComponent)
        let found = [file, neighbour].first { FileManager.default.fileExists(atPath: $0.path) }
        guard let found else {
            throw ParseError.io(path: state.path, reason: "its structure file \(path) was not found")
        }
        return found
    }

    /// Reads `url` again after it has changed, and keeps the settings and the frame of `shown`.
    /// If that was the last frame, the new last one is shown, so that new steps appear.
    static func readAgain(_ url: URL, as format: ParseFormat?, keeping shown: Scene,
                          frameCount shownCount: Int) throws -> LoadedDocument {
        let lastFrame = max(0, Parser.frameCount(url, as: format) - 1)
        let wasLast = shown.currentFrame >= shownCount - 1
        let frame = wasLast ? lastFrame : min(max(0, shown.currentFrame), lastFrame)
        var scene = Scene(loaded: try Parser.load(url, as: format, frameIndex: frame))
        keepSettings(of: shown, in: &scene)
        scene.currentFrame = frame
        // The atoms may have moved, so measure again.
        if scene.measurementResult != nil {
            scene.measurementResult = Scene.computeMeasurement(
                mode: scene.measurementMode, atoms: scene.atoms, selected: scene.selectedAtoms,
                cell: scene.cell, periodicDim: scene.periodicDim)
        }
        return LoadedDocument(scene: scene, sourceURL: url, format: format)
    }

    /// Reads `url` as the command line asks: frame, companion state, k-path and plots.
    static func loadDocument(_ url: URL, options: LaunchOptions = LaunchOptions()) throws -> LoadedDocument {
        if let state = options.stateURL, sameFile(url, state) {
            throw CLIError.invalid("input and state alias the same file: \(url.path)")
        }
        let frameCount = Parser.frameCount(url, as: options.format)
        if options.frame >= 0, options.frame >= frameCount {
            throw CLIError.invalid("--frame \(options.frame) is out of range for \(url.lastPathComponent)")
        }
        // Without --frame the parser shows the first frame. Record what is shown, so that the
        // frame slider and the geometry agree.
        let loadedFrame = max(0, options.frame)
        var scene = Scene(loaded: try Parser.load(url, as: options.format, frameIndex: options.frame))
        scene.currentFrame = loadedFrame
        var document = LoadedDocument(scene: scene, sourceURL: url, format: options.format)
        if let state = options.stateURL {
            document.kPathSampling = try StateStore.load(into: &document.scene, camera: &document.camera,
                                                         cameraBookmarks: &document.cameraBookmarks, from: state)
        }
        try resolveAnimationFrame(scene: &document.scene, from: url, format: options.format,
                                  loadedFrame: loadedFrame, fc: frameCount)
        // An imported route wins over the one in the state, so it comes after it.
        if let route = options.kPathImportURL {
            try applyKPathImport(to: &document.scene, from: route, kPathSampling: &document.kPathSampling)
        }
        if options.electronicFlags.isAny {
            try applyElectronicStructureFlags(scene: &document.scene, flags: options.electronicFlags,
                                              kPathSampling: document.kPathSampling)
        }
        for message in document.scene.messages { Console.error("\(url.lastPathComponent): \(message)") }
        return document
    }

    /// Resolve which animation frame a scene (just loaded, and optionally state-restored)
    /// should display. A saved `currentFrame` is clamped into `0..<fc` (and warned on); if
    /// it differs from the frame we initially loaded, that cycle is re-parsed and the
    /// appearance/structural settings restored from state are carried over.
    static func resolveAnimationFrame(scene: inout Scene, from url: URL, format: ParseFormat?,
                                      loadedFrame: Int, fc: Int) throws {
        if fc == 0 {
            // Non-animated file: a malformed saved state or --frame N must never leave a
            // stale nonzero/negative index in the scene (it would desync the scrubber).
            if scene.currentFrame != 0 {
                Console.error("warning: saved frame \(scene.currentFrame) on a non-animated file; reset to 0")
                scene.currentFrame = 0
            }
        } else if scene.currentFrame < 0 || scene.currentFrame >= fc {
            // Animated file: clamp a saved index into the valid range.
            let clamped = min(max(0, scene.currentFrame), fc - 1)
            Console.error("warning: saved frame \(scene.currentFrame) out of range (0..<\(fc)); clamped to \(clamped)")
            scene.currentFrame = clamped
        }
        // Honor a saved frame that differs from what we loaded (a saved 0 overrides --frame N).
        if scene.currentFrame != loadedFrame, scene.currentFrame < fc {
            let restored = scene
            scene = Scene(loaded: try Parser.load(url, as: format, frameIndex: scene.currentFrame))
            keepSettings(of: restored, in: &scene)
            scene.currentFrame = restored.currentFrame
        }
    }

    /// Gives a freshly read scene the settings, the route and the selection of `restored`.
    private static func keepSettings(of restored: Scene, in scene: inout Scene) {
        if restored.superCell.total > 1 { scene = scene.widenSuperCell(restored.superCell) }
        if let sl = restored.slab { scene = scene.applySlab(sl) }
        // Carry over every appearance/display/quality setting the user can
        // control in the sidebar (kept while only geometry changes). This
        // replaces the per-field list that previously dropped showBondDistances,
        // isoSurfaces, clipPlane, colorPlane*, volumeSlices, msaa, opacity,
        // lineWidth, depth/shadow/AO strength and quality, hbond/molecular-
        // surface settings, color scheme, element overrides, repetition mode,
        // cell rods, unicolor bonds, tessellation and anaglyph mode.
        scene.adoptAppearance(from: restored)
        // measurementMode is not an appearance field; carry it explicitly.
        scene.measurementMode = restored.measurementMode
        // The freshly parsed frame may carry a scalar field whose value range differs
        // from the frame we carried the level over (e.g. animated XSF). Clamp the
        // carried level into the new field's range so it stays meaningful; when the
        // level already fits, its value passes through unchanged. With a no-field
        // frame the level is inert (the renderer gates on scalarField), so leave it
        // untouched. Mirrors the reloadFrame clamp in MainWindowController.
        if let field = scene.scalarField {
            scene.isoLevel = min(field.maxValue, max(field.minValue, scene.isoLevel))
        }
        // A rebuilt frame may have a different input reciprocal basis even
        // when its standardized symmetry signature is unchanged (for example
        // a physically rotated cell). Generated paths stay with the freshly
        // parsed frame; user paths are carried with their breaks/provenance
        // and safely remapped through Cartesian reciprocal space when possible.
        scene.transferKPathAcrossGeometryChange(from: restored)
        // A selection/measurement is only portable when EVERY saved index still
        // points at a real atom in the REBUILT frame (a different animation frame —
        // or a supercell/slab it predates — may shrink the atom count). Carry a
        // valid selection intact (preserving the saved picks and the locked
        // measurement); clear the lock and the selection if ANY saved index is
        // out of range for the new atom set. This mirrors the supercell/slab guards
        // in Scene+Init, which already cleared selectedAtoms when they rebuild.
        let atomCount = scene.atoms.count
        var savedIndices = restored.selectedAtoms
        if let r = restored.measurementResult { savedIndices.append(contentsOf: r.atomIndices) }
        if savedIndices.allSatisfy({ $0 >= 0 && $0 < atomCount }) {
            scene.selectedAtoms = restored.selectedAtoms
            scene.measurementResult = restored.measurementResult
        } else {
            scene.selectedAtoms = []
            scene.measurementResult = nil
        }
        // Do NOT restore scalarField/fermiSurface from the initial scene: the freshly
        // parsed frame carries its own volumetric data; keep the new frame's fields.
    }

    /// Apply a --kpath import to a freshly-loaded scene. The imported route is marked
    /// user-edited (signature cleared) so it is never auto-regenerated. The flag wins
    /// over any route restored from a companion state file because this runs AFTER the
    /// state is applied.
    static func applyKPathImport(to scene: inout Scene, from url: URL, kPathSampling: inout Int) throws {
        guard scene.cell != nil else { throw CLIError.invalid("--kpath \(url.path) requires a crystal structure") }
        let imported = try KPathImport.importKPath(from: url)
        scene.kPathPoints = imported.path.points
        scene.kPathBreaks = imported.path.breaks
        scene.kPathProvenance = .userEdited
        scene.kPathSignature = nil
        // Only VASP carries an explicit sampling density; QE/Wannier90/KPF
        // synthesize the default of 20, so importing them must not clobber a
        // sampling preference restored from state or set by the user.
        if imported.format == .vasp {
            kPathSampling = min(200, max(2, imported.path.pointsPerSegment))
        }
    }
}
