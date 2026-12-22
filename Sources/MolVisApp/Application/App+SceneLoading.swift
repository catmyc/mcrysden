import AppKit
import SwiftUI
import UniformTypeIdentifiers
import simd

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

    /// Parse a structure at the CLI frame, apply a companion state (which widens
    /// the supercell, applies the slab, and may encode a saved animation frame),
    /// then — if the state restored a saved frame — re-parse THAT frame and
    /// re-apply the structural transforms. Without this, the saved currentFrame
    /// would be metadata-only and the saved frame's geometry would never show.
    static func loadScene(
        from url: URL,
        format: ParseFormat?,
        cliFrame: Int,
        stateURL: URL?,
        kPathImportURL: URL? = nil,
        kPathSampling: inout Int,
        electronicFlags: ElectronicStructureFlags = ElectronicStructureFlags()
    ) throws -> (scene: Scene, camera: Camera?, cameraBookmarks: [CameraBookmark?]) {
        if let stateURL, sameFile(url, stateURL) {
            throw CLIError.invalid("input and state alias the same file: \(url.path)")
        }
        let fc = Parser.frameCount(url, as: format)
        if cliFrame >= 0, fc == 0 || cliFrame >= fc {
            throw CLIError.invalid("--frame \(cliFrame) is out of range for \(url.lastPathComponent)")
        }
        // The frame the initial load actually shows: cliFrame is -1 (default open) or an
        // explicit --frame N (>= 0). Record it on the scene so the GUI scrubber and the
        // displayed geometry agree -- without this the scene always reports frame 0 no
        // matter which cycle is shown.
        let loadedFrame = cliFrame < 0 ? 0 : cliFrame
        var scene = Scene(loaded: try Parser.load(url, as: format, frameIndex: cliFrame))
        scene.currentFrame = loadedFrame
        var camera: Camera? = nil
        var cameraBookmarks = Array<CameraBookmark?>(
            repeating: nil,
            count: CameraBookmark.slotCount
        )
        if let stateURL {
            kPathSampling = try StateStore.load(
                into: &scene,
                camera: &camera,
                cameraBookmarks: &cameraBookmarks,
                from: stateURL
            )
        }
        // Resolve the displayed frame (clamp a saved frame + reparse it) via the shared
        // helper so the GUI path and the frame-state tests run IDENTICAL logic.
        try resolveAnimationFrame(scene: &scene, from: url, format: format,
                                  loadedFrame: loadedFrame, fc: fc)
        // A --kpath import wins over any route restored from a companion state file,
        // so apply it last (after the state's route has been carried onto the scene).
        if let kPathImportURL {
            try applyKPathImport(to: &scene, from: kPathImportURL, kPathSampling: &kPathSampling)
        }
        if electronicFlags.bandPlot || electronicFlags.dosPlot || electronicFlags.bandSurf {
            try applyElectronicStructureFlags(scene: &scene, flags: electronicFlags, kPathSampling: kPathSampling)
        }
        return (scene, camera, cameraBookmarks)
    }

    /// Resolve which animation frame a scene (just loaded, and optionally state-restored)
    /// should display. A saved `currentFrame` is clamped into `0..<fc` (and warned on); if
    /// it differs from the frame we initially loaded, that cycle is re-parsed and the
    /// appearance/structural settings restored from state are carried over. INTERNAL so
    /// the frame-state tests exercise the EXACT production logic instead of a mirror.
    static func resolveAnimationFrame(scene: inout Scene, from url: URL, format: ParseFormat?,
                                      loadedFrame: Int, fc: Int) throws {
        if fc == 0 {
            // Non-animated file: a malformed saved state or --frame N must never leave a
            // stale nonzero/negative index in the scene (it would desync the scrubber).
            if scene.currentFrame != 0 {
                print("[mcrysden] warning: saved frame \(scene.currentFrame) on a non-animated file; reset to 0")
                scene.currentFrame = 0
            }
        } else if scene.currentFrame < 0 || scene.currentFrame >= fc {
            // Animated file: clamp a saved index into the valid range.
            let clamped = min(max(0, scene.currentFrame), fc - 1)
            print("[mcrysden] warning: saved frame \(scene.currentFrame) out of range (0..<\(fc)); clamped to \(clamped)")
            scene.currentFrame = clamped
        }
        // Honor a saved frame that differs from what we loaded (a saved 0 overrides --frame N).
        if scene.currentFrame != loadedFrame, scene.currentFrame < fc {
            let restored = scene
            scene = Scene(loaded: try Parser.load(url, as: format, frameIndex: scene.currentFrame))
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
            scene.currentFrame = restored.currentFrame
            // Do NOT restore scalarField/fermiSurface from the initial scene: the freshly
            // parsed frame carries its own volumetric data; keep the new frame's fields.
        }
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

    /// Resolve which file to open at launch. An explicit CLI input always wins;
    /// with no CLI input, fall back to the stored lastOpenedURL (implicit reopen).
    /// The `isReopen` flag lets the caller treat an implicit reopen failure as
    /// non-fatal (clear the key, open an empty viewer) rather than exiting.
    static func resolveLaunchURL(options: LaunchOptions) -> (url: URL?, isReopen: Bool) {
        if let explicit = options.inputURL {
            return (explicit, false)
        }
        guard let path = UserDefaults.standard.string(forKey: lastOpenedURLKey),
              !path.isEmpty else {
            return (nil, false)
        }
        return (URL(fileURLWithPath: path), true)
    }
}
