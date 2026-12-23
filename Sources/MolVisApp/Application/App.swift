import AppKit
import SwiftUI

final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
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

    /// Quit automatically when the user closes the last window (issue 1).
    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }

    let windowRegistry = WindowRegistry()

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
        NotificationCenter.default.addObserver(self, selector: #selector(windowDidBecomeKey(_:)),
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
            let controller = makeViewerWindow()
            controller.electronicStructureFlags = options.electronicFlags
            controller.show(document)
            RecentFiles.note(input)
        } catch {
            Console.error("failed to open \(input.path): \(error)")
            exit(EXIT_FAILURE)
        }
    }

    @MainActor
    private func reopenLastDocument() {
        let viewer = makeViewerWindow()
        if let url = RecentFiles.last { viewer.open(url) }
    }

    @MainActor
    @objc func newDocument(_ sender: Any?) { makeViewerWindow() }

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
    /// Each file opens the same way as with File > Open. CLI-only options (`--frame`, the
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
        if !systemFiles.isEmpty {
            didOpenFilesFromSystem = true
            openInOtherWindows(systemFiles.map { URL(fileURLWithPath: $0) }, as: nil)
        }
        // The window reports a file that cannot be read.
        sender.reply(toOpenOrPrint: .success)
    }

    /// Clicking the Dock icon brings windows back by itself. Without a viewer window, for example
    /// when only the help is open, it makes a new one.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if windowRegistry.controllers.isEmpty { newDocument(nil) }
        return true
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }
}
