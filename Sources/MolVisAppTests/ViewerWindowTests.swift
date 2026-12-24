import AppKit
import XCTest
@testable import MolVisApp

/// The window around the viewport: its layout, its life cycle and what it tells the user.
final class ViewerWindowTests: XCTestCase {
    private static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures")

    func testSidebarKeepsItsWidthWhenTheWindowIsResized() {
        let controller = MainWindowController(scene: Scene(), showWindow: false)
        let split = controller.shell.splitView
        split.setPosition(350, ofDividerAt: 0)
        for width in [1000.0, 1500.0, 800.0] {
            controller.window.setContentSize(NSSize(width: width, height: 600))
            controller.window.layoutIfNeeded()
            XCTAssertEqual(split.arrangedSubviews[0].frame.width, 350, accuracy: 1)
        }
    }

    func testClosedWindowReleasesItsController() throws {
        let url = Self.fixtures.appendingPathComponent("si.latch.axsf")
        weak var closed: MainWindowController?
        try autoreleasepool {
            let controller = MainWindowController(scene: Scene(), showWindow: false)
            controller.loadFile(Scene(loaded: try Parser.load(url)), from: url)
            controller.window.keyDown(with: try key(" "))
            XCTAssertTrue(controller.hasActivePlayTimer, "Space plays the animation")
            closed = controller
            controller.window.close()
            XCTAssertFalse(controller.hasActivePlayTimer)
        }
        wait(until: closed == nil)
        XCTAssertNil(closed, "a closed window must not stay in memory")
    }

    func testAClickOnTheStructureEndsTypingInTheSidebar() throws {
        let controller = MainWindowController(scene: Scene(), showWindow: false)
        controller.loadFile(Scene(loaded: try Parser.load(Self.fixtures.appendingPathComponent("h2o.xyz"))))
        let field = NSTextField(string: "1")
        controller.shell.splitView.arrangedSubviews[0].addSubview(field)
        XCTAssertTrue(controller.window.makeFirstResponder(field))
        XCTAssertTrue(controller.window.firstResponder is NSText)
        let area = controller.canvas.bounds
        let click = NSEvent.mouseEvent(
            with: .leftMouseDown, location: controller.canvas.convert(NSPoint(x: area.midX, y: area.midY), to: nil),
            modifierFlags: [], timestamp: 0, windowNumber: controller.window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1)
        controller.window.sendEvent(try XCTUnwrap(click))
        XCTAssertFalse(controller.window.firstResponder is NSText)
    }

    /// A view over the canvas can take all of its mouse events, even while it is hidden. That
    /// depends on the SDK a program is marked with, and the app has another mark than the program
    /// that runs the tests. So look for such views instead of trying the mouse.
    func testNothingLiesOverAnOpenStructure() throws {
        let controller = MainWindowController(scene: Scene(), showWindow: false)
        let (stage, viewport) = (controller.shell.stage, controller.viewport)
        func viewsOverIt() -> Int {
            controller.window.layoutIfNeeded()
            let others = stage.view.subviews.filter { $0 !== viewport }
            return others.filter { !$0.frame.intersection(viewport.frame).isEmpty }.count
        }
        XCTAssertEqual(viewsOverIt(), 1, "the start page")
        controller.loadFile(Scene(loaded: try Parser.load(Self.fixtures.appendingPathComponent("h2o.xyz"))))
        XCTAssertEqual(viewsOverIt(), 0)
        stage.dropTitle = "Open a file"
        XCTAssertEqual(viewsOverIt(), 1)
        stage.dropTitle = nil
        XCTAssertEqual(viewsOverIt(), 0)
        stage.isCovered = true
        XCTAssertEqual(viewsOverIt(), 1, "the start page can come back")
    }

    func testStatusAndDetailsFollowAMeasurement() throws {
        let url = Self.fixtures.appendingPathComponent("h2o.xyz")
        let controller = MainWindowController(scene: Scene(loaded: try Parser.load(url)), showWindow: false)
        let model = controller.shell.model
        XCTAssertEqual(model.status.text, "Click an atom to select it")
        XCTAssertNil(model.readout)

        controller.beginMeasurementMode(.angle)
        controller.toggleSelection(1)
        XCTAssertEqual(model.status.text, "Angle H 2: click atom 2 of 3")
        controller.toggleSelection(0)
        controller.toggleSelection(2)
        let result = try XCTUnwrap(model.readout?.measurement?.value)
        XCTAssertEqual(model.status.text, "Angle H 2 – O 1 – H 3: \(result)")
        XCTAssertTrue(result.hasPrefix("104.") && result.hasSuffix("°"), result)
        // The copied text has one line per atom, with columns for a spreadsheet.
        let lines = try XCTUnwrap(model.readout?.text).components(separatedBy: "\n")
        XCTAssertEqual(lines.first, model.status.text)
        XCTAssertEqual(lines.filter { $0.contains("\t") }.map { $0.components(separatedBy: "\t").count }, [5, 5, 5, 5])

        // Esc goes back one step at a time.
        controller.window.keyDown(with: try key("\u{1b}", code: 53))
        XCTAssertNil(model.readout)
        XCTAssertEqual(model.status.text, "Angle: click atom 1 of 3")
        controller.window.keyDown(with: try key("\u{1b}", code: 53))
        XCTAssertEqual(controller.state.measurementMode, .none)
    }

    @MainActor
    func testFilesOpenInTheBackground() throws {
        let controller = MainWindowController(scene: Scene(), showWindow: false)
        let model = controller.shell.model
        func open(_ url: URL) {
            controller.open(url)
            XCTAssertEqual(model.status.text, "Opening \(url.lastPathComponent)…")
            wait(until: model.openingFile == nil)
        }
        XCTAssertTrue(controller.shell.stage.isCovered, "an empty window shows the start page")
        open(Self.fixtures.appendingPathComponent("h2o.xyz"))
        XCTAssertFalse(controller.shell.stage.isCovered)
        XCTAssertEqual([controller.window.title, controller.window.subtitle], ["h2o.xyz", "H₂O · 3 atoms"])

        // A broken file leaves the open one alone. A hidden window shows the reason as a notice.
        open(Self.fixtures.appendingPathComponent("bad.xyz"))
        XCTAssertEqual(controller.window.title, "h2o.xyz")
        XCTAssertEqual(controller.scene.atoms.count, 3)
        XCTAssertEqual(model.notices.map(\.subject), [.failure])
        let reason = model.notices.first?.text ?? ""
        XCTAssertTrue(reason.hasPrefix("bad.xyz could not be opened. "), reason)

        // The app opens what it has saved itself.
        let folder = try makeFolder()
        let (state, project) = (folder.appendingPathComponent("a.mvis-state"), folder.appendingPathComponent("a.mvis"))
        controller.state.displayMode = .spaceFill
        try controller.saveState(to: state)
        try ProjectStore.save(controller.scene, to: project)
        controller.state.displayMode = .wireFrame
        open(state)
        XCTAssertEqual(controller.window.title, "a.mvis-state")
        XCTAssertEqual(controller.sourceURL?.lastPathComponent, "h2o.xyz")
        XCTAssertEqual(controller.scene.displayMode, .spaceFill)
        open(project)
        XCTAssertEqual(controller.window.title, "a.mvis")
        XCTAssertNil(controller.sourceURL)
        XCTAssertEqual(controller.scene.atoms.count, 3)
    }

    func testReloadFollowsTheFileAndKeepsTheView() throws {
        let url = try makeFolder().appendingPathComponent("run.axsf")
        func write(_ lengths: [Double]) throws {
            let cell = "CRYSTAL\nPRIMVEC\n9 0 0\n0 9 0\n0 0 9\n"
            let steps = lengths.enumerated().map { "PRIMCOORD \($0 + 1)\n2 1\n8 0 0 0\n1 0 0 \($1)\n" }
            try ("ANIMSTEPS \(lengths.count)\n" + cell + steps.joined()).write(to: url, atomically: true, encoding: .utf8)
        }
        try write([1, 1.1])
        let controller = MainWindowController(scene: Scene(), showWindow: false)
        controller.open(url)
        wait(until: controller.shell.model.openingFile == nil)
        XCTAssertEqual(controller.state.frameCount, 2)
        controller.seekToFrame(1)
        controller.state.displayMode = .wireFrame
        controller.camera.distance = 7
        controller.beginMeasurementMode(.distance)
        controller.toggleSelection(0)
        controller.toggleSelection(1)

        // The calculation has written another step.
        try write([1, 1.1, 1.2])
        controller.reloadChangedFile()
        wait(until: controller.shell.model.openingFile == nil)
        XCTAssertEqual(controller.state.frameCount, 3)
        XCTAssertEqual(controller.state.frameIndex, 2, "the last frame was shown, so follow the file")
        XCTAssertEqual(controller.shell.model.readout?.measurement?.value, "1.200 Å")
        XCTAssertEqual(controller.scene.displayMode, .wireFrame)
        XCTAssertEqual(controller.camera.distance, 7)
    }

    func testMissingBondsAreExplainedOnce() {
        var scene = Scene()
        scene.bondProblem = "Bonds are not shown: there are too many."
        let controller = MainWindowController(scene: scene, showWindow: false)
        let model = controller.shell.model
        XCTAssertEqual(model.notices.map(\.text), ["Bonds are not shown: there are too many."])
        // The next redraw does not bring back a notice that the user has closed.
        model.dismissNotice(on: .bonds)
        controller.setNeedsRender()
        XCTAssertTrue(model.notices.isEmpty)
        // Another file with the same problem says so again, and a bond search that works withdraws it.
        controller.loadFile(scene)
        XCTAssertEqual(model.notices.count, 1)
        controller.scene.bondProblem = nil
        controller.setNeedsRender()
        XCTAssertTrue(model.notices.isEmpty)
    }

    func testChangedAndRemovedFilesAreReported() throws {
        let url = try makeFolder().appendingPathComponent("water.xyz")
        let data = try Data(contentsOf: Self.fixtures.appendingPathComponent("h2o.xyz"))
        try data.write(to: url)
        let controller = MainWindowController(scene: Scene(), showWindow: false)
        controller.loadFile(Scene(loaded: try Parser.load(url)), from: url)
        let model = controller.shell.model
        XCTAssertTrue(model.notices.isEmpty)

        // Most programs save by putting a new file in the place of the old one.
        try data.write(to: url, options: .atomic)
        wait(until: !model.notices.isEmpty)
        XCTAssertEqual(model.notices.map(\.text), ["\(url.lastPathComponent) has changed on disk."])
        XCTAssertEqual(model.notices.first?.action?.title, "Reload")

        try FileManager.default.removeItem(at: url)
        wait(until: model.notices.first?.action == nil)
        XCTAssertEqual(model.notices.map(\.text), ["\(url.lastPathComponent) was moved or deleted."])
    }

    private func key(_ characters: String, code: UInt16 = 0) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                       windowNumber: 0, context: nil, characters: characters,
                                       charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
    }

    /// A temporary folder that is removed after the test.
    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    /// Runs the main loop until `condition` holds, for five seconds at most.
    private func wait(until condition: @autoclosure () -> Bool) {
        let deadline = Date(timeIntervalSinceNow: 5)
        while !condition(), Date() < deadline {
            autoreleasepool { _ = RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.02)) }
        }
    }
}
