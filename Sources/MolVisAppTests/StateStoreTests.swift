import Foundation
import simd
import XCTest
@testable import MolVisApp

/// Saved views (.mvis-state) and projects (.mvis).
final class StateStoreTests: XCTestCase {
    typealias Scene = MolVisApp.Scene

    private let source = URL(fileURLWithPath: #file).deletingLastPathComponent().appendingPathComponent("Fixtures/si110.xsf")
    private var folder = URL(fileURLWithPath: "/")

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("state-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: - Scenes

    /// The scene as it comes from the structure file, with two orbitals.
    private func freshScene() throws -> Scene {
        var scene = Scene(loaded: try Parser.load(source))
        let axes = [SIMD3<Float>(1, 0, 0), SIMD3<Float>(0, 1, 0), SIMD3<Float>(0, 0, 1)]
        scene.multiOrbitalFields = [(-1, 1), (4, 6)].map { low, high in
            ScalarField(nx: 2, ny: 2, nz: 2, origin: .zero, vec: axes, values: [low, high, low, high, low, high, low, high],
                        minValue: low, maxValue: high)
        }
        scene.scalarField = scene.multiOrbitalFields[0]
        return scene
    }

    /// The same scene after the user has changed every setting.
    private func changedScene() throws -> Scene {
        var scene = try freshScene().withBondFactor(1.2).widenSuperCell(SuperCell(n1: 2, n2: 1, n3: 3))
        scene = scene.applySlab(Slab(planeA: Plane(h: 0, k: 0, l: 1, distance: 0.5), planeB: Plane(h: 0, k: 0, l: 1, distance: 2.5)))
        scene.displayMode = .polyhedral
        (scene.showStructure, scene.showCellFrame, scene.showAxes, scene.showLabels) = (false, false, false, true)
        (scene.showBondDistances, scene.showScaleIndicator, scene.showBrillouinZone) = (true, true, true)
        (scene.atomScale, scene.bondRadius) = (0.7, 0.21)
        scene.atomColorScheme = .coordination
        scene.elementOverrides = [14: ElementOverride(colorHex: "#FF0000", covalentRadius: 0.5, vdwRadius: 1.5,
                                                      labelOverride: "X", fontScale: 1.2)]
        (scene.unicolorBonds, scene.unicolorBondHex) = (true, "#00FF00")
        scene.repetitionMode = .asymmetricUnit
        scene.hbondSettings = HbondSettings(enabled: true, maxDistance: 3.25, minAngleDegrees: 140, colorHex: "#010203")
        scene.molecularSurfaceSettings = MolecularSurfaceSettings(enabled: true, probeRadius: 2, opacity: 0.4, colorHex: "#040506")
        (scene.showForces, scene.forceScale) = (true, 33)
        (scene.opacity, scene.lineWidth, scene.depthCueingStrength) = (0.42, 3.5, 0.75)
        (scene.aoStrength, scene.aoQuality, scene.shadowStrength, scene.shadowQuality) = (0.6, 3, 0.55, 1)
        (scene.msaaSampleCount, scene.tessellationFactor) = (2, 24)
        (scene.cellRodsEnabled, scene.cellRodFactor) = (true, 0.8)
        scene.lighting = Lighting(ambient: 0.123, diffuse: 0.456, specular: 0.789, shininess: 64, azimuth: 123, elevation: -23)
        scene.lights = [SceneLightSource(enabled: false, azimuth: 10, elevation: 20, intensity: 0.5, colorHex: "#070809")]
        (scene.backgroundType, scene.background, scene.backgroundBottom) = (.gradient_top, "#112233", "#445566")
        (scene.backgroundImagePath, scene.anaglyphMode) = ("/no/such.png", .greenMagenta)
        (scene.currentOrbital, scene.scalarField) = (1, scene.multiOrbitalFields[1])
        (scene.showIsoSurface, scene.isoLevel) = (false, 5.5)
        scene.isoSurfaces = [IsoSurfaceSpec(level: -4.5, colorHex: "#0A0B0C", sign: -1, enabled: true),
                             IsoSurfaceSpec(level: 5, colorHex: "#0D0E0F", sign: 1, enabled: false)]
        scene.clipPlane = ClipPlane(enabled: true, h: 1, k: -1, l: 2, distance: 0.25, applyToStructure: false)
        scene.volumeSlices = [VolumeSlice(enabled: false, h: 1, k: 2, l: 0, distance: 0.75)]
        (scene.showColorPlane, scene.colorPlaneColormap) = (false, .turbo)
        (scene.colorPlaneContourEnabled, scene.colorPlaneContourCount) = (false, 9)
        (scene.showFermiSurface, scene.showBandSurface) = (false, false)
        scene.bandSurfaceOrientation = BandSurfaceOrientation(azimuthDegrees: 123.5, elevationDegrees: -31)
        scene.currentFrame = 7
        scene.kPathPoints = [KPoint(.zero, "Γ"), KPoint(SIMD3(0.5, 0, 0), "X"), KPoint(SIMD3(0.5, 0.5, 0), "M")]
        (scene.kPathBreaks, scene.kPathProvenance, scene.kPathSignature) = ([1], .userEdited, nil)
        (scene.measurementMode, scene.selectedAtoms) = (.distance, [1, 3])
        scene.measureAgain()
        return scene
    }

    private func changedView() -> SavedView {
        var camera = Camera(center: SIMD3(1, 2, 3), distance: 15, rotation: simd_quatf(angle: 0.5, axis: SIMD3(0, 1, 0)))
        camera.perspective = true
        var analysis = AnalysisSettings(coordinationEnabled: true, coordinationRadiusScale: 1.25, showCoordinationColors: true,
                                        energyWindowEnabled: true, energyWindowMin: -3, energyWindowMax: 4, fermiShift: 0.5)
        (analysis.xrdWavelengthIndex, analysis.xrdMaxTwoTheta, analysis.xrdFWHM) = (1, 90, 0.25)
        (analysis.xrdShowLabels, analysis.xrdUseElectronDensity) = (false, true)
        (analysis.regionShape, analysis.regionCenter) = (.sphere, SIMD3(1, 2, 3))
        (analysis.regionHalfExtents, analysis.regionRadius) = (SIMD3(4, 5, 6), 7)
        (analysis.playbackSpeed, analysis.loopPlayback) = (2, true)
        (analysis.showTrajectoryTrails, analysis.alignTrajectory) = (true, true)
        return SavedView(camera: camera, cameraBookmarks: [CameraBookmark(name: "First", camera: Camera(distance: 5)), nil, nil],
                         kPathSampling: 42, analysis: analysis)
    }

    // MARK: - Comparison

    /// Every stored property as text. A property that is added to the scene is compared as well, so
    /// this test fails until it is saved.
    private func properties(_ value: Any) -> [String: String] {
        Dictionary(uniqueKeysWithValues: Mirror(reflecting: value).children.compactMap { child in
            child.label.map { ($0, "\(child.value)") }
        })
    }

    private func assertSame(_ value: Any, as expected: Any, differentFrom defaults: Any, except data: Set<String> = [],
                            line: UInt = #line) {
        let (found, expected, defaults) = (properties(value), properties(expected), properties(defaults))
        for name in expected.keys.sorted() where !data.contains(name) {
            XCTAssertEqual(found[name], expected[name], "\(name) is not restored", line: line)
            XCTAssertNotEqual(expected[name], defaults[name], "\(name) is not tested", line: line)
        }
    }

    // MARK: - Tests

    func testStateRestoresEverySetting() throws {
        let (saved, view, url) = (try changedScene(), changedView(), folder.appendingPathComponent("a.mvis-state"))
        try StateStore.save(saved, view: view, sourceURL: source, to: url)
        var loaded = try freshScene()
        let loadedView = try StateStore.load(into: &loaded, from: url)

        // The structure and its data come from the structure file, which gives the bonds, too.
        let data: Set<String> = ["cell", "title", "isCrystal", "periodicDim", "baseAtoms", "multiOrbitalFields", "fermiSurface",
                                 "bandStructure", "densityOfStates", "grid2D", "forceSet", "bandSurface", "_crystalSymmetry",
                                 "hbondPairs", "bondProblem", "notices", "camera"]
        assertSame(loaded, as: saved, differentFrom: try freshScene(), except: data)
        assertSame(loadedView, as: view, differentFrom: SavedView())
        assertSame(try XCTUnwrap(loadedView.analysis), as: try XCTUnwrap(view.analysis), differentFrom: AnalysisSettings())
        XCTAssertEqual(loaded.selectedAtoms.count, 2)
        XCTAssertGreaterThan(loaded.bonds.count, 0)

        // A state with nothing but its version changes nothing.
        try Data(#"{"version": 1}"#.utf8).write(to: url)
        var untouched = try freshScene()
        _ = try StateStore.load(into: &untouched, from: url)
        XCTAssertEqual(properties(untouched), properties(try freshScene()))
    }

    func testProjectRestoresTheWholeScene() throws {
        var saved = try changedScene()
        saved.atoms[0].coord.x += 0.25   // an edit, which a state cannot hold
        saved.hbondPairs = [HbondPair(donor: 0, hydrogen: 1, acceptor: 2)]
        let url = folder.appendingPathComponent("a.mvis")
        try ProjectStore.save(saved, view: changedView(), to: url)
        let project = try ProjectStore.open(url)
        XCTAssertEqual(properties(project.scene), properties(saved))
        XCTAssertEqual(properties(try XCTUnwrap(project.view)), properties(changedView()))
        XCTAssertEqual(project.scene.crystalSymmetry?.symmetry?.spaceGroupNumber, 227, "the space group is worked out again")

        // The reason why the group is not known stays known.
        saved.crystalSymmetry = CrystalSymmetryAnalyzer.analyze(cell: saved.cell, atoms: saved.baseAtoms, isCrystal: true,
                                                                periodicDim: 3, inputCompleteness: .asymmetricUnit)
        try ProjectStore.save(saved, to: url)
        XCTAssertEqual(try ProjectStore.load(from: url).crystalSymmetry?.unavailableReason, .incompleteInput(.asymmetricUnit))

        saved.isoLevel = .nan
        XCTAssertThrowsError(try ProjectStore.save(saved, to: url)) { XCTAssertTrue("\($0)".contains("scene.isoLevel is nan"), "\($0)") }

        // Parts that do not fit together would stop the program later.
        let atoms = #"{"coord": [0, 0, 0], "atomicNumber": 6, "label": "C"}"#
        let grid = #"{"nx": 9, "ny": 9, "nz": 9, "origin": [0,0,0], "vec": [[1,0,0],[0,1,0],[0,0,1]], "values": [1], "minValue": 0, "maxValue": 1}"#
        let bad = [(#""bonds": [{"i": 0, "j": 7}]"#, "a bond belongs to an atom"), (#""superCell": {"n1": 0, "n2": 1, "n3": 1}"#, "supercell"),
                   (#""periodicDim": 9"#, "periodicDim"), (#""scalarField": \#(grid)"#, "a grid does not have"),
                   (#""kPathBreaks": [3]"#, "k-path"), (#""msaaSampleCount": 3"#, "msaaSampleCount must be 1, 2, 4 or 8, not 3")]
        for (part, reason) in bad {
            // "showBondDistances" and others are wrapped values, which always are in a project.
            let scene = #"{"atoms": [\#(atoms)], "showBondDistances": false, "showScaleIndicator": false, \#(part)}"#
            try Data(#"{"version": 1, "scene": \#(scene)}"#.utf8).write(to: url)
            XCTAssertThrowsError(try ProjectStore.load(from: url), part) { XCTAssertTrue("\($0)".contains(reason), "\($0)") }
        }
    }

    /// The saved frame is another one than the file starts with, so its geometry is read after the state.
    func testStateRestoresTheFrameWithItsSettings() throws {
        let (file, url) = (folder.appendingPathComponent("run.axsf"), folder.appendingPathComponent("a.mvis-state"))
        let steps = [0.8, 0.9, 1.0].enumerated().map { "PRIMCOORD \($0 + 1)\n3 1\n8 0 0 0\n1 0 0 \($1)\n1 0 \($1) 0\n" }
        try ("ANIMSTEPS 3\nCRYSTAL\nPRIMVEC\n5 0 0\n0 5 0\n0 0 5\n" + steps.joined()).write(to: file, atomically: true, encoding: .utf8)
        var saved = try App.frame(2, of: file, as: nil, shownAs: Scene())
        saved = saved.withBondFactor(0.8).widenSuperCell(SuperCell(n1: 2, n2: 1, n3: 1))
        (saved.hbondSettings.enabled, saved.measurementMode, saved.selectedAtoms) = (true, .distance, [0, 1])
        try StateStore.save(saved, view: SavedView(), sourceURL: file, to: url)

        let loaded = try App.readDocument(url).scene
        XCTAssertEqual(loaded.currentFrame, 2)
        XCTAssertEqual(loaded.superCell.n1, 2)
        XCTAssertEqual(loaded.bondFactor, 0.8)
        XCTAssertEqual(loaded.bonds.count, saved.bonds.count)
        XCTAssertEqual(loaded.measurementResult?.value ?? 0, 1, accuracy: 1e-5, "measured in the frame that is shown")
    }

    /// The keys that version 1.2.18 wrote.
    func testStateOfAnOlderVersionStillOpens() throws {
        let url = folder.appendingPathComponent("old.mvis-state")
        try Data("""
        {"version": 1, "source": "/tmp/a.xsf", "displayMode": "spaceFill", "supercell": [2, 2, 1],
         "slab": {"planeA": {"h": 0, "k": 0, "l": 1, "distance": 0}, "planeB": {"h": 0, "k": 0, "l": 1, "distance": 1}},
         "background": "#112233", "backgroundBottom": "#000000", "backgroundType": "solid", "anaglyphMode": 0,
         "showCellFrame": false, "showAxes": true, "isoLevel": 0.5, "isoSurfaces": [], "volumeSlices": [],
         "opacity": 0.5, "atomScale": 0.34999999403953552, "bondRadius": 0.1, "msaaSampleCount": 1, "currentFrame": 0,
         "lighting": {"ambient": 0.2, "diffuse": 0.65, "specular": 0, "shininess": 16, "azimuth": 225, "elevation": 45},
         "kPathSampling": 30, "kPathPoints": [{"frac": [0, 0, 0], "label": "G"}, {"frac": [0.5, 0, 0], "label": "X"}],
         "kPathBreaks": [], "cameraBookmarks": [null, null, null], "elementOverrides": {},
         "camera": {"center": [1, 2, 3], "distance": 12, "rotation": {"x": 0, "y": 0, "z": 0, "w": 1}, "perspective": false}}
        """.utf8).write(to: url)
        var scene = try freshScene()
        let view = try StateStore.load(into: &scene, from: url)
        XCTAssertEqual(scene.displayMode, .spaceFill)
        XCTAssertEqual([scene.superCell.n1, scene.superCell.n2, scene.superCell.n3], [2, 2, 1])
        XCTAssertNotNil(scene.slab)
        XCTAssertEqual([scene.opacity, scene.atomScale, scene.lighting.ambient, scene.isoLevel], [0.5, 0.35, 0.2, 0.5])
        XCTAssertEqual(scene.bondFactor, 1.05, "older versions had only this factor")
        XCTAssertEqual(scene.kPathPoints.map(\.label), ["G", "X"])
        XCTAssertEqual(scene.kPathProvenance, .userEdited, "a route that the app did not make must not get lost")
        XCTAssertEqual([view.camera?.distance, Float(view.kPathSampling)], [12, 30])
        XCTAssertNil(view.analysis)
    }

    func testWrongValuesAreLimitedOrRefused() throws {
        let url = folder.appendingPathComponent("a.mvis-state")
        func load(_ content: String) throws -> Scene {
            try Data("{\(content)}".utf8).write(to: url)
            var scene = try freshScene()
            _ = try StateStore.load(into: &scene, from: url)
            return scene
        }
        XCTAssertEqual(try load(#""atomScale": 7, "tessellationFactor": 1000000, "cellRodFactor": -3"#).atomScale, 1)
        XCTAssertEqual(try load(#""tessellationFactor": 1000000"#).tessellationFactor, 64)
        XCTAssertEqual(try load(#""supercell": [2, -1, 1]"#).superCell, SuperCell(n1: 2, n2: 1, n3: 1))
        XCTAssertEqual(try load(#""selectedAtoms": [0, 99999]"#).selectedAtoms, [])
        XCTAssertEqual(try load(#""displayMode": "hologram", "newKey": {"a": 1}"#).displayMode, .ballStick)
        XCTAssertEqual(try load(#""lights": [{"elevation": 900}]"#).lights, [SceneLightSource(elevation: 90)])
        XCTAssertEqual(try load(#""isoLevel": 9, "currentOrbital": 5"#).isoLevel, 6)

        let refused = [
            (#""atomScale": "big""#, "atomScale must be a number"), (#""atomScale": 1e999"#, "it is not a"),
            (#""showAxes": 5"#, "showAxes must be true or false"), (#""supercell": [1, 2]"#, "supercell must be three whole numbers"),
            (#""msaaSampleCount": 3"#, "msaaSampleCount must be 1, 2, 4 or 8, not 3"), (#""version": 2"#, "newer version"),
            (#""hbondSettings": {"maxDistance": "far"}"#, "hbondSettings is not valid: maxDistance"),
            (#""camera": {"center": [0, 0, 0], "distance": -1, "rotation": {"x": 0, "y": 0, "z": 0, "w": 1}, "perspective": false}"#,
             "camera distance must be finite and positive"),
            (#""kPathPoints": [{"frac": [0, 0], "label": "G"}]"#, "kPathPoints is not valid"),
            (#""kPathPoints": [], "kPathBreaks": [0]"#, "kPathBreaks"), (#""bandSurfaceOrientation": 3"#, "must be an object"),
            (#""version": "#, "it is not a JSON file"),
        ]
        for (content, reason) in refused {
            XCTAssertThrowsError(try load(content), content) { error in
                XCTAssertTrue("\(error)".contains(reason), "\(error)")
                XCTAssertTrue("\(error)".hasPrefix(url.path), "\(error)")
            }
        }

        // Foundation would end the program at a number that JSON cannot express.
        var scene = try freshScene()
        scene.isoLevel = .infinity
        XCTAssertThrowsError(try StateStore.save(scene, view: SavedView(), sourceURL: nil, to: url)) {
            XCTAssertTrue("\($0)".contains("isoLevel is not a number"), "\($0)")
        }
    }

    @MainActor
    func testWindowRestoresViewAndAnalysis() throws {
        XCTAssertEqual(AnalysisSettings(SideBarState()), AnalysisSettings(), "the defaults are the same in both places")
        var view = changedView()
        // These two need an animation, and the window turns them off without one.
        view.analysis?.showTrajectoryTrails = false
        view.analysis?.alignTrajectory = false
        let controller = MainWindowController(scene: Scene(), showWindow: false)
        controller.show(try App.loadDocument(source))
        view.analysis?.install(in: controller.state)
        controller.state.kPathSampling = 42
        controller.camera = try XCTUnwrap(view.camera)
        controller.state.setCameraBookmarkName(at: 1, to: "  Side  ")
        XCTAssertTrue(controller.saveCameraBookmark(at: 1))
        XCTAssertFalse(controller.saveCameraBookmark(at: -1))
        let (state, project) = (folder.appendingPathComponent("a.mvis-state"), folder.appendingPathComponent("a.mvis"))
        try controller.saveState(to: state)
        controller.save(.project, to: project)

        for url in [state, project] {
            let other = MainWindowController(scene: Scene(), showWindow: false)
            other.show(try App.readDocument(url))
            XCTAssertEqual(AnalysisSettings(other.state), view.analysis, url.pathExtension)
            XCTAssertEqual(other.state.kPathSampling, 42)
            XCTAssertEqual(properties(other.camera), properties(controller.camera))
            XCTAssertFalse(other.state.orthographic)
            XCTAssertEqual(other.cameraBookmarks[1]?.name, "Side")

            other.camera.distance = 4
            XCTAssertTrue(other.recallCameraBookmark(at: 1))
            XCTAssertEqual(other.camera.distance, 15)
            other.clearCameraBookmark(at: 1)
            XCTAssertFalse(other.recallCameraBookmark(at: 1), "an empty place has nothing to show")
        }
    }

    /// A file without a saved rotation shows its band surface from the standard side, not from that
    /// of the file before.
    @MainActor
    func testSceneInstallResetsOrientationWhenAbsent() throws {
        let plain = Scene(loaded: try Parser.load(source))
        var turned = plain
        turned.bandSurfaceOrientation = BandSurfaceOrientation(azimuthDegrees: 77, elevationDegrees: -12)
        let controller = MainWindowController(scene: turned, showWindow: false)
        XCTAssertEqual([controller.bandSurfaceView.azimuthDegrees, controller.bandSurfaceView.elevationDegrees], [77, -12])
        controller.loadFile(plain, from: nil, format: nil, frameIndex: 0)
        XCTAssertEqual([controller.bandSurfaceView.azimuthDegrees, controller.bandSurfaceView.elevationDegrees], [30, 24])
    }
}
