import AppKit
import simd
import XCTest
@testable import MolVisApp

/// Framing, first direction and moves of the camera.
final class CameraTests: XCTestCase {
    private let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")

    private func load(_ name: String) throws -> MolVisApp.Scene {
        Scene(loaded: try Parser.load(fixtures.appendingPathComponent(name)))
    }

    private func controller(_ name: String) throws -> MainWindowController {
        let controller = MainWindowController(scene: try load(name), showWindow: false)
        controller.canvas.frame = NSRect(x: 0, y: 0, width: 800, height: 500)
        return controller
    }

    /// Across and up the picture from -1 to 1, and its depth from 0 to 1.
    private func place(of point: SIMD3<Float>, in camera: Camera, aspect: Float) -> SIMD3<Float> {
        let clip = camera.projectionMatrix(aspect: aspect) * (camera.viewMatrix() * SIMD4<Float>(point, 1))
        return SIMD3<Float>(clip.x, clip.y, clip.z) / clip.w
    }

    private func point(of position: SIMD3<Float>, in canvas: MetalView) throws -> NSPoint {
        let camera = try XCTUnwrap(canvas.world).renderCamera()
        let place = self.place(of: position, in: camera, aspect: Float(canvas.bounds.width / canvas.bounds.height))
        return NSPoint(x: CGFloat(place.x + 1) / 2 * canvas.bounds.width,
                       y: CGFloat(place.y + 1) / 2 * canvas.bounds.height)
    }

    private func key(_ characters: String, code: UInt16 = 0, _ modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                                       windowNumber: 0, context: nil, characters: characters,
                                       charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
    }

    private func mouse(_ kind: NSEvent.EventType, at point: NSPoint, in canvas: MetalView,
                       _ modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(with: kind, location: canvas.convert(point, to: nil), modifierFlags: modifiers,
                                         timestamp: 0, windowNumber: canvas.window?.windowNumber ?? 0, context: nil,
                                         eventNumber: 1, clickCount: 1, pressure: 1))
    }

    private let rightArrow = String(UnicodeScalar(NSRightArrowFunctionKey)!)

    // MARK: - Framing

    func testStructuresFitIntoEveryPictureFromEveryDirection() throws {
        let long = try load("nacl.cif").widenSuperCell(SuperCell(n1: 60, n2: 2, n3: 1))
        let scenes = [try load("crystal_calcite.r1"), try load("crystal_Pt322.r1"), try load("crystal_chabazite.r1"), long]
        for scene in scenes {
            let points = scene.displayedAtoms().map(\.position) + (scene.cellBox?.corners ?? [])
            XCTAssertFalse(points.isEmpty)
            for perspective in [false, true] {
                var camera = scene.defaultCamera(perspective: perspective)
                var largest: Float = 0
                for _ in 0..<8 {
                    for aspect in [Float(0.4), 1, 2.5] {
                        let places = points.map { place(of: $0, in: camera, aspect: aspect) }
                        XCTAssertTrue(places.allSatisfy { $0.z > 0 && $0.z < 1 }, "nothing is cut off in depth")
                        let across = places.map { abs($0.x) }.max() ?? 0
                        let up = places.map { abs($0.y) }.max() ?? 0
                        XCTAssertLessThan(max(across, up), 1, "nothing is cut off at the sides")
                        largest = max(largest, aspect < 1 ? across : up)
                    }
                    camera.turn(right: 0.7, up: 0.5)
                }
                XCTAssertGreaterThan(largest, 0.7, "the structure uses the room there is")
            }
        }

        // Of a grid, only the part inside an isosurface that is really drawn needs room.
        var orbital = try load("N2O.cube")
        orbital.showIsoSurface = false
        let molecule = orbital.defaultCamera().distance
        orbital.showIsoSurface = true
        orbital.isoLevel = 0.05
        XCTAssertGreaterThan(orbital.defaultCamera().distance, molecule)
        orbital.isoSurfaces = [IsoSurfaceSpec(level: 1e6, colorHex: "#ffffff", sign: 1, enabled: true)]
        XCTAssertEqual(orbital.defaultCamera().distance, molecule, "no value reaches this level")
        orbital.molecularSurfaceSettings.enabled = true
        XCTAssertGreaterThan(orbital.defaultCamera().distance, molecule + 1)
        orbital.displayMode = .ballStick2D
        XCTAssertEqual(orbital.defaultCamera().distance, molecule, "the flat styles do not draw it")

        // One atom does not fill the picture, and a hidden structure still gives the scale.
        var atom = Scene()
        atom.atoms = [Atom(coord: SIMD3<Float>(5, 0, 0), atomicNumber: 1, label: "H")]
        XCTAssertEqual(atom.defaultCamera().center, SIMD3<Float>(5, 0, 0))
        XCTAssertGreaterThan(atom.defaultCamera().halfShorterSide, 2)
        XCTAssertTrue(Scene().defaultCamera().distance > 0)
    }

    func testFirstViewShowsTheShape() throws {
        for name in ["h2o.xyz", "N2O.cube", "mol-urea2D.xsf"] {
            let scene = try load(name)
            let view = scene.defaultCamera().viewMatrix()
            let seen = scene.atoms.map { (view * SIMD4<Float>($0.coord, 1)).xyz }
            func extent(_ axis: Int) -> Float {
                (seen.map { $0[axis] }.max() ?? 0) - (seen.map { $0[axis] }.min() ?? 0)
            }
            XCTAssertLessThan(extent(2), 0.2, "\(name): its plane faces the viewer")
            XCTAssertGreaterThan(extent(0), 1, "\(name): its longest direction goes across")
            XCTAssertGreaterThanOrEqual(extent(0), extent(1), name)
        }

        // XCrySDen's view down the z axis stays where it shows the molecule.
        var flat = Scene()
        flat.atoms = [SIMD3<Float>(0, 0, 0), SIMD3<Float>(0, 1, 0), SIMD3<Float>(1, 0, 0.1)].map {
            Atom(coord: $0, atomicNumber: 1, label: "H")
        }
        XCTAssertEqual(flat.defaultCamera().rotation, simd_quatf(ix: 0, iy: 0, iz: 0, r: 1))

        // A crystal is seen a little from the side, with x still to the right and y still up.
        let crystal = try load("nacl.cif").defaultCamera().rotation
        XCTAssertGreaterThan(crystal.act(SIMD3<Float>(1, 0, 0)).x, 0.8)
        XCTAssertGreaterThan(crystal.act(SIMD3<Float>(0, 1, 0)).y, 0.8)
        XCTAssertLessThan(crystal.act(SIMD3<Float>(0, 0, 1)).z, 0.95)
        // The layers of MoS2 are stacked along z, and lie on top of one another in the picture.
        let layers = try load("mos2.struct").defaultCamera().rotation
        XCTAssertGreaterThan(layers.act(SIMD3<Float>(0, 1, 0)).z, 0.8)
    }

    /// The renderer used to get the camera before its projection was set.
    func testNewFramingKeepsTheProjection() throws {
        let controller = try self.controller("nacl.cif")
        let renderer = try XCTUnwrap(controller.renderer, "needs Metal")
        controller.state.orthographic = false
        controller.camera.turn(right: 1, up: 1)
        controller.resetView()
        XCTAssertTrue(renderer.currentCamera.perspective, "the next picture is drawn in perspective")
        XCTAssertEqual(renderer.currentCamera.distance, controller.scene.defaultCamera(perspective: true).distance)
        XCTAssertEqual(renderer.currentCamera.rotation, controller.scene.defaultCamera().rotation)

        // Switching the projection or the style keeps the size and the direction.
        controller.camera.turn(right: 0.3, up: 0.1)
        let before = controller.camera
        controller.state.orthographic = true
        XCTAssertEqual(controller.camera.halfShorterSide, before.halfShorterSide, accuracy: 1e-3)
        controller.state.orthographic = false
        controller.state.displayMode = .ballStick2D
        XCTAssertFalse(controller.renderCamera().perspective, "the flat styles have no perspective")
        XCTAssertEqual(controller.renderCamera().halfShorterSide, before.halfShorterSide, accuracy: 1e-3)
        XCTAssertEqual(controller.renderCamera().rotation, before.rotation)
        XCTAssertTrue(controller.state.standardCrystalViewAvailable)
        XCTAssertTrue(controller.alignToStandardCrystalView(.view010))
    }

    func testStandardViewsLookAlongTheLattice() throws {
        XCTAssertEqual(StandardCrystalView.allCases.map(\.label), ["[100]", "[010]", "[001]", "[110]", "[111]"])
        let cell = Cell(a: SIMD3<Float>(4, 0, 0), b: SIMD3<Float>(1, 5, 0), c: SIMD3<Float>(0.5, 0.8, 6))
        for view in StandardCrystalView.allCases {
            var camera = Camera()
            try camera.align(to: view, cell: cell)
            let indices = view.indices
            let inPlane = cell.a * Float(indices.x) + cell.b * Float(indices.y)
            let direction = simd_normalize(inPlane + cell.c * Float(indices.z))
            XCTAssertEqual(simd_distance(camera.rotation.act(SIMD3<Float>(0, 0, 1)), direction), 0, accuracy: 1e-4, view.label)
            // c is up; when the view goes along c, b is.
            let up = camera.rotation.act(SIMD3<Float>(0, 1, 0))
            XCTAssertGreaterThan(simd_dot(up, view == .view001 ? cell.b : cell.c), 0, view.label)
        }
    }

    // MARK: - Moving

    func testZoomFollowsThePointerAndKnowsItsLimits() throws {
        let controller = try self.controller("crystal_calcite.r1")
        let canvas = controller.canvas
        for perspective in [false, true] {
            controller.state.orthographic = !perspective
            controller.resetView()
            let whole = controller.camera.halfShorterSide
            // A position at the depth of the center, to the top right of it.
            let aside = controller.camera.rotation.act(SIMD3<Float>(3, 2, 0))
            let position = controller.camera.center + aside
            let point = try self.point(of: position, in: canvas)
            canvas.zoom(by: 1.7, at: point)
            XCTAssertEqual(controller.camera.halfShorterSide, whole / 1.7, accuracy: 1e-3)
            let after = try self.point(of: position, in: canvas)
            XCTAssertEqual(after.x, point.x, accuracy: 0.1)
            XCTAssertEqual(after.y, point.y, accuracy: 0.1)

            for _ in 0..<60 { canvas.zoom(by: 2) }
            XCTAssertEqual(controller.camera.halfShorterSide, 0.5, accuracy: 0.1, "one atom")
            for _ in 0..<60 { canvas.zoom(by: 0.5) }
            XCTAssertEqual(controller.camera.halfShorterSide / whole, 10, accuracy: 0.1)
        }
        // Wheel and trackpad go the same way, and damaged events do nothing.
        XCTAssertEqual(MetalView.zoomFactor(scrolling: 1, isPrecise: false), 1.075, accuracy: 1e-5)
        XCTAssertGreaterThan(MetalView.zoomFactor(scrolling: 10, isPrecise: true), 1)
        XCTAssertLessThan(MetalView.zoomFactor(pinching: -0.1), 1)
        for bad in [Float.nan, .infinity] {
            XCTAssertEqual(MetalView.zoomFactor(scrolling: bad, isPrecise: true), 1)
            XCTAssertEqual(MetalView.zoomFactor(pinching: bad), 1)
        }
    }

    func testClicksAndKeys() throws {
        let controller = try self.controller("nacl.cif")
        let canvas = controller.canvas
        controller.camera.turn(right: 0.2, up: 0.1)
        let turned = controller.camera.rotation

        // A copy on the far border of the cell stands for its atom.
        let copy = try XCTUnwrap(controller.scene.displayedAtoms().last { $0.image != .zero })
        controller.camera.center = copy.position
        // Up close the atom lies in front of the center, so it must not be behind the eye.
        canvas.zoom(by: 8)
        let point = try self.point(of: copy.position, in: canvas)
        XCTAssertNotNil(canvas.atom(at: point))
        canvas.zoom(by: 1.0 / 8)
        controller.fitStructure()
        XCTAssertEqual(controller.camera.rotation, turned, "only the reset turns the structure back")
        XCTAssertEqual(controller.camera.center, controller.scene.defaultCamera().center)

        // A click selects. A double click keeps the selection and brings the atom to the middle.
        let shown = try XCTUnwrap(controller.scene.displayedAtoms().compactMap { atom -> (NSPoint, DisplayedAtom)? in
            guard let place = try? self.point(of: atom.position, in: canvas), let hit = canvas.atom(at: place) else { return nil }
            return (place, hit)
        }.first)
        canvas.click(at: shown.0, count: 1)
        XCTAssertEqual(controller.scene.selectedAtoms, [shown.1.atom])
        canvas.click(at: shown.0, count: 1)
        canvas.click(at: shown.0, count: 2)
        XCTAssertEqual(controller.scene.selectedAtoms, [shown.1.atom])
        XCTAssertEqual(controller.camera.center, shown.1.position)
        canvas.click(at: NSPoint(x: 2, y: 2), count: 2)
        XCTAssertEqual(controller.camera.center, controller.scene.defaultCamera().center)

        // Arrow keys turn a structure, but in an animation they go through the frames.
        controller.window.keyDown(with: try key(rightArrow, code: 124))
        XCTAssertNotEqual(controller.camera.rotation, turned)
        let distance = controller.camera.distance
        controller.window.keyDown(with: try key("+"))
        XCTAssertLessThan(controller.camera.distance, distance)
        XCTAssertFalse(canvas.navigate(with: try key("+", .command)), "belongs to the menu")
        XCTAssertFalse(canvas.navigate(with: try key("x")))
    }

    func testDraggingTurnsAndMovesTheStructure() throws {
        let controller = try self.controller("nacl.cif")
        let canvas = controller.canvas
        let start = NSPoint(x: 300, y: 200)

        /// Presses a button on the view that the window finds under the pointer, and moves in two steps.
        func drag(by step: SIMD2<Double>, _ keys: NSEvent.ModifierFlags = [], right: Bool = false) throws {
            let events = try [0, 0.4, 1].map { share in
                try mouse(.leftMouseDragged, at: NSPoint(x: start.x + step.x * share, y: start.y + step.y * share),
                          in: canvas, keys)
            }
            let view = try XCTUnwrap(controller.window.contentView?.hitTest(events[0].locationInWindow))
            right ? view.rightMouseDown(with: events[0]) : view.mouseDown(with: events[0])
            for event in events[1...] { right ? view.rightMouseDragged(with: event) : view.mouseDragged(with: event) }
            right ? view.rightMouseUp(with: events[2]) : view.mouseUp(with: events[2])
        }

        // Half the shorter side of the view is a quarter turn. What is in front follows the pointer.
        for (step, seen) in [(SIMD2(250.0, 0), SIMD3<Float>(1, 0, 0)), (SIMD2(0, 250.0), SIMD3<Float>(0, 1, 0))] {
            controller.camera.rotation = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
            try drag(by: step)
            let front = controller.camera.rotation.inverse.act(SIMD3<Float>(0, 0, 1))
            XCTAssertEqual(simd_distance(front, seen), 0, accuracy: 1e-3, "\(step)")
        }

        // A moved structure stays under the pointer and keeps its direction.
        let rotation = controller.camera.rotation
        for perspective in [false, true] {
            controller.state.orthographic = !perspective
            for (keys, right) in [(NSEvent.ModifierFlags.option, false), (.shift, false), ([], true)] {
                let place = controller.camera.center
                let before = try point(of: place, in: canvas)
                try drag(by: SIMD2(120, -60), keys, right: right)
                let after = try point(of: place, in: canvas)
                XCTAssertEqual(after.x - before.x, 120, accuracy: 0.1)
                XCTAssertEqual(after.y - before.y, -60, accuracy: 0.1)
            }
        }
        XCTAssertEqual(controller.camera.rotation, rotation)

        // With a slab, the right button moves its plane.
        controller.state.slabEnabled = true
        let (center, plane) = (controller.camera.center, controller.state.slabA_dist)
        try drag(by: SIMD2(0, 20), right: true)
        XCTAssertGreaterThan(controller.state.slabA_dist, plane)
        XCTAssertEqual(controller.camera.center, center)
    }

    func testAClickThatActivatesTheWindowSelectsNothing() throws {
        let controller = try self.controller("nacl.cif")
        let canvas = controller.canvas
        let shown = try XCTUnwrap(controller.scene.displayedAtoms().last)
        controller.camera.center = shown.position
        let point = try self.point(of: shown.position, in: canvas)
        let atom = try XCTUnwrap(canvas.atom(at: point)).atom
        func click() throws {
            canvas.mouseDown(with: try mouse(.leftMouseDown, at: point, in: canvas))
            canvas.mouseUp(with: try mouse(.leftMouseUp, at: point, in: canvas))
        }
        // AppKit asks this first if the window is not in front.
        XCTAssertTrue(canvas.acceptsFirstMouse(for: try mouse(.leftMouseDown, at: point, in: canvas)))
        try click()
        XCTAssertEqual(controller.scene.selectedAtoms, [])
        try click()
        XCTAssertEqual(controller.scene.selectedAtoms, [atom])
    }

    // MARK: - Files

    func testSavedCameraOpensUnchanged() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mvis-state")
        defer { try? FileManager.default.removeItem(at: file) }
        let saved = try controller("nacl.cif")
        saved.show(try App.readDocument(fixtures.appendingPathComponent("nacl.cif")))
        for perspective in [false, true] {
            // Off the middle, much closer than a new view, and tilted.
            let tilted = simd_quatf(angle: 0.7, axis: simd_normalize(SIMD3<Float>(1, 2, 3)))
            saved.state.orthographic = !perspective
            saved.camera = Camera(center: SIMD3<Float>(1, 2, 3), distance: 1.5, rotation: tilted, perspective: perspective)
            try saved.saveState(to: file)

            let opened = try controller("h2o.xyz")
            opened.show(try App.readDocument(file))
            let camera = try XCTUnwrap(opened.renderer, "needs Metal").currentCamera
            XCTAssertEqual(camera.center, saved.camera.center)
            XCTAssertEqual(camera.distance, saved.camera.distance)
            XCTAssertEqual(camera.perspective, perspective)
            XCTAssertEqual(simd_distance(camera.rotation.vector, tilted.vector), 0, accuracy: 1e-5)
            // A wide view shows as much of the scene as in the versions before.
            let halfHeight = perspective ? 1.5 * tan(Float.pi / 8) : 1.5
            XCTAssertEqual(camera.halfHeight(aspect: 1.6), halfHeight, accuracy: 1e-5)
        }
    }

    /// Exports of every shape and format keep the framing of the window, with or without a window.
    @MainActor
    func testExportsShowWhatTheWindowShows() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let controller = try self.controller("crystal_Pt322.r1")
        controller.state.showAxes = false
        let renderer = try XCTUnwrap(controller.renderer, "needs Metal")
        let wide = CGSize(width: 400, height: 250)
        let first = try drawnArea(of: PngExporter.render(scene: controller.scene, camera: renderer.currentCamera, size: wide))
        XCTAssertGreaterThan(max(first.width, first.height), 150, "the structure uses the room there is")
        XCTAssertEqual(try drawnArea(of: PngExporter.render(scene: controller.scene, camera: nil, size: wide)), first)

        controller.camera.turn(right: 0.4, up: 0.2)
        controller.camera.move(by: SIMD2<Float>(1, 0.5))
        controller.setNeedsRender()
        let shown = try drawnArea(of: PngExporter.render(scene: controller.scene, camera: renderer.currentCamera, size: wide))
        XCTAssertNotEqual(shown, first)
        for (format, width, height) in [("png", 400, 250), ("pdf", 250, 250), ("svg", 250, 600), ("eps", 600, 250)] {
            let size = CGSize(width: width, height: height)
            let file = folder.appendingPathComponent("view.\(format)")
            let area = try drawnArea(of: controller.exportCurrentView(to: file, size: size))
            XCTAssertEqual(area.width, shown.width, accuracy: 2, format)
            XCTAssertEqual(area.height, shown.height, accuracy: 2, format)
            XCTAssertEqual(area.midX - size.width / 2, shown.midX - wide.width / 2, accuracy: 2, format)
            XCTAssertEqual(area.midY - size.height / 2, shown.midY - wide.height / 2, accuracy: 2, format)
        }
    }

    /// In a large image, the labels are as large next to the atoms as in the window.
    @MainActor
    func testLabelsGrowWithTheImage() throws {
        let controller = try self.controller("h2o.xyz")
        controller.state.showLabels = true
        controller.state.showScaleIndicator = true
        let large = CGSize(width: 2400, height: 1500)
        let inWindow = try controller.exportRenderOptions(for: controller.canvas.bounds.size)
        let options = try controller.exportRenderOptions(for: large)
        XCTAssertEqual(inWindow.scale, 1)
        XCTAssertEqual(options.scale, 3)
        XCTAssertEqual(options.labels.map(\.x), inWindow.labels.map(\.x))
        // The axes take the 94 points in the corner below the scale bar.
        let scaleBar = try XCTUnwrap(options.labels.first { $0.style == .scaleIndicator })
        XCTAssertLessThan(LabelOverlayView.drawingRect(for: scaleBar).maxY, 500 - 94)

        let label = LabelOverlayView.Label(symbol: "H", x: 20, y: 10, style: .atom)
        var empty = Scene()
        empty.showAxes = false
        let paper = try PngExporter.render(scene: empty, camera: nil, size: CGSize(width: 180, height: 180))
        let small = try drawnArea(of: PngExporter.composite(labels: [label], onto: paper, scale: 1))
        let grown = try drawnArea(of: PngExporter.composite(labels: [label], onto: paper, scale: 3))
        XCTAssertEqual(grown.height / small.height, 3, accuracy: 0.5)
        XCTAssertEqual(grown.midX, 3 * small.midX, accuracy: 3)
        XCTAssertEqual(grown.midY, 3 * small.midY, accuracy: 3)

        // SVG holds them as text, once each, and the picture below them has none.
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).svg")
        defer { try? FileManager.default.removeItem(at: file) }
        let picture = try controller.exportCurrentView(to: file, size: large)
        let svg = try String(contentsOf: file, encoding: .utf8)
        XCTAssertEqual(svg.components(separatedBy: "<text").count - 1, 4)
        XCTAssertTrue(svg.contains("<g transform=\"scale(3.00)\">"))
        controller.state.showLabels = false
        controller.state.showScaleIndicator = false
        let bare = try controller.exportCurrentView(to: file, size: large)
        XCTAssertEqual(picture.dataProvider?.data as Data?, bare.dataProvider?.data as Data?)
    }

    /// The smallest rectangle with everything that differs from the background.
    private func drawnArea(of image: CGImage) throws -> CGRect {
        let bitmap = NSBitmapImageRep(cgImage: image)
        let background = try XCTUnwrap(bitmap.colorAt(x: 0, y: 0)?.usingColorSpace(.deviceRGB))
        var area = CGRect.null
        for y in 0..<image.height {
            for x in 0..<image.width {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                let difference = abs(color.redComponent - background.redComponent)
                    + abs(color.greenComponent - background.greenComponent) + abs(color.blueComponent - background.blueComponent)
                if difference > 0.2 { area = area.union(CGRect(x: x, y: y, width: 1, height: 1)) }
            }
        }
        return area
    }
}
