import AppKit
import SwiftUI

final class App: NSObject, NSApplicationDelegate, NSOpenSavePanelDelegate, NSMenuDelegate, NSWindowDelegate {
    var mainWC: MainWindowController? { get { windowRegistry.active } }

    let exportOptions = ExportOptions()

    /// Present the command palette overlay.
    @MainActor
    @objc func showCommandPalette(_ sender: Any?) {
        CommandPaletteView.show()
    }

    var exportOptionsPanel: NSPanel?

    /// Present the export options panel as a modeless floating panel.
    @MainActor
    @objc func showExportOptions(_ sender: Any?) {
        if let existing = exportOptionsPanel {
            existing.makeKeyAndOrderFront(nil)
            return
        }
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 360),
                             styleMask: [.titled, .closable, .utilityWindow], backing: .buffered, defer: false)
        panel.title = "Export Options"
        panel.contentView = NSHostingView(rootView: ExportOptionsView(options: exportOptions))
        panel.isFloatingPanel = true
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        exportOptionsPanel = panel
        panel.makeKeyAndOrderFront(nil)
    }

    /// File-menu items the menu delegate (self) updates on open: Revert reflects
    /// whether a file is loaded; Open Recent is rebuilt from NSDocumentController.
    weak var revertItem: NSMenuItem?

    weak var recentItem: NSMenuItem?

    /// Analysis submenu reference so checkmark refresh does not depend on NSApp.
    weak var analysisMenu: NSMenu?

    /// Pending timer that resets the Copy Current View menu title after a flash.
    /// Cancelled before scheduling a new one so rapid copies don't race.
    var copyResetTimer: Timer?

    /// The menu title to restore when the pending reset timer fires. Preserved
    /// across cancelled timers so a rapid repeat restores to the true original.
    var copyResetOriginal: String?

    /// UserDefaults key for the last successfully-opened file, reopened on launch
    /// when no CLI input is given. Stores the file's path as a plain string.
    static let lastOpenedURLKey = "mcrysden.lastOpenedURL"

    /// Quit automatically when the user closes the last window (issue 1).
    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }

    let windowRegistry = WindowRegistry()

    @objc func windowWillClose(_ note: Notification) {
        guard let window = note.object as? NSWindow,
              let wc = window.delegate as? MainWindowController,
              window === wc.window else { return }
        windowRegistry.remove(wc)
        updateAnalysisCheckmarks()
    }

    @objc func windowDidBecomeKey(_ note: Notification) {
        if let wc = (note.object as? NSWindow)?.delegate as? MainWindowController {
            windowRegistry.makeActive(wc)
            updateAnalysisCheckmarks()
        }
    }

    // MARK: - Launch

    private let request = LaunchRequest(arguments: Array(CommandLine.arguments.dropFirst()))

    /// Without a bundle the process starts as a background program: no menu bar and no Dock
    /// icon. Only a request for a window changes that, so headless work stays invisible.
    @MainActor
    func applicationWillFinishLaunching(_ notification: Notification) {
        guard request.opensWindow else { return }
        NSApp.setActivationPolicy(.regular)
        NSApp.mainMenu = buildMenu()
        updateAnalysisCheckmarks()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(windowWillClose(_:)),
                           name: NSWindow.willCloseNotification, object: nil)
        center.addObserver(self, selector: #selector(windowDidBecomeKey(_:)),
                           name: NSWindow.didBecomeKeyNotification, object: nil)
    }

    @MainActor
    func applicationDidFinishLaunching(_ notification: Notification) {
        switch request {
        case .help:
            print(HelpText.text)
            exit(EXIT_SUCCESS)
        case .invalid(let error):
            Console.error("\(error)")
            exit(EXIT_FAILURE)
        case .headless(let action, let options):
            exit(HeadlessRunner(options: options).run(action))
        case .window(let options):
            openLaunchWindow(options)
            NSApp.activate()
        }
    }

    /// Finder delivers its documents before this point, so do not reopen the last file as well.
    @MainActor
    private func openLaunchWindow(_ options: LaunchOptions) {
        if let input = options.inputURL {
            openCommandLineFile(input, options)
        } else if !didOpenFilesFromSystem {
            reopenLastDocument()
        }
    }

    /// The user is at a terminal: a file that does not open ends the process with the reason.
    @MainActor
    private func openCommandLineFile(_ input: URL, _ options: LaunchOptions) {
        do {
            var document = try Self.loadDocument(input, options: options)
            if let samples = options.msaaSampleCount { document.scene.msaaSampleCount = samples }
            options.preset?.apply(to: &document.scene)
            let controller = MainWindowController(scene: Scene())
            controller.electronicStructureFlags = options.electronicFlags
            windowRegistry.add(controller)
            controller.show(document)
        } catch {
            Console.error("failed to open \(input.path): \(error)")
            exit(EXIT_FAILURE)
        }
    }

    /// A last document that is gone or broken must not stop the launch: forget it, so that the
    /// next launch does not fail as well, and leave an empty window.
    @MainActor
    private func reopenLastDocument() {
        let controller = MainWindowController(scene: Scene())
        windowRegistry.add(controller)
        guard let path = UserDefaults.standard.string(forKey: Self.lastOpenedURLKey), !path.isEmpty else { return }
        do {
            controller.show(try Self.loadDocument(URL(fileURLWithPath: path)))
        } catch {
            Console.error("failed to open \(path): \(error)")
            UserDefaults.standard.removeObject(forKey: Self.lastOpenedURLKey)
        }
    }

    /// File > New Window: open a fresh viewer window with an empty scene. Each
    /// window owns its own MainWindowController + scene.
    @objc func newDocument(_ sender: Any?) {
        let base = NSApp.keyWindow
        let wc = MainWindowController(scene: Scene())
        windowRegistry.add(wc)
        // Cascade new windows off the key window so they don't perfectly overlap.
        if let base {
            let f = base.frame
            wc.window.setFrame(NSRect(x: f.origin.x + 24, y: f.origin.y - 24,
                                      width: f.width, height: f.height), display: false)
        }
        wc.window.makeKeyAndOrderFront(nil)
    }

    // MARK: - Finder / open-app events

    /// True once an `odoc` open event has been serviced. `openFiles:` is
    /// delivered BEFORE applicationDidFinishLaunching, so the launch path must
    /// not additionally reopen the stored lastOpenedURL on top of the document
    /// the user just double-clicked.
    var didOpenFilesFromSystem = false

    /// Finder double-click, `open -a mcrysden file.xyz`, and drops on the app
    /// icon all arrive as an `odoc` Apple event routed here. Without this method
    /// the event is answered by AppKit's default no-op and the file is silently
    /// never opened.
    ///
    /// Each file goes through the SAME `openFile` path the Open... menu item
    /// uses, so format sniffing, recent-documents bookkeeping, file watching and
    /// error reporting are identical. CLI-only options (`--frame`, the
    /// force-format flags) deliberately do not apply here: an open event carries
    /// nothing but a path.
    func application(_ sender: NSApplication, openFiles filenames: [String]) {
        guard request.opensWindow else { return sender.reply(toOpenOrPrint: .success) }
        // AppKit also turns plain command-line file arguments into an `odoc`
        // event. Those paths are already owned by `parseArguments` (which may
        // pair them with --frame/a force-format flag, or run a headless action
        // and exit), so opening them again here would double-load the document.
        // Anything present in our own argv is therefore CLI-owned and skipped.
        // Compare by resolved file identity rather than raw string equality: a
        // path passed on the command line (e.g. `./data.xyz`) and the same
        // document re-delivered as an `odoc` event are absolutized and symlink-
        // resolved by AppKit to `/abs/.../data.xyz` -- equal files but unequal
        // strings, so a `Set<String>.contains` check lets the document open
        // TWICE. `sameFile` collapses path, symlink-target and hardlink aliases;
        // genuinely distinct files (several documents dropped at once) still
        // open in separate windows. Dedupe the delivered filenames among
        // themselves too, so a double-delivered path opens only once.
        let cliURLs = CommandLine.arguments.dropFirst().map { URL(fileURLWithPath: $0) }
        var seenSystem: [URL] = []
        let systemFiles = filenames.filter { path in
            let candidate = URL(fileURLWithPath: path)
            if cliURLs.contains(where: { Self.sameFile(candidate, $0) }) { return false }
            if seenSystem.contains(where: { Self.sameFile(candidate, $0) }) { return false }
            seenSystem.append(candidate)
            return true
        }
        guard !systemFiles.isEmpty else {
            // Nothing left for us to open (empty event, or every path is CLI
            // owned) -- still answer so the sender is not left waiting for a
            // reply that never comes.
            sender.reply(toOpenOrPrint: .success)
            return
        }
        didOpenFilesFromSystem = true
        var failed = false
        for path in systemFiles {
            if !openFileFromSystem(URL(fileURLWithPath: path)) { failed = true }
        }
        sender.reply(toOpenOrPrint: failed ? .failure : .success)
    }

    /// Clicking the Dock icon with no visible window must restore a usable
    /// viewer: raise an existing window, reopen the last document through the
    /// shared open path, or present an empty window. Returning false tells
    /// AppKit the reopen was handled here.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if flag { return true }
        if let existing = windowRegistry.active {
            existing.window.makeKeyAndOrderFront(nil)
            return false
        }
        if let path = UserDefaults.standard.string(forKey: Self.lastOpenedURLKey),
           !path.isEmpty, FileManager.default.fileExists(atPath: path) {
            openFileFromSystem(URL(fileURLWithPath: path))
            return false
        }
        makeViewerWindow().window.makeKeyAndOrderFront(nil)
        return false
    }
}
