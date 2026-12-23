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
            controller.state.isPlaying = true
            XCTAssertTrue(controller.hasActivePlayTimer)
            closed = controller
            controller.window.close()
            XCTAssertFalse(controller.hasActivePlayTimer)
        }
        wait(until: closed == nil)
        XCTAssertNil(closed, "a closed window must not stay in memory")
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
        controller.clearSelection()
        XCTAssertNil(model.readout)
        XCTAssertEqual(model.status.text, "Angle: click atom 1 of 3")
        controller.clearSelection()
        XCTAssertEqual(controller.state.measurementMode, .none)
    }

    func testChangedAndRemovedFilesAreReported() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).xyz")
        let data = try Data(contentsOf: Self.fixtures.appendingPathComponent("h2o.xyz"))
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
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

    /// Runs the main loop until `condition` holds, for five seconds at most.
    private func wait(until condition: @autoclosure () -> Bool) {
        let deadline = Date(timeIntervalSinceNow: 5)
        while !condition(), Date() < deadline {
            autoreleasepool { _ = RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.02)) }
        }
    }
}
