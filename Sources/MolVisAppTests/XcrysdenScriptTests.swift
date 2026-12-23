import simd
import XCTest
@testable import MolVisApp

final class XcrysdenScriptTests: XCTestCase {
    private typealias Scene = MolVisApp.Scene

    private let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")

    private func script(_ text: String, folder: URL? = nil, environment: [String: String] = [:]) throws -> XcrysdenScript {
        try XcrysdenScript(text, path: "test.tcl", folder: folder ?? fixtures, environment: environment)
    }

    private func run(_ text: String, on scene: Scene? = nil, environment: [String: String] = [:]) throws -> Scene {
        try script(text, environment: environment).run(on: scene.map { LoadedDocument(scene: $0) }) { _, _ in }.scene
    }

    private func crystal() throws -> Scene { Scene(loaded: try Parser.load(fixtures.appendingPathComponent("crystal_ZnS.r1"))) }

    private func assertEqual(_ found: SIMD3<Float>, _ expected: SIMD3<Float>, _ message: String = "", line: UInt = #line) {
        XCTAssertLessThan(simd_distance(found, expected), 1e-4, "\(message): \(found) is not \(expected)", line: line)
    }

    /// Where the viewer sees a direction of the structure: x to the right, y up, z towards the viewer.
    private func seen(_ direction: SIMD3<Float>, _ scene: Scene) -> SIMD3<Float> { scene.camera.rotation.inverse.act(direction) }

    func testCommands() throws {
        let scene = try run("""
        #!/usr/bin/env xcrysden --script
        # A comment { with a brace
        scripting::open --crystal_inp $env(EXAMPLES)/crystal_ZnS.r1   ;   scripting::lighting On
        set myParam(BACKGROUND) {1.00 0.5 0}
        scripting::load_myParam
        ::scripting::displayMode3D SpaceFill
        scripting::display off \\
            crystal-cells
        scripting::display on coordinate-system
        scripting::display as crystal-cells rods
        scripting::display as cell-unit asym
        scripting::buildCrystal 2 1 1
        wait 100
        """, environment: ["EXAMPLES": fixtures.path])
        XCTAssertEqual(scene.displayMode, .spaceFill)
        XCTAssertEqual(scene.background, "#FF8000")
        XCTAssertFalse(scene.showCellFrame)
        XCTAssertTrue(scene.showAxes)
        XCTAssertTrue(scene.cellRodsEnabled)
        XCTAssertEqual(scene.repetitionMode, .asymmetricUnit)
        XCTAssertEqual(scene.superCell, SuperCell(n1: 2, n2: 1, n3: 1))
        assertEqual(seen(SIMD3(1, 0, 0), scene), SIMD3(1, 0, 0), "XCrySDen starts with x to the right")
        XCTAssertEqual(try run("scripting::lighting Off", on: scene).displayMode, .line2D)
    }

    func testFields() throws {
        let both = try run("scripting::scalarField3D::configure -isosurface 1 -isolevel 0.02 -plusminus 1", on: crystal())
        XCTAssertEqual(both.isoLevel, 0.02)
        XCTAssertEqual(both.isoSurfaces, [])
        let one = try run("scripting::scalarField3D::configure -isolevel -0.05 \\\n -colorplane 1\nexit\nnonsense", on: both)
        XCTAssertEqual(one.isoSurfaces.map(\.level), [0.05])
        XCTAssertEqual(one.isoSurfaces.map(\.sign), [-1])
        XCTAssertTrue(one.notices.last?.contains("-colorplane (line 1)") == true, "\(one.notices)")
        let plane = try run("scripting::scalarField2D::configure -colorplane 1 -isoline 1 -2Dnisoline 11", on: crystal())
        XCTAssertTrue(plane.showColorPlane && plane.colorPlaneContourEnabled)
        XCTAssertEqual(plane.colorPlaneContourCount, 11)
    }

    /// The directions follow XCrySDen's xc_rotate, where x alone turns against x in a pair.
    func testRotationAndZoom() throws {
        let scene = try crystal()
        var start = scene
        start.camera.rotation = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
        let up = SIMD3<Float>(0, 1, 0), right = SIMD3<Float>(1, 0, 0)
        assertEqual(seen(up, try run("scripting::rotate x 90", on: start)), SIMD3(0, 0, -1), "x")
        assertEqual(seen(right, try run("scripting::rotate y 45 2", on: start)), SIMD3(0, 0, -1), "y")
        assertEqual(seen(right, try run("scripting::rotate z 90", on: start)), SIMD3(0, 1, 0), "z")
        assertEqual(seen(up, try run("scripting::rotate xy 90 90", on: start)), SIMD3(1, 0, 0), "xy")
        let closer = try run("scripting::zoom 10% 2\nscripting::zoom 0.5", on: start)
        XCTAssertEqual(start.camera.distance / closer.camera.distance, 1.1 * 1.1 * 1.5, accuracy: 1e-4)
    }

    func testRefusedScripts() throws {
        let refused: [(text: String, line: Int)] = [
            ("scripting::lighting On\nfor {set i 0} {$i < 3} {incr i} {\n  scripting::rotate x 1\n}", 2),
            ("set file a.xsf\nscripting::open --xsf $file", 1),
            ("\nscripting::zoom [expr 1 + 1]", 2),
            ("exec rm -rf folder", 1),
            ("scripting::rotate x NaN", 1),
            ("scripting::rotate x 1 1000000000", 1),
            ("scripting::zoom -1", 1),
            ("scripting::displayWindow resize 0 100", 1),
            ("scripting::open --xsf $env(MISSING)/a.xsf", 1),
            ("scripting::printToFile picture.exe", 1),
            ("scripting::displayMode3D {Ball", 1)
        ]
        for (text, line) in refused {
            XCTAssertThrowsError(try script(text), text) { error in
                guard case ParseError.parse(_, let found, _) = error else { return XCTFail("\(error)") }
                XCTAssertEqual(found, line, text)
            }
        }
        XCTAssertThrowsError(try run("scripting::zoom 1"), "nothing is open")
        // What only XCrySDen has is left out, and the user is told.
        let scene = try run("scripting::atomicLabels::font\nscripting::display on wigner-seitz\nscripting::lighting On", on: crystal())
        XCTAssertTrue(scene.notices.last?.contains("scripting::atomicLabels::font (line 1)") == true, "\(scene.notices)")
    }

    func testSavedScriptsRestoreTheView() throws {
        var scene = try crystal()
        scene.displayMode = .wireFrame
        scene.background = "#336699"
        scene.showLabels = true
        let file = fixtures.appendingPathComponent("a folder/$x [1].xsf")
        for rotation in [simd_quatf(angle: 2, axis: simd_normalize(SIMD3(1, -2, 3))), simd_quatf(angle: .pi / 2, axis: SIMD3(0, 1, 0)),
                         simd_quatf(angle: -.pi / 2, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: 0.7, axis: SIMD3(1, 0, 0))] {
            scene.camera = scene.defaultCamera()
            scene.camera.rotation = rotation
            scene.camera.distance *= 0.6
            let text = XcrysdenScript.text(for: scene, camera: scene.camera, file: file, format: .xsf)
            guard case .open(file, .xsf)? = try script(text).steps.first else { return XCTFail(text) }

            var other = try crystal()
            other.camera = other.defaultCamera()
            other.camera.rotation = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
            let settings = text.split(separator: "\n").filter { !$0.hasPrefix("scripting::open") }.joined(separator: "\n")
            let restored = try run(settings, on: other)
            for axis in [SIMD3<Float>(1, 0, 0), SIMD3(0, 1, 0)] {
                XCTAssertLessThan(simd_distance(seen(axis, restored), seen(axis, scene)), 1e-3, text)
            }
            XCTAssertEqual(restored.camera.distance, scene.camera.distance, accuracy: 0.01)
            XCTAssertEqual(restored.displayMode, .wireFrame)
            XCTAssertEqual(restored.background, "#336699")
            XCTAssertTrue(restored.showLabels)
            XCTAssertEqual(restored.notices, scene.notices)
        }
    }

    /// Versions up to 1.2.18 wrote these.
    func testOldFiles() throws {
        let scene = try run("""
        set azimuth 200
        set elevation 30
        set zoom 2
        set background top #102030
        set display cell 0
        set atom_scale 0.5
        """, on: crystal())
        XCTAssertEqual(scene.lighting.azimuth, 200)
        XCTAssertEqual(scene.lighting.elevation, 30)
        XCTAssertEqual(scene.camera.distance, 10)
        XCTAssertEqual(scene.background, "#102030")
        XCTAssertFalse(scene.showCellFrame)
        XCTAssertEqual(scene.atomScale, 0.5)
    }

    @MainActor
    func testCommandLine() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("mcrysden-script-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("picture.tcl")
        try """
        scripting::open --crystal_inp "\(fixtures.path)/crystal_ZnS.r1"
        scripting::displayWindow resize 120 90
        scripting::printToFile zns.png
        """.write(to: url, atomically: true, encoding: .utf8)
        try ScriptSession(folder: folder).run(url)
        let picture = try XCTUnwrap(NSImage(contentsOf: folder.appendingPathComponent("zns.png"))?.representations.first)
        XCTAssertEqual([picture.pixelsWide, picture.pixelsHigh], [120, 90])
    }
}
