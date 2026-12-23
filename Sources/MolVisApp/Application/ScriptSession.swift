import CoreGraphics
import Foundation

/// The commands of a `--script` file, and the structure they share.
final class ScriptSession {
    private static let maxScriptSize = 16 * 1024 * 1024

    /// Relative paths in a script start here.
    private let folder: URL
    private var scene: Scene?
    /// The file behind `scene`, which a saved project must not replace.
    private var sourceURL: URL?

    init(folder: URL) { self.folder = folder }

    @MainActor
    func run(_ url: URL) throws {
        let script = try readCappedText(url, cap: Self.maxScriptSize)
        if XcrysdenScript.isOne(url, script) { return try runXcrysdenScript(script, path: url.path) }
        let context = ScriptContext(workingDirectory: folder, onOutput: { print($0) },
                                    commands: commands.mapValues(Self.explainingFailures))
        _ = try ScriptRunner.run(script: script, context: context)
    }

    /// Runs commands of XCrySDen. They are checked first, so a script never stops half way
    /// because of a command that is not supported.
    @MainActor
    private func runXcrysdenScript(_ text: String, path: String) throws {
        let script = try XcrysdenScript(text, path: path, folder: folder)
        if let message = script.skippedMessage { Console.error("warning: \(message)") }
        _ = try script.run(on: nil) { document, output in
            if let source = document.sourceURL {
                try App.validateExportDestination(output, input: source, state: nil)
            }
            let (scene, size) = (document.scene, script.pictureSize)
            let labels = SceneLabels.forPicture(of: scene, camera: scene.camera, size: size)
            try App.exportScene(scene, camera: scene.camera, to: output, size: size,
                                options: RenderExportOptions(labels: labels), drawsPlaneInScene: true)
            print("saved \(output.path)")
        }
    }

    private typealias Command = ([String]) throws -> String

    private var commands: [String: Command] {
        ["echo": { $0.joined(separator: " ") },
         "convert": convert,
         "export-anim": exportAnimation,
         "load": load,
         "project-save": saveProject,
         "project-load": loadProject,
         "plugins": runPlugins]
    }

    /// `ScriptRunner` reports `localizedDescription`, which is empty of meaning for an error that
    /// only describes itself, such as one from a parser. Pass the reason on as text.
    private static func explainingFailures(of command: @escaping Command) -> Command {
        { arguments in
            do {
                return try command(arguments)
            } catch let error as ParseError {
                throw App.CLIError.invalid(error.description)
            }
        }
    }

    private func resolve(_ path: String) -> URL {
        ScriptRunner.resolvePath(path, workingDirectory: folder)
    }

    private func require(_ condition: Bool, _ message: String) throws {
        guard condition else { throw App.CLIError.invalid(message) }
    }

    private func open(_ url: URL) throws {
        scene = Scene(loaded: try Parser.load(url, as: nil))
        sourceURL = url
    }

    // MARK: - Commands

    private func convert(_ arguments: [String]) throws -> String {
        try require(arguments.count == 2, "convert requires <input> <output>")
        let input = resolve(arguments[0]), output = resolve(arguments[1])
        try require(!App.sameFile(input, output), "output aliases input")
        try Converter.convert(url: input, to: output, forcedFormat: nil)
        return "converted \(input.path) -> \(output.path)"
    }

    private func exportAnimation(_ arguments: [String]) throws -> String {
        try require((2...3).contains(arguments.count), "export-anim requires <input> <output> [fps]")
        let input = resolve(arguments[0]), output = resolve(arguments[1])
        let fps = arguments.count == 3 ? (Int(arguments[2]) ?? -1) : 10
        try require((1...600).contains(fps), "export-anim fps must be in 1...600")
        try require(!App.sameFile(input, output), "output aliases input")
        let range = try App.animationFrameRange(total: max(1, Parser.frameCount(input, as: nil)),
                                                startFrame: 0, frameCount: 0, name: input.lastPathComponent)
        let frames = try range.map { Scene(loaded: try Parser.load(input, as: nil, frameIndex: $0)) }
        let type = output.pathExtension.lowercased()
        guard let format = AnimationExportFormat(rawValue: type) else {
            throw App.CLIError.invalid("unsupported animation format: \(type)")
        }
        try AnimationExporter.export(frames: frames, camera: nil, size: CGSize(width: 640, height: 480),
                                     fps: fps, format: format, to: output)
        return "exported animation -> \(output.path)"
    }

    private func load(_ arguments: [String]) throws -> String {
        try require(arguments.count == 1, "load requires <input>")
        try open(resolve(arguments[0]))
        return "loaded \(arguments[0])"
    }

    private func saveProject(_ arguments: [String]) throws -> String {
        try require(arguments.count == 1, "project-save requires <output>")
        guard let scene else {
            throw App.CLIError.invalid("project-save requires a loaded scene (run load first)")
        }
        let output = resolve(arguments[0])
        if let source = sourceURL, App.sameFile(output, source) {
            throw App.CLIError.invalid("project-save output aliases loaded source: \(source.path)")
        }
        try ProjectStore.save(scene, to: output)
        return "saved project -> \(output.path)"
    }

    private func loadProject(_ arguments: [String]) throws -> String {
        try require(arguments.count == 1, "project-load requires <input>")
        scene = try ProjectStore.load(from: resolve(arguments[0]))
        return "loaded project \(arguments[0])"
    }

    private func runPlugins(_ arguments: [String]) throws -> String {
        if arguments.count == 1 { try open(resolve(arguments[0])) }
        var lines = [PluginRegistry.listText()]
        if let scene {
            lines += PluginRegistry.runAll(scene: scene).map { "\($0.name): \($0.output ?? "<unavailable>")" }
        }
        return lines.joined(separator: "\n")
    }
}
