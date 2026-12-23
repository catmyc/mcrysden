import AppKit
import XCTest
@testable import MolVisApp

/// The commands in the menu bar and the command palette. No window is ever shown.
@MainActor
final class MenuTests: XCTestCase {
    private final class NoRecentFiles: NSObject, NSMenuDelegate {}

    private let fixtures = URL(fileURLWithPath: #file).deletingLastPathComponent().appendingPathComponent("Fixtures")

    private func items(in menu: NSMenu) -> [NSMenuItem] {
        menu.items.flatMap { item in item.submenu.map(items(in:)) ?? [item] }.filter { !$0.isSeparatorItem }
    }

    private func viewer(_ file: String? = nil) throws -> MainWindowController {
        let controller = MainWindowController(scene: Scene(), showWindow: false)
        if let file {
            controller.show(try App.readDocument(fixtures.appendingPathComponent(file)))
            controller.stopFileWatching()
        }
        return controller
    }

    func testEveryItemHasAHandlerAndItsOwnShortcut() throws {
        _ = NSApplication.shared
        let recent = NoRecentFiles()
        let bar = MainMenu.make(recentFiles: recent)
        let handlers: [AnyClass] = [MainWindowController.self, App.self, NSApplication.self, NSWindow.self,
                                    NSTextView.self]
        let all = items(in: bar)
        XCTAssertGreaterThan(all.count, 60)
        for item in all {
            let action = try XCTUnwrap(item.action, item.title)
            XCTAssertNil(item.target, item.title)
            // NSWindow keeps its undo commands out of its headers, but it has them.
            XCTAssertTrue(handlers.contains { $0.instancesRespond(to: action) }, "\(item.title): \(action)")
        }
        let shortcuts = all.filter { !$0.keyEquivalent.isEmpty }.map(PaletteCommand.shortcut(of:))
        XCTAssertEqual(Set(shortcuts).count, shortcuts.count, shortcuts.sorted().joined(separator: " "))
    }

    func testCommandsFollowTheDocument() throws {
        let recent = NoRecentFiles()
        let all = items(in: MainMenu.make(recentFiles: recent))
        // Titles of the viewer's commands that are available, in the state the menus would show.
        func available(_ viewer: MainWindowController) -> Set<String> {
            Set(all.filter { item in item.action.map(viewer.responds(to:)) == true && viewer.validateMenuItem(item) }
                .map(\.title))
        }
        let empty = available(try viewer())
        XCTAssertTrue(empty.isSuperset(of: ["Hide Sidebar", "Structure"]), "\(empty)")
        for title in ["Save State", "Export Image…", "Print…", "Copy", "Reset View", "Atom Table", "Play", "Measure Angle"] {
            XCTAssertFalse(empty.contains(title), title)
        }

        let molecule = try viewer("h2o.xyz")
        var commands = available(molecule)
        for title in ["Save State", "Save Project As…", "Revert to Saved", "Export Image…", "Measure Angle", "Atom Table"] {
            XCTAssertTrue(commands.contains(title), title)
        }
        for title in ["Unit Cell", "Brillouin Zone", "Along [100]", "Powder Diffraction Pattern", "Forces", "Play", "Delete"] {
            XCTAssertFalse(commands.contains(title), title)
        }
        molecule.toggleSelection(0)
        commands = available(molecule)
        XCTAssertTrue(commands.isSuperset(of: ["Copy", "Delete", "Clear Selection"]))

        let animation = try viewer("si.latch.axsf")
        commands = available(animation)
        XCTAssertTrue(commands.isSuperset(of: ["Play", "Next Frame", "Last Frame", "Unit Cell", "Along [100]", "Brillouin Zone"]), "\(commands)")
        XCTAssertFalse(commands.contains("Previous Frame"))
        animation.state.showAxes.toggle()
        animation.state.displayMode = .spaceFill
        _ = available(animation)
        let checked = Set(all.filter { $0.state == .on }.map(\.title))
        XCTAssertTrue(checked.contains(DisplayMode.spaceFill.label), "\(checked)")
        XCTAssertFalse(checked.contains(DisplayMode.ballStick.label))
        XCTAssertEqual(checked.contains("Axes"), animation.scene.showAxes)
    }

    /// Commands go to the delegate of the key window. A table has to pass them on to its viewer.
    func testTablesActForTheirViewer() throws {
        let app = App()
        let (first, second) = (try viewer("h2o.xyz"), try viewer())
        app.windowRegistry.add(first)
        app.windowRegistry.add(second)
        let table = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: true)
        table.isReleasedWhenClosed = false
        first.atomTableWindow = table
        XCTAssertTrue(app.activeViewer === second)
        app.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: table))
        XCTAssertTrue(app.activeViewer === first)
        XCTAssertTrue(table.delegate === first)

        first.toggleSelection(0)
        first.delete(nil)
        XCTAssertEqual(first.scene.atoms.count, 2)
        try XCTUnwrap(table.undoManager).undo()
        XCTAssertEqual(first.scene.atoms.count, 3)
        // Closing the table leaves the viewer open.
        let generation = first.loadGeneration
        first.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: table))
        XCTAssertEqual(first.loadGeneration, generation)
    }

    func testPaletteFindsAndRunsCommandsFromTheKeyboard() throws {
        final class Target: NSObject {
            var ran: [Int] = []
            @objc func run(_ sender: NSMenuItem) { ran.append(sender.tag) }
        }
        let target = Target()
        let menu = NSMenu(title: "Commands")
        for (tag, title) in ["Export Image…", "Export Structure…", "Ball & Stick", "Hide Axes"].enumerated() {
            let item = NSMenuItem(title: title, action: #selector(Target.run(_:)), keyEquivalent: tag == 0 ? "e" : "")
            item.tag = tag
            item.target = target
            menu.addItem(item)
        }
        let commands = PaletteCommand.all(in: menu)
        XCTAssertEqual(commands.map(\.shortcut), ["⌘E", "", "", ""])
        XCTAssertEqual(PaletteCommand.matches("exst", in: commands).map(\.title), ["Export Structure…"])
        // Letters in a row at the start of a word count more than letters that are spread out.
        XCTAssertEqual(PaletteCommand.matches("ex", in: commands).map(\.title), ["Export Image…", "Export Structure…", "Hide Axes"])
        XCTAssertEqual(PaletteCommand.matches("BS", in: commands).first?.title, "Ball & Stick")
        XCTAssertTrue(PaletteCommand.matches("xyz", in: commands).isEmpty)

        let palette = CommandPalette(commands: commands, origin: nil)
        let editor = NSTextView()
        func press(_ command: Selector) -> Bool { palette.control(palette.field, textView: editor, doCommandBy: command) }
        palette.field.stringValue = "ex"
        palette.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        XCTAssertEqual(palette.selected?.title, "Export Image…")
        XCTAssertTrue(press(#selector(NSResponder.moveDown(_:))))
        XCTAssertEqual(palette.selected?.title, "Export Structure…")
        XCTAssertTrue(press(#selector(NSResponder.scrollPageDown(_:))))
        XCTAssertEqual(palette.selected?.title, "Hide Axes", "never beyond the last one")
        XCTAssertTrue(press(#selector(NSResponder.moveUp(_:))))
        XCTAssertTrue(press(#selector(NSResponder.insertNewline(_:))))
        XCTAssertEqual(target.ran, [1])
        // Everything else, such as moving the cursor in the search text, is left to the field.
        XCTAssertFalse(press(#selector(NSResponder.moveLeft(_:))))
    }

    func testSavingWritesTheOpenDocumentAgain() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let structure = folder.appendingPathComponent("h2o.xyz")
        try FileManager.default.copyItem(at: fixtures.appendingPathComponent("h2o.xyz"), to: structure)
        let original = try Data(contentsOf: structure)
        let controller = MainWindowController(scene: Scene(), showWindow: false)
        controller.show(try App.readDocument(structure))
        controller.stopFileWatching()

        // The structure file is what the state refers to, so it must survive.
        controller.save(.state, to: structure)
        XCTAssertEqual(try Data(contentsOf: structure), original)
        XCTAssertEqual(controller.shell.model.notices.map(\.subject), [.failure])

        let state = folder.appendingPathComponent("view.mvis-state")
        controller.save(.state, to: state)
        XCTAssertEqual(controller.window.title, "view.mvis-state")
        controller.state.showLabels = true
        controller.saveCommand(nil)
        XCTAssertTrue(try App.readDocument(state).scene.showLabels)

        let project = folder.appendingPathComponent("water.mvis")
        controller.save(.project, to: project)
        XCTAssertEqual(try App.readDocument(project).scene.atoms.count, 3)
        XCTAssertEqual(controller.documentURL, project)
        XCTAssertEqual(controller.savedFormat, .project)
    }

    func testAnExportedImageKeepsTheBackgroundOfTheWindow() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal device") }
        let controller = try viewer("h2o.xyz")
        controller.scene.background = "#204060"
        controller.scene.backgroundBottom = "#E0E0E0"
        controller.scene.backgroundType = .gradient_top
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: file) }
        let size = CGSize(width: 64, height: 64)
        func corners(_ options: ExportOptions?) throws -> [NSColor?] {
            let image = NSBitmapImageRep(cgImage: try controller.exportCurrentView(to: file, size: size, options: options))
            return [image.colorAt(x: 1, y: 1), image.colorAt(x: 1, y: 62)]
        }
        let shown = try corners(nil)
        XCTAssertNotEqual(shown[0], shown[1])
        controller.suggestImageOptions()
        XCTAssertEqual(try corners(controller.imageOptions), shown)
        // The size is that of the viewport, until the user enters another one.
        XCTAssertEqual(controller.imageOptions.width, Int(controller.viewport.bounds.width))
        controller.imageOptions.width = 1600
        controller.suggestImageOptions()
        XCTAssertEqual(controller.imageOptions.width, 1600)
        // A colour that the user picks replaces the gradient.
        controller.imageOptions.backgroundColor = .white
        let picked = try corners(controller.imageOptions)
        XCTAssertEqual(picked[0], picked[1])
    }
}
