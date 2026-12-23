import XCTest
import simd
@testable import MolVisApp

/// The sidebar, the scene and everything derived from them stay in step.
final class SyncTests: XCTestCase {
    typealias Scene = MolVisApp.Scene

    // MARK: - Every control does something

    /// One control of the sidebar, written down separately from the app's own table.
    private struct Control {
        let name: String
        let setInSidebar: (SideBarState) -> Void
        let setInScene: (inout Scene) -> Void
        let isInSidebar: (SideBarState) -> Bool
        let isInScene: (Scene) -> Bool
    }

    private func control<Value: Equatable>(_ name: String, _ value: Value,
                                           _ sidebar: ReferenceWritableKeyPath<SideBarState, Value>,
                                           _ field: WritableKeyPath<Scene, Value>) -> Control {
        Control(name: name,
                setInSidebar: { $0[keyPath: sidebar] = value },
                setInScene: { $0[keyPath: field] = value },
                isInSidebar: { $0[keyPath: sidebar] == value },
                isInScene: { $0[keyPath: field] == value })
    }

    /// Every control with a value that differs from the default on both sides.
    private func directControls() -> [Control] {
        var rows: [Control] = []
        rows.append(control("displayMode", .spaceFill, \.displayMode, \.displayMode))
        rows.append(control("showStructure", false, \.showStructure, \.showStructure))
        rows.append(control("showCellFrame", false, \.showCellFrame, \.showCellFrame))
        rows.append(control("showAxes", false, \.showAxes, \.showAxes))
        rows.append(control("showLabels", true, \.showLabels, \.showLabels))
        rows.append(control("showBondDistances", true, \.showBondDistances, \.showBondDistances))
        rows.append(control("showScaleIndicator", true, \.showScaleIndicator, \.showScaleIndicator))
        rows.append(control("showBrillouinZone", true, \.showBrillouinZone, \.showBrillouinZone))
        rows.append(control("measurementMode", .distance, \.measurementMode, \.measurementMode))
        rows.append(control("atomScale", 0.61, \.atomScale, \.atomScale))
        rows.append(control("bondRadius", 0.17, \.bondRadius, \.bondRadius))
        rows.append(control("bondFactor", 1.2, \.bondFactor, \.bondFactor))
        rows.append(control("atomColorScheme", .coordination, \.atomColorScheme, \.atomColorScheme))
        rows.append(control("elementOverrides", [14: ElementOverride(colorHex: "#123456")],
                            \.elementOverrides, \.elementOverrides))
        rows.append(control("unicolorBonds", true, \.unicolorBonds, \.unicolorBonds))
        rows.append(control("unicolorBondHex", "#112233", \.unicolorBondHex, \.unicolorBondHex))
        rows.append(control("repetitionMode", .asymmetricUnit, \.repetitionMode, \.repetitionMode))
        rows.append(control("hbondSettings", HbondSettings(enabled: true), \.hbondSettings, \.hbondSettings))
        rows.append(control("molecularSurfaceSettings", MolecularSurfaceSettings(enabled: true),
                            \.molecularSurfaceSettings, \.molecularSurfaceSettings))
        rows.append(control("showForces", true, \.showForces, \.showForces))
        rows.append(control("forceScale", 12, \.forceScale, \.forceScale))
        rows.append(control("opacity", 0.4, \.opacity, \.opacity))
        rows.append(control("lineWidth", 2.5, \.lineWidth, \.lineWidth))
        rows.append(control("depthCueingStrength", 0.3, \.depthCueingStrength, \.depthCueingStrength))
        rows.append(control("aoStrength", 0.4, \.aoStrength, \.aoStrength))
        rows.append(control("aoQuality", 3, \.aoQuality, \.aoQuality))
        rows.append(control("shadowStrength", 0.5, \.shadowStrength, \.shadowStrength))
        rows.append(control("shadowQuality", 3, \.shadowQuality, \.shadowQuality))
        rows.append(control("msaaSampleCount", 4, \.msaaSampleCount, \.msaaSampleCount))
        rows.append(control("tessellationFactor", 2, \.tessellationFactor, \.tessellationFactor))
        rows.append(control("cellRodsEnabled", true, \.cellRodsEnabled, \.cellRodsEnabled))
        rows.append(control("cellRodFactor", 0.8, \.cellRodFactor, \.cellRodFactor))
        rows.append(control("lighting", Lighting(azimuth: 12), \.lighting, \.lighting))
        rows.append(control("lights", [SceneLightSource(azimuth: 5)], \.lights, \.lights))
        rows.append(control("backgroundType", .gradient_top, \.backgroundType, \.backgroundType))
        rows.append(control("backgroundHex", "#334455", \.backgroundHex, \.background))
        rows.append(control("backgroundBottomHex", "#556677", \.backgroundBottomHex, \.backgroundBottom))
        rows.append(control("backgroundImagePath", "/no/such.png", \.backgroundImagePath, \.backgroundImagePath))
        rows.append(control("anaglyphMode", .redCyan, \.anaglyphMode, \.anaglyphMode))
        rows.append(control("showIsoSurface", false, \.showIsoSurface, \.showIsoSurface))
        rows.append(control("isoLevel", 0.75, \.isoLevel, \.isoLevel))
        rows.append(control("isoSurfaces", [IsoSurfaceSpec(level: 0.2, colorHex: "#AABBCC", sign: 1, enabled: true)],
                            \.isoSurfaces, \.isoSurfaces))
        rows.append(control("clipPlane", ClipPlane(enabled: true, h: 1, k: 1, l: 0), \.clipPlane, \.clipPlane))
        rows.append(control("showFermiSurface", false, \.showFermiSurface, \.showFermiSurface))
        rows.append(control("showColorPlane", false, \.showColorPlane, \.showColorPlane))
        rows.append(control("colorPlaneColormap", .turbo, \.colorPlaneColormap, \.colorPlaneColormap))
        rows.append(control("colorPlaneContourEnabled", false,
                            \.colorPlaneContourEnabled, \.colorPlaneContourEnabled))
        rows.append(control("colorPlaneContourCount", 9, \.colorPlaneContourCount, \.colorPlaneContourCount))
        rows.append(control("volumeSlices", [VolumeSlice(h: 1)], \.volumeSlices, \.volumeSlices))
        rows.append(control("kPathPoints", [KPoint(SIMD3(0.5, 0, 0), "X")],
                            \.kPathPoints, \.kPathPoints))
        rows.append(control("kPathBreaks", [], \.kPathBreaks, \.kPathBreaks))
        rows.append(control("kPathProvenance", .userEdited, \.kPathProvenance, \.kPathProvenance))
        rows.append(control("kPathSignature", nil, \.kPathSignature, \.kPathSignature))
        return rows
    }

    /// Controls whose value is worked out, not copied.
    private func derivedControls() -> [Control] {
        let cut = Slab(planeA: Plane(h: 0, k: 0, l: 1, distance: 0.6), planeB: Plane(h: 0, k: 0, l: -1, distance: 0.6))
        return [
            Control(name: "supercell",
                    setInSidebar: { $0.n1 = 2; $0.n2 = 1; $0.n3 = 3 },
                    setInScene: { $0 = $0.widenSuperCell(SuperCell(n1: 2, n2: 1, n3: 3)) },
                    isInSidebar: { $0.n1 == 2 && $0.n2 == 1 && $0.n3 == 3 },
                    isInScene: {
                        // The slab below hides some of the atoms that the supercell adds.
                        let count = max($0.atoms.count, $0.preslabAtoms.count)
                        return $0.superCell == SuperCell(n1: 2, n2: 1, n3: 3) && count == 6 * $0.baseAtoms.count
                    }),
            Control(name: "slab",
                    setInSidebar: {
                        $0.slabA_h = 0; $0.slabA_k = 0; $0.slabA_l = 1; $0.slabA_dist = 0.6
                        $0.slabB_h = 0; $0.slabB_k = 0; $0.slabB_l = -1; $0.slabB_dist = 0.6
                        $0.slabEnabled = true
                    },
                    setInScene: { $0 = $0.applySlab(cut) },
                    isInSidebar: { $0.slabEnabled && $0.slabA_l == 1 && $0.slabB_l == -1 && $0.slabA_dist == 0.6 },
                    isInScene: { $0.slab == cut }),
            Control(name: "currentOrbital",
                    setInSidebar: { $0.currentOrbital = 1 },
                    setInScene: { $0.currentOrbital = 1 },
                    isInSidebar: { $0.currentOrbital == 1 },
                    isInScene: { $0.currentOrbital == 1 && $0.scalarField?.maxValue == 2 }),
        ]
    }

    /// Silicon with two orbitals, so that every section of the sidebar applies.
    private func richScene() throws -> Scene {
        let url = URL(fileURLWithPath: #file).deletingLastPathComponent().appendingPathComponent("Fixtures/si110.xsf")
        var scene = Scene(loaded: try Parser.load(url))
        let span: [SIMD3<Float>] = [SIMD3(5, 0, 0), SIMD3(0, 5, 0), SIMD3(0, 0, 5)]
        scene.multiOrbitalFields = [1, 2].map { peak in
            ScalarField(nx: 2, ny: 2, nz: 2, origin: .zero, vec: span,
                        values: [0, 0, 0, 0, 0, 0, 0, Float(peak)], minValue: 0, maxValue: Float(peak))
        }
        scene.scalarField = scene.multiOrbitalFields[0]
        return scene
    }

    func testEveryControlReachesTheSceneAndLoadingASceneSetsEveryControl() throws {
        let plain = try richScene()
        let controls = directControls() + derivedControls()

        // Sidebar to scene. These two are only ever set together with the points of the route.
        let changedWithTheRoute: Set<String> = ["kPathProvenance", "kPathSignature"]
        let controller = MainWindowController(scene: plain, showWindow: false)
        for control in controls where control.name != "kPathBreaks" {
            XCTAssertFalse(control.isInScene(controller.scene), "\(control.name) needs a value that is not the default")
            control.setInSidebar(controller.state)
            if changedWithTheRoute.contains(control.name) { controller.state.onChange?() }
            XCTAssertTrue(control.isInScene(controller.scene), "\(control.name) does nothing in the scene")
        }

        // Scene to sidebar, on a controller that already shows something else.
        var stored = plain
        for control in controls { control.setInScene(&stored) }
        let reopened = MainWindowController(scene: plain, showWindow: false)
        reopened.loadFile(stored)
        for control in controls {
            XCTAssertTrue(control.isInSidebar(reopened.state), "\(control.name) is not shown after loading")
            XCTAssertTrue(control.isInScene(reopened.scene), "\(control.name) is lost after loading")
        }
    }

    /// A new property that exists on both sides must get a row in the app's table and in this test.
    func testNoSharedPropertyIsForgotten() throws {
        func names(_ value: Any) -> Set<String> {
            Set(Mirror(reflecting: value).children.compactMap { child in
                child.label.map { $0.hasPrefix("_") ? String($0.dropFirst()) : $0 }
            })
        }
        let tested = Set(directControls().map(\.name))
        let table = Set(SceneMirror.all.map(\.name))
        XCTAssertEqual(tested.subtracting(table), ["bondFactor"], "the bond factor also searches the bonds again")
        XCTAssertEqual(table.subtracting(tested), [])

        let shared = names(SideBarState()).intersection(names(Scene()))
        XCTAssertGreaterThan(shared.count, 40, "reflection no longer finds the properties")
        // Only the scene decides these; `currentOrbital` is tested with the derived controls.
        let sceneOnly: Set<String> = ["isCrystal", "crystalSymmetry", "currentOrbital"]
        XCTAssertEqual(shared.subtracting(tested).subtracting(sceneOnly), [])
    }

    /// A refused supercell used to leave the numbers in the sidebar without a word.
    func testRefusedSupercellIsExplained() {
        var scene = Scene()
        scene.cell = Cell(a: SIMD3(3, 0, 0), b: SIMD3(0, 3, 0), c: SIMD3(0, 0, 3))
        scene.isCrystal = true
        scene.periodicDim = 3
        scene.atoms = [Atom(coord: .zero, atomicNumber: 14, label: "Si")]
        scene.baseAtoms = scene.atoms
        let controller = MainWindowController(scene: scene, showWindow: false)
        controller.state.n1 = 600_000
        XCTAssertEqual(controller.scene.atoms.count, 1)
        XCTAssertEqual(controller.state.n1, 1, "the sidebar shows the supercell that is in place")
        XCTAssertEqual(controller.shell.model.notices.map(\.text),
                       ["600000 × 1 × 1 cells would hold more than 500,000 atoms, the most that can be shown."])
    }

    /// Drawing waits for the display. If each change drew, one action could block the window for
    /// several refreshes.
    func testABurstOfChangesIsDrawnOnce() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [],
                              backing: .buffered, defer: true)
        let scheduler = RedrawScheduler()
        defer { scheduler.cancel() }
        var pictures = 0
        XCTAssertTrue(scheduler.isIdle)
        for _ in 0..<5 { scheduler.request(in: window) { pictures += 1 } }
        XCTAssertEqual(pictures, 0, "nothing is drawn before the display is ready")
        scheduler.displayDidRefresh()
        XCTAssertEqual(pictures, 1)
        XCTAssertFalse(scheduler.isIdle, "the next change may come at once")
        scheduler.displayDidRefresh()
        XCTAssertEqual(pictures, 1, "nothing changed")
        XCTAssertTrue(scheduler.isIdle)

        scheduler.request(in: window) { pictures += 1 }
        XCTAssertFalse(scheduler.isIdle)
        scheduler.cancel()
        scheduler.displayDidRefresh()
        XCTAssertEqual(pictures, 1, "a closed window draws nothing")
    }

    /// The window must not wait for the bonds of a large structure while the slider moves.
    func testBondsOfALargeStructureFollowTheSlider() {
        // A cube of atoms 2.4 Å apart. Silicon bonds up to 2.22 Å times the bond factor.
        let side = 18
        var scene = Scene()
        for index in 0..<side * side * side {
            let place = SIMD3<Float>(Float(index % side), Float(index / side % side), Float(index / side / side))
            scene.atoms.append(Atom(coord: place * 2.4, atomicNumber: 14, label: "Si"))
        }
        scene.baseAtoms = scene.atoms
        XCTAssertGreaterThan(scene.atoms.count, MainWindowController.atomsForImmediateBonds)
        let controller = MainWindowController(scene: scene, showWindow: false)
        controller.toggleSelection(7)
        controller.camera.distance = 123
        for factor in [Float(1.0), 1.1, 1.2] { controller.state.bondFactor = factor }
        XCTAssertEqual(controller.scene.bondFactor, Scene.defaultBondFactor, "the search is still running")

        func waitForBonds() {
            let end = Date(timeIntervalSinceNow: 20)
            while controller.live.bonds.isRunning, Date() < end {
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005))
            }
        }
        waitForBonds()
        XCTAssertEqual(controller.scene.bondFactor, 1.2, "the last position of the slider counts")
        XCTAssertEqual(controller.scene.bonds.count, 3 * side * side * (side - 1))
        XCTAssertEqual(controller.scene.baseBonds, controller.scene.bonds)
        XCTAssertEqual(controller.scene.selectedAtoms, [7])
        XCTAssertEqual(controller.camera.distance, 123)

        controller.state.bondFactor = 9
        XCTAssertEqual(controller.state.bondFactor, 1.5, "the largest factor that is accepted")
        waitForBonds()
        XCTAssertEqual(controller.scene.bondFactor, 1.5)
        XCTAssertFalse(controller.live.bonds.isRunning)
    }
}
