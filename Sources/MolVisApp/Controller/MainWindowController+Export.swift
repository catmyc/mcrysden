import AppKit
import MetalKit
import simd
import SwiftUI
import UniformTypeIdentifiers

/// Structure, image and print export.
extension MainWindowController {
    /// Serialize the current scene to the given export format (used by tests).
    func structureExportText(_ format: StructureExportFormat) throws -> String {
        try StructureWriter.write(scene, as: format)
    }

    /// Asks for a file, and offers the other formats next to `format`.
    func askAndExportStructure(_ format: StructureExportFormat = .xsf) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = documentName
        let formats = FormatMenu(in: panel, selecting: format)
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            exportStructure(formats.format, to: url)
        }
    }

    // MARK: Images

    @MainActor
    func askAndExportImage() {
        suggestImageOptions()
        let options = NSHostingView(rootView: ExportOptionsView(options: imageOptions)
            .frame(width: 380, height: 290))
        let panel = NSSavePanel()
        panel.nameFieldStringValue = documentName
        let formats = FormatMenu<ImageFormat>(in: panel, selecting: .png, options: options)
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            // Take over a number that is still being typed: SwiftUI does that with its next layout.
            panel.makeFirstResponder(nil)
            options.layoutSubtreeIfNeeded()
            withExtendedLifetime(formats) { self.exportImage(to: url) }
        }
    }

    /// Starts with the size and the background of the window. A size that the user has entered
    /// stays, for a series of images.
    func suggestImageOptions() {
        let size = viewport.bounds.size
        let entered = SIMD2(imageOptions.width, imageOptions.height)
        if entered == suggestedImageSize {
            suggestedImageSize = SIMD2(Int(size.width), Int(size.height))
            imageOptions.width = suggestedImageSize.x
            imageOptions.height = suggestedImageSize.y
        }
        if let background = NSColor(hex: scene.background) { imageOptions.backgroundColor = background }
    }

    @MainActor
    private func exportImage(to url: URL) {
        do {
            try imageOptions.validate()
            try App.validateGUIWriteDestination(url, source: sourceURL)
            try exportCurrentView(to: url, size: CGSize(width: imageOptions.width, height: imageOptions.height),
                                  options: imageOptions)
        } catch {
            return presentError(error, title: "The image could not be exported")
        }
        confirm("Exported \(url.lastPathComponent).")
    }

    /// Puts the view on the pasteboard, as large as it is in the window.
    @MainActor
    func copyImage() {
        let size = viewport.bounds.size
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: file) }
        do {
            let image = try exportCurrentView(to: file, size: size)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([NSImage(cgImage: image, size: size)])
        } catch {
            return presentError(error, title: "The image could not be copied")
        }
        confirm("Copied the image.")
    }

    func exportStructure(_ format: StructureExportFormat, to url: URL) {
        do {
            try App.validateGUIWriteDestination(url, source: sourceURL)
            let text = try structureExportText(format)
            try text.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            return presentError(error, title: "The structure could not be exported")
        }
        confirm("Exported \(url.lastPathComponent).")
    }

    /// File > Print… — render the currently visible layer (Metal scene or graph)
    /// through PrintSupport and run a print operation sheet on the main window.
    @objc func printDocument(_ sender: Any?) {
        let printInfo = NSPrintInfo.shared
        let pageRect = PrintSupport.pageRect(for: printInfo)
        // Print renders at scale (px/pt) — compute pixel dimensions first so the
        // label projection viewport matches the render target exactly.
        // renderMetalScene asserts pixelViewport == pixel dimensions in debug.
        let pixelDimensions = try? PrintSupport.pixelDimensions(for: pageRect)
        let pixelViewport = SIMD2<Float>(Float(pixelDimensions?.width ?? Int(pageRect.width)),
                                         Float(pixelDimensions?.height ?? Int(pageRect.height)))
        let nsImage: NSImage
        do {
            // Graph branches guard on the payload so an empty/hidden graph view
            // does not supersede the Metal canvas. When the linked container is
            // visible, print it so both panels (or the single present one) render.
            if !bandSurfaceView.isHidden, let surface = scene.bandSurface {
                let printView = BandSurfaceView(frame: NSRect(origin: .zero, size: pageRect.size))
                printView.bandSurface = surface
                printView.azimuthDegrees = bandSurfaceView.azimuthDegrees
                printView.elevationDegrees = bandSurfaceView.elevationDegrees
                printView.exportBackground = .white
                nsImage = try PrintSupport.renderGraph(printView, pageRect: pageRect)
            } else if !linkedGraphs.isHidden {
                let printView = LinkedGraphsView(
                    frame: NSRect(origin: .zero, size: pageRect.size),
                    bandView: BandGrapherView(frame: .zero),
                    dosView: DOSGrapherView(frame: .zero),
                    band: scene.bandStructure, dos: scene.densityOfStates,
                    bandPresent: linkedGraphs.bandPresent, dosPresent: linkedGraphs.dosPresent)
                printView.energies = linkedGraphs.energies
                printView.exportBackground = .white
                nsImage = try PrintSupport.renderGraph(printView, pageRect: pageRect)
            } else {
                // Project labels for the PIXEL viewport (not points) so they land
                // at the correct position in the print-resolution image.
                let labels = persistentLabels(viewport: pixelViewport, camera: renderCamera())
                nsImage = try PrintSupport.renderMetalScene(scene: scene, camera: renderCamera(),
                                                            labels: labels, pixelViewport: pixelViewport,
                                                            pageRect: pageRect)
            }
        } catch {
            presentError(error, title: "The view could not be printed")
            return
        }
        let view = NSImageView(frame: NSRect(origin: .zero, size: pageRect.size))
        view.image = nsImage
        let operation = NSPrintOperation(view: view, printInfo: printInfo)
        operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }

    /// Coordination data is only exportable while a complete, current analysis is
    /// installed for the displayed atom ordering.
    func makeRenderExportOptions(labels: [LabelOverlayView.Label],
                                         metalCanvasVisible: Bool) -> RenderExportOptions {
        let exportCoordinationNumbers = metalCanvasVisible
            && state.coordinationAnalysisAvailable
            && coordinationAnalysis != nil
            && installedCoordinationNumbers.count == scene.atoms.count
            ? installedCoordinationNumbers : []
        let selectedRouteNode = metalCanvasVisible && scene.isCrystal && scene.showBrillouinZone
            ? (selectedRouteNodeIndex ?? renderer?.selectedKPathNode).flatMap { index in
                let renderedCount = min(scene.kPathPoints.count, 1024)
                return index >= 0 && index < renderedCount ? index : nil
            }
            : nil
        // Displacement arrows export only when the Metal canvas is visible,
        // a comparison result is installed, and the user has toggled arrows
        // on — and only when the computed arrow list is actually nonempty.
        let arrows: [(start: SIMD3<Float>, vector: SIMD3<Float>)]
        let showArrows: Bool
        if metalCanvasVisible && state.showComparisonArrows && comparisonResult != nil {
            let computed = currentDisplacementArrows()
            arrows = computed
            showArrows = !computed.isEmpty
        } else {
            arrows = []
            showArrows = false
        }
        return RenderExportOptions(labels: labels,
                                   showBZLandmarks: metalCanvasVisible && state.editKPathOnBZ && scene.isCrystal,
                                   coordinationNumbers: exportCoordinationNumbers,
                                   showCoordinationColors: metalCanvasVisible
                                       && !exportCoordinationNumbers.isEmpty
                                       && state.showCoordinationColors,
                                   selectedKPathNode: selectedRouteNode,
                                   displacementArrows: arrows,
                                   showDisplacementArrows: showArrows)
    }

    /// Build the renderer's displacement arrows from the active comparison and
    /// the current scene atom positions, independent of any live renderer.
    /// Mirrors `updateDisplacementArrows()` so export can compute arrows even
    /// when the live renderer is unavailable.
    func currentDisplacementArrows() -> [(start: SIMD3<Float>, vector: SIMD3<Float>)] {
        guard let result = comparisonResult else { return [] }
        let atoms = scene.atoms
        return result.matches.compactMap { match in
            guard match.sourceIndex >= 0, match.sourceIndex < atoms.count else { return nil }
            let start = atoms[match.sourceIndex].coord
            guard start.isFinite, match.displacement.isFinite else { return nil }
            return (start: start, vector: match.displacement)
        }
    }

    /// Build export options with labels projected for the requested output size,
    /// rather than reusing positions from the live canvas.
    internal func exportRenderOptions(for size: CGSize) throws -> RenderExportOptions {
        let validated = try App.validatedExportSize(size)
        let metalCanvasVisible = !canvas.isHidden
        guard metalCanvasVisible else {
            return makeRenderExportOptions(labels: [], metalCanvasVisible: false)
        }
        // App.validatedExportSize bounds the dimensions before these conversions;
        // the resulting Int values are finite and safely representable as Float.
        let size = CGSize(width: validated.width, height: validated.height)
        // In a large image, text and lines are as large next to the structure as in the window. In a
        // small one they keep their size, or nobody could read them.
        let shown = min(canvas.bounds.width, canvas.bounds.height)
        let scale = shown > 1 ? max(1, min(size.width, size.height) / shown) : 1
        let viewport = SIMD2<Float>(Float(size.width / scale), Float(size.height / scale))
        let labels = persistentLabels(viewport: viewport, camera: renderCamera())
        var options = makeRenderExportOptions(labels: labels, metalCanvasVisible: true)
        options.scale = scale
        return options
    }

    /// Export the layer currently displayed in the viewport. Graph and color-plane
    /// payloads hidden by the view state must not supersede the Metal canvas.
    @MainActor
    @discardableResult
    internal func exportCurrentView(to url: URL, size: CGSize, options: ExportOptions? = nil) throws -> CGImage {
        var renderOptions = try exportRenderOptions(for: size)
        var visibleScene = scene
        if linkedGraphs.isHidden || !linkedGraphs.dosPresent { visibleScene.densityOfStates = nil }
        if linkedGraphs.isHidden || !linkedGraphs.bandPresent { visibleScene.bandStructure = nil }
        if bandSurfaceView.isHidden || !scene.showBandSurface { visibleScene.bandSurface = nil }
        if !bandSurfaceView.isHidden, scene.showBandSurface {
            visibleScene.bandSurfaceOrientation = BandSurfaceOrientation(
                azimuthDegrees: bandSurfaceView.azimuthDegrees,
                elevationDegrees: bandSurfaceView.elevationDegrees)
        }
        // The renderer draws a color plane in the Metal scene, so the export does the same.
        // Apply export options: if the caller passes explicit options, use them;
        // otherwise render with the scene's own background (preserving gradients).
        if let options {
            // The colour the panel starts with stands for the background of the scene, which can
            // also be a gradient or a picture. Only another colour replaces it.
            let sceneColor = ExportOptions(backgroundHex: scene.background, transparent: false).backgroundHex
            if !options.isTransparent, options.backgroundHex == sceneColor {
                renderOptions.msaaSampleCount = options.msaaSampleCount ?? renderOptions.msaaSampleCount
                return try App.exportScene(visibleScene, camera: camera, to: url, size: size, options: renderOptions)
            }
            // Apply background override to the scene copy for ALL export paths
            // (graph, vector, and Metal) so background/transparency settings are
            // honored uniformly.
            if !options.isTransparent {
                visibleScene.background = options.backgroundHex
                visibleScene.backgroundType = .solid
            }
            return try App.exportScene(visibleScene, camera: camera, to: url, size: size,
                                       options: renderOptions, exportOptions: options,
                                       energies: linkedGraphs.energies, drawsPlaneInScene: true)
        }
        return try App.exportScene(visibleScene, camera: camera, to: url, size: size, options: renderOptions,
                                   energies: linkedGraphs.energies, drawsPlaneInScene: true)
    }
}
