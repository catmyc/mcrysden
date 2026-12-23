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

/// A file that has been read.
struct LoadedDocument {
    var scene: Scene
    /// The structure file, read again for other frames. nil for a project, which holds everything.
    var sourceURL: URL?
    var format: ParseFormat?
    /// The state or project the user opened, if it was not the structure file itself.
    var savedURL: URL?
    var view = SavedView()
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
            let project = try ProjectStore.open(url)
            return LoadedDocument(scene: project.scene, savedURL: url, view: project.view ?? SavedView())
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
        return LoadedDocument(scene: try self.frame(frame, of: url, as: format, shownAs: shown),
                              sourceURL: url, format: format)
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
            document.view = try StateStore.load(into: &document.scene, from: state)
        }
        try resolveAnimationFrame(scene: &document.scene, from: url, format: options.format,
                                  loadedFrame: loadedFrame, fc: frameCount)
        // The window finds hydrogen bonds itself. An exported picture needs them here.
        if document.scene.hbondSettings.enabled {
            document.scene.hbondPairs = HbondAnalysis.detect(scene: document.scene)
        }
        // An imported route wins over the one in the state, so it comes after it.
        if let route = options.kPathImportURL {
            try applyKPathImport(to: &document.scene, from: route, kPathSampling: &document.view.kPathSampling)
        }
        if options.electronicFlags.isAny {
            try applyElectronicStructureFlags(scene: &document.scene, flags: options.electronicFlags,
                                              kPathSampling: document.view.kPathSampling)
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
            scene = try frame(scene.currentFrame, of: url, as: format, shownAs: scene)
        }
    }

    /// Reads a frame of `url` and shows it as `shown` is shown: with the same supercell, cut and bond
    /// factor, settings, k-path and orbital. The selection stays if its atoms exist in this frame.
    static func frame(_ index: Int, of url: URL, as format: ParseFormat?, shownAs shown: Scene) throws -> Scene {
        let recipe = FrameRecipe(superCell: shown.superCell, slab: shown.slab, bondFactor: shown.bondFactor,
                                 hbondSettings: shown.hbondSettings, includesSymmetry: true)
        var scene = recipe.build(try Parser.load(url, as: format, frameIndex: index), frame: index).scene
        scene.continueView(of: shown, orbital: shown.currentOrbital)
        if shown.selectedAtoms.allSatisfy(scene.atoms.indices.contains) {
            scene.selectedAtoms = shown.selectedAtoms
            scene.measureAgain()
        }
        return scene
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
