import AppKit

/// The application delegate: launch, the viewer windows, and the files that the system hands over.
final class App: NSObject, NSApplicationDelegate {
    let windowRegistry = WindowRegistry()

    /// The viewer that the commands of the app go to.
    var activeViewer: MainWindowController? { windowRegistry.active }

    // MARK: - Launch

    private let request = LaunchRequest(arguments: Array(CommandLine.arguments.dropFirst()))

    /// Without a bundle the process starts as a background program: no menu bar and no Dock
    /// icon. Only a request for a window changes that, so headless work stays invisible.
    @MainActor
    func applicationWillFinishLaunching(_ notification: Notification) {
        guard request.opensWindow else { return }
        NSApp.setActivationPolicy(.regular)
        MainMenu.install(MainMenu.make(recentFiles: self))
        NotificationCenter.default.addObserver(self, selector: #selector(windowDidBecomeKey(_:)),
                                               name: NSWindow.didBecomeKeyNotification, object: nil)
    }

    @MainActor
    func applicationDidFinishLaunching(_ notification: Notification) {
        switch request {
        case .help:
            print(HelpText.text)
            exit(EXIT_SUCCESS)
        case .version:
            print("mcrysden \(App.appVersion)")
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
            // With a state on the command line, that state is the document, and saving writes it.
            document.savedURL = options.stateURL
            if let samples = options.msaaSampleCount { document.scene.msaaSampleCount = samples }
            options.preset?.apply(to: &document.scene)
            let controller = makeViewerWindow()
            controller.electronicStructureFlags = options.electronicFlags
            controller.show(document)
            RecentFiles.note(options.stateURL ?? input)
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

    // MARK: - Windows

    /// Quit automatically when the user closes the last window.
    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    /// Clicking the Dock icon brings windows back by itself. Without a viewer window, for example
    /// when only the help is open, it makes a new one.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if windowRegistry.controllers.isEmpty { newDocument(nil) }
        return true
    }

    /// The commands go to the viewer in front. A table or a plot belongs to the viewer that opened
    /// it, so while it is in front, its viewer keeps getting them as the delegate of that window.
    @objc func windowDidBecomeKey(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              let viewer = windowRegistry.controllers.first(where: { $0.owns(window) }) else { return }
        windowRegistry.makeActive(viewer)
        if window.delegate == nil { window.delegate = viewer }
    }

    // MARK: - Files from Finder

    /// True once files have arrived. That happens before `applicationDidFinishLaunching`, which
    /// then must not open the last file on top of them.
    private var didOpenFilesFromSystem = false

    /// Double-clicked files, `open -a mcrysden file.xyz`, and drops on the Dock icon. Each file
    /// opens the same way as with File > Open.
    ///
    /// AppKit also reports the file arguments of a command line here. Launching handles those
    /// itself, together with their options, so they are left out, whatever path leads to them.
    func application(_ sender: NSApplication, openFiles filenames: [String]) {
        guard request.opensWindow else { return sender.reply(toOpenOrPrint: .success) }
        var known = CommandLine.arguments.dropFirst().map { URL(fileURLWithPath: $0) }
        var files: [URL] = []
        for url in filenames.map({ URL(fileURLWithPath: $0) })
        where !known.contains(where: { Self.sameFile(url, $0) }) {
            known.append(url)
            files.append(url)
        }
        if !files.isEmpty {
            didOpenFilesFromSystem = true
            openInOtherWindows(files, as: nil)
        }
        // The window reports a file that cannot be read.
        sender.reply(toOpenOrPrint: .success)
    }
}
