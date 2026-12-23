import CoreGraphics
import Foundation

/// Runs the actions that need no window.
struct HeadlessRunner {
    private static let imageSize = CGSize(width: 800, height: 800)
    private static let animationSize = CGSize(width: 640, height: 480)

    let options: App.LaunchOptions

    /// Runs one action and returns the exit status of the process.
    @MainActor
    func run(_ action: HeadlessAction) -> Int32 {
        do {
            switch action {
            case .export(let input, let output): try exportImage(of: input, to: output)
            case .convert(let input, let output): try convert(input, to: output)
            case .convertAll(let input, let output): try convertFolder(input, to: output)
            case .exportAnimation(let input, let output): try exportAnimation(of: input, to: output)
            case .script(let url): try ScriptSession(folder: url.deletingLastPathComponent()).run(url)
            }
            return EXIT_SUCCESS
        } catch {
            Console.error("\(action.name) failed: \(error)")
            return EXIT_FAILURE
        }
    }

    @MainActor
    private func exportImage(of input: URL, to output: URL) throws {
        try App.validateExportDestination(output, input: input, state: options.stateURL)
        var document = try App.loadDocument(input, options: options)
        options.preset?.apply(to: &document.scene)
        // nil keeps the sample count of the scene; any value, also 1 (off), replaces it.
        let renderOptions = RenderExportOptions(msaaSampleCount: options.msaaSampleCount)
        try App.exportScene(document.scene, camera: document.camera, to: output,
                            size: Self.imageSize, options: renderOptions)
    }

    private func convert(_ input: URL, to output: URL) throws {
        try Converter.convert(url: input, to: output, forcedFormat: options.format,
                              frameIndex: max(0, options.frame))
    }

    private func convertFolder(_ input: URL, to output: URL) throws {
        let count = try Converter.convertAll(inputDirectory: input, outputDirectory: output,
                                             targetFormat: options.convertFormat ?? .xsf,
                                             forcedFormat: options.format)
        Console.result("converted \(count) file(s) to \(output.path)")
    }

    @MainActor
    private func exportAnimation(of input: URL, to output: URL) throws {
        try App.validateExportDestination(output, input: input, state: options.stateURL)
        // The reference carries what the user saved: appearance, supercell, slab, camera, frame.
        let reference = try App.loadDocument(input, options: options)
        let range = try App.animationFrameRange(
            total: max(1, Parser.frameCount(input, as: options.format)),
            startFrame: options.frame >= 0 ? options.frame : reference.scene.currentFrame,
            frameCount: options.animFrameCount,
            name: input.lastPathComponent)
        let frames = try range.map { try frame($0, of: input, dressedAs: reference.scene) }
        let format = AnimationExportFormat(rawValue: output.pathExtension.lowercased()) ?? .apng
        try AnimationExporter.export(frames: frames, camera: reference.camera,
                                     size: options.animSize ?? Self.animationSize,
                                     fps: options.animFPS, format: format, to: output)
    }

    private func frame(_ index: Int, of input: URL, dressedAs reference: Scene) throws -> Scene {
        var scene = Scene(loaded: try Parser.load(input, as: options.format, frameIndex: index))
        if reference.superCell.total > 1 { scene = scene.widenSuperCell(reference.superCell) }
        if let slab = reference.slab { scene = scene.applySlab(slab) }
        scene.adoptAppearance(from: reference)
        options.preset?.apply(to: &scene)
        if let samples = options.msaaSampleCount { scene.msaaSampleCount = samples }
        return scene
    }
}
