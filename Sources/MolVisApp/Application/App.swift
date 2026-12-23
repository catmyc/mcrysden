import AppKit
import Darwin
import SwiftUI
import UniformTypeIdentifiers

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

    // MARK: - Window controller registry

    /// Tracks live viewer windows so menu actions can route to the active window
    /// and the Window menu can list them. Windows are added on creation, removed
    /// on close, and tracked for activation via didBecomeKey notifications — so
    /// `active` never depends on NSApp (which is nil in tests / before launch).
    final class WindowRegistry {
        private var controllers: [MainWindowController] = []
        private var activeController: MainWindowController?
        func add(_ wc: MainWindowController) {
            if !controllers.contains(where: { $0 === wc }) {
                controllers.append(wc)
                activeController = wc
            }
        }
        func remove(_ wc: MainWindowController) {
            controllers.removeAll { $0 === wc }
            if activeController === wc { activeController = controllers.last }
        }
        func makeActive(_ wc: MainWindowController) {
            if controllers.contains(where: { $0 === wc }) { activeController = wc }
        }
        var active: MainWindowController? { activeController ?? controllers.last }
        var windows: [NSWindow] { controllers.map { $0.window } }
    }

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

    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.mainMenu = buildMenu()
        NSApp.activate(ignoringOtherApps: true)         // bring to front so menu bar changes
        updateAnalysisCheckmarks()
        NotificationCenter.default.addObserver(self, selector: #selector(windowWillClose(_:)),
                                               name: NSWindow.willCloseNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(windowDidBecomeKey(_:)),
                                               name: NSWindow.didBecomeKeyNotification, object: nil)
        let args = Array(CommandLine.arguments.dropFirst())
        // --help short-circuits BEFORE parsing: asking for the usage text must
        // never be turned into an error exit by an unrelated malformed flag on
        // the same command line, and must never fall through to a headless
        // action. Exit 0 directly so `mcrysden --help` is usable in scripts.
        if Self.requestsHelp(args) {
            Self.printHelp()
            exit(EXIT_SUCCESS)
        }
        let options: LaunchOptions
        do {
            options = try Self.parseArguments(args)
        } catch {
            print("[mcrysden] \(error)")
            exit(EXIT_FAILURE)
        }
        if options.help {
            Self.printHelp()
            exit(EXIT_SUCCESS)
        }
        // headless export path
        if let outURL = options.exportURL, let inURL = options.inputURL {
            do {
                try Self.validateExportDestination(outURL, input: inURL, state: options.stateURL)
                var kPathSampling = 20
                var (scene, camera, _) = try Self.loadScene(
                    from: inURL,
                    format: options.format,
                    cliFrame: options.frame,
                    stateURL: options.stateURL,
                    kPathImportURL: options.kPathImportURL,
                    kPathSampling: &kPathSampling,
                    electronicFlags: ElectronicStructureFlags(bandPlot: options.bandPlot,
                                                             dosPlot: options.dosPlot,
                                                             bandSurf: options.bandSurf)
                )
                let exportSize = CGSize(width: 800, height: 800)
                // Apply a --preset override to the scene's rendering quality.
                if let preset = options.preset {
                    preset.apply(to: &scene)
                }
                // Carry the explicit --msaa override into the export's render options so
                // it applies to the exported image without mutating the document scene.
                // nil (flag omitted) leaves the scene default; any value (including 1)
                // forces that sample count.
                let renderOptions = RenderExportOptions(msaaSampleCount: options.msaaSampleCount)
                try Self.exportScene(scene, camera: camera, to: outURL, size: exportSize,
                                     options: renderOptions)
            } catch {
                print("[mcrysden] export failed: \(error)")
                exit(EXIT_FAILURE)
            }
            NSApp.terminate(nil)
            return
        }
        // headless single-file conversion (--convert / --pwi2xsf / --pwo2xsf / --struct2xsf).
        if let outURL = options.convertURL, let inURL = options.inputURL {
            do {
                try Converter.convert(url: inURL, to: outURL, forcedFormat: options.format,
                                      frameIndex: options.frame >= 0 ? options.frame : 0)
            } catch {
                print("[mcrysden] convert failed: \(error)")
                exit(EXIT_FAILURE)
            }
            NSApp.terminate(nil)
            return
        }
        // headless batch conversion (--convert-all).
        if let outDir = options.convertAllURL, let inURL = options.inputURL {
            do {
                let count = try Converter.convertAll(
                    inputDirectory: inURL,
                    outputDirectory: outDir,
                    targetFormat: options.convertFormat ?? .xsf,
                    forcedFormat: options.format
                )
                print("[mcrysden] converted \(count) file(s) to \(outDir.path)")
            } catch {
                print("[mcrysden] convert-all failed: \(error)")
                exit(EXIT_FAILURE)
            }
            NSApp.terminate(nil)
            return
        }
        // headless animation export (--export-anim).
        if let animURL = options.exportAnimationURL, let inURL = options.inputURL {
            do {
                try Self.validateExportDestination(animURL, input: inURL, state: options.stateURL)
                // Load the reference frame ONCE with the companion state applied:
                // this restores appearance, supercell, slab, the saved camera and
                // the saved animation frame. Each exported frame is then re-parsed
                // and re-dressed with these structural/appearance settings so the
                // animation reflects what the user saved, not raw parser defaults.
                var kPathSampling = 20
                let (refScene, refCamera, _) = try Self.loadScene(
                    from: inURL,
                    format: options.format,
                    cliFrame: options.frame,
                    stateURL: options.stateURL,
                    kPathImportURL: options.kPathImportURL,
                    kPathSampling: &kPathSampling,
                    electronicFlags: ElectronicStructureFlags(bandPlot: options.bandPlot,
                                                             dosPlot: options.dosPlot,
                                                             bandSurf: options.bandSurf)
                )
                let fc = Parser.frameCount(inURL, as: options.format)
                let total = fc > 0 ? fc : 1
                // --frame N is the starting frame and --frames K bounds the count;
                // a state-restored currentFrame overrides --frame when none was given.
                let start = options.frame >= 0 ? options.frame : refScene.currentFrame
                let range = try Self.animationFrameRange(total: total,
                                                         startFrame: start,
                                                         frameCount: options.animFrameCount,
                                                         name: inURL.lastPathComponent)
                var scenes: [Scene] = []
                scenes.reserveCapacity(range.count)
                for i in range {
                    var scene = Scene(loaded: try Parser.load(inURL, as: options.format, frameIndex: i))
                    if refScene.superCell.total > 1 { scene = scene.widenSuperCell(refScene.superCell) }
                    if let slab = refScene.slab { scene = scene.applySlab(slab) }
                    scene.adoptAppearance(from: refScene)
                    if let preset = options.preset { preset.apply(to: &scene) }
                    if let msaa = options.msaaSampleCount { scene.msaaSampleCount = msaa }
                    scenes.append(scene)
                }
                let size = options.animSize ?? CGSize(width: 640, height: 480)
                let ext = animURL.pathExtension.lowercased()
                let aformat: AnimationExportFormat = ext == "gif" ? .gif : (ext == "mp4" ? .mp4 : .apng)
                try AnimationExporter.export(frames: scenes, camera: refCamera, size: size, fps: options.animFPS,
                                             format: aformat, to: animURL)
            } catch {
                print("[mcrysden] export-anim failed: \(error)")
                exit(EXIT_FAILURE)
            }
            NSApp.terminate(nil)
            return
        }
        // headless script (--script).
        if let scriptURL = options.scriptURL {
            do {
                let content = try readCappedText(scriptURL, cap: 16 * 1024 * 1024)
                let workingDirectory = scriptURL.deletingLastPathComponent()
                // Shared with ScriptRunner so `~`/`$HOME`, absolute, and
                // script-relative paths resolve identically everywhere.
                func resolve(_ arg: String) -> URL {
                    ScriptRunner.resolvePath(arg, workingDirectory: workingDirectory)
                }
                final class Holder<T> { var value: T?; init() {} }
                let currentScene = Holder<Scene>()
                /// Source structure file backing `currentScene` (set by `load`),
                /// used to reject `project-save` aliases the same way the GUI's
                /// Save Project path does.
                var currentSourceURL: URL?
                var commands: [String: ([String]) throws -> String] = [:]

                commands["echo"] = { args in
                    args.joined(separator: " ")
                }

                commands["convert"] = { args in
                    guard args.count == 2 else {
                        throw CLIError.invalid("convert requires <input> <output>")
                    }
                    let inURL = resolve(args[0])
                    let outURL = resolve(args[1])
                    guard !App.sameFile(inURL, outURL) else {
                        throw CLIError.invalid("output aliases input")
                    }
                    try Converter.convert(url: inURL, to: outURL, forcedFormat: nil)
                    return "converted \(inURL.path) -> \(outURL.path)"
                }

                commands["export-anim"] = { args in
                    guard args.count == 2 || args.count == 3 else {
                        throw CLIError.invalid("export-anim requires <input> <output> [fps]")
                    }
                    let inURL = resolve(args[0])
                    let outURL = resolve(args[1])
                    let fps = args.count == 3 ? (Int(args[2]) ?? -1) : 10
                    guard (1...600).contains(fps) else {
                        throw CLIError.invalid("export-anim fps must be in 1...600")
                    }
                    guard !App.sameFile(inURL, outURL) else {
                        throw CLIError.invalid("output aliases input")
                    }
                    let fc = Parser.frameCount(inURL, as: nil)
                    let total = fc > 0 ? fc : 1
                    let range = try App.animationFrameRange(total: total, startFrame: 0,
                                                            frameCount: 0,
                                                            name: inURL.lastPathComponent)
                    var scenes: [Scene] = []
                    scenes.reserveCapacity(range.count)
                    for i in range {
                        scenes.append(Scene(loaded: try Parser.load(inURL, as: nil, frameIndex: i)))
                    }
                    let ext = outURL.pathExtension.lowercased()
                    guard let format = AnimationExportFormat(rawValue: ext) else {
                        throw CLIError.invalid("unsupported animation format: \(ext)")
                    }
                    try AnimationExporter.export(frames: scenes, camera: nil,
                                                 size: CGSize(width: 640, height: 480),
                                                 fps: fps, format: format, to: outURL)
                    return "exported animation -> \(outURL.path)"
                }

                commands["load"] = { args in
                    guard args.count == 1 else {
                        throw CLIError.invalid("load requires <input>")
                    }
                    let inURL = resolve(args[0])
                    let scene = Scene(loaded: try Parser.load(inURL, as: nil))
                    currentScene.value = scene
                    currentSourceURL = inURL
                    return "loaded \(args[0])"
                }

                commands["project-save"] = { args in
                    guard args.count == 1 else {
                        throw CLIError.invalid("project-save requires <output>")
                    }
                    guard let scene = currentScene.value else {
                        throw CLIError.invalid("project-save requires a loaded scene (run load first)")
                    }
                    let outURL = resolve(args[0])
                    if let source = currentSourceURL, App.sameFile(outURL, source) {
                        throw CLIError.invalid("project-save output aliases loaded source: \(source.path)")
                    }
                    try ProjectStore.save(scene, to: outURL)
                    return "saved project -> \(outURL.path)"
                }

                commands["project-load"] = { args in
                    guard args.count == 1 else {
                        throw CLIError.invalid("project-load requires <input>")
                    }
                    let scene = try ProjectStore.load(from: resolve(args[0]))
                    currentScene.value = scene
                    return "loaded project \(args[0])"
                }

                commands["plugins"] = { args in
                    if args.count == 1 {
                        let inURL = resolve(args[0])
                        currentScene.value = Scene(loaded: try Parser.load(inURL, as: nil))
                        currentSourceURL = inURL
                    }
                    var out = PluginRegistry.listText()
                        .split(separator: "\n", omittingEmptySubsequences: false)
                        .map(String.init)
                    if let scene = currentScene.value {
                        for (name, output) in PluginRegistry.runAll(scene: scene) {
                            out.append("\(name): \(output ?? "<unavailable>")")
                        }
                    }
                    return out.joined(separator: "\n")
                }

                let ctx = ScriptContext(
                    workingDirectory: workingDirectory,
                    onOutput: { print($0) },
                    commands: commands
                )
                try ScriptRunner.run(script: content, context: ctx)
            } catch {
                print("[mcrysden] script failed: \(error)")
                exit(EXIT_FAILURE)
            }
            NSApp.terminate(nil)
            return
        }
        // GUI path. Resolve which file to open: explicit CLI input always wins;
        // otherwise fall back to the stored lastOpenedURL (implicit reopen).
        // An `odoc` open event is delivered BEFORE this method, so when Finder
        // already handed us documents, do not additionally reopen the stored
        // lastOpenedURL (or add an empty window) on top of them.
        if didOpenFilesFromSystem, options.inputURL == nil { return }
        let (inputURL, isReopen) = Self.resolveLaunchURL(options: options)
        if let inURL = inputURL {
            do {
                // loadScene honors a saved animation frame by re-parsing it (the
                // saved frame becomes geometry, not just metadata).
                var kPathSampling = 20
                var (scene, camera, cameraBookmarks) = try Self.loadScene(
                    from: inURL,
                    format: options.format,
                    cliFrame: options.frame,
                    stateURL: options.stateURL,
                    kPathImportURL: options.kPathImportURL,
                    kPathSampling: &kPathSampling,
                    electronicFlags: ElectronicStructureFlags(bandPlot: options.bandPlot,
                                                             dosPlot: options.dosPlot,
                                                             bandSurf: options.bandSurf)
                )
                // Apply a --msaa override to the document scene in GUI mode. The
                // sidebar picker (Appearance > MSAA) writes the same field, so a CLI
                // override simply sets the initial value the user would otherwise pick
                // by hand. All explicit values (including 1 = Off) override a loaded
                // state's setting; nil (flag omitted) leaves the scene default intact.
                if let msaa = options.msaaSampleCount {
                    scene.msaaSampleCount = msaa
                }
                // Apply a --preset override to the scene's rendering quality.
                if let preset = options.preset {
                    preset.apply(to: &scene)
                }
                let wc = MainWindowController(scene: Scene())
                wc.electronicStructureFlags = ElectronicStructureFlags(bandPlot: options.bandPlot,
                                                                       dosPlot: options.dosPlot,
                                                                       bandSurf: options.bandSurf)
                windowRegistry.add(wc)
                wc.loadFile(
                    scene,
                    from: inURL,
                    format: options.format,
                    frameIndex: scene.currentFrame,
                    cameraBookmarks: cameraBookmarks
                )
                // kPathSampling is a UI-only preference, not a scene field, so it is not
                // restored by syncFromScene; apply the value decoded from state here.
                wc.state.kPathSampling = kPathSampling
                if let camera {
                    wc.camera = camera
                    wc.scene.camera = camera
                    // Sync the orthographic toggle from the RESTORED camera (not the
                    // scene.camera that syncFromScene already mirrored), else the
                    // next sidebar sync re-syncs projection from a stale flag.
                    wc.state.orthographic = !camera.perspective
                    wc.setNeedsRender()
                }
            } catch {
                print("[mcrysden] failed to open \(inURL.path): \(error)")
                if isReopen {
                    // An implicit reopen of a stale/missing file must not terminate
                    // the app. Drop the broken key and open an empty viewer so the
                    // user can continue instead of getting a blank launch on every run.
                    UserDefaults.standard.removeObject(forKey: Self.lastOpenedURLKey)
                    windowRegistry.add(MainWindowController(scene: Scene()))
                } else {
                    // Explicit CLI input the user asked for: report and exit.
                    exit(EXIT_FAILURE)
                }
            }
        } else {
            windowRegistry.add(MainWindowController(scene: Scene()))
        }
    }

    /// Test-only seam: add a window to the registry without going through the
    /// full menu action. Lets controller tests assert Window-menu contents.
    internal func testAddWindow(_ wc: MainWindowController) {
        windowRegistry.add(wc)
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
        // AppKit also turns plain command-line file arguments into an `odoc`
        // event. Those paths are already owned by `parseArguments` (which may
        // pair them with --frame/a force-format flag, or run a headless action
        // and exit), so opening them again here would double-load the document
        // -- and would pop a GUI window in the middle of a headless export.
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

/// Display-data flags for electronic-structure plots requested on the command
/// line: `--bands` (plot bands; interpolate a k-mesh along a route), `--dos`
/// (reconstruct the total DOS from a mesh), `--band-surf` (3D band-surface
/// plot near the Fermi level). Carried on the window controller so derived
/// data survives GUI re-parses (frame changes, revert).
struct ElectronicStructureFlags: Equatable {
    var bandPlot = false
    var dosPlot = false
    var bandSurf = false
}

extension App.CLIError: LocalizedError {
    var errorDescription: String? { description }
}

extension PngExportError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .noGPU: return "no Metal GPU is available"
        case .noTex: return "the requested export dimensions are invalid or unsupported"
        case .noCGImage: return "could not create the rendered image"
        case .noPNG: return "could not encode PNG data"
        case .noQueue, .noCommandBuffer: return "could not prepare the Metal export command"
        case .encodeFailed: return "Metal could not encode the export frame"
        case .commandBufferError(let error): return error?.localizedDescription ?? "Metal failed while rendering the export"
        }
    }
}

extension RasterExportError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .noGPU: return "no Metal GPU is available"
        case .noTex: return "the requested export dimensions are invalid or unsupported"
        case .noCGImage: return "could not create the rendered image"
        case .noContext: return "could not create the export graphics context"
        case .noData: return "could not write export data"
        case .unsupported: return "the requested export format is unsupported"
        case .noQueue, .noCommandBuffer: return "could not prepare the Metal export command"
        case .encodeFailed: return "Metal could not encode the export frame"
        case .commandBufferError(let error): return error?.localizedDescription ?? "Metal failed while rendering the export"
        }
    }
}
