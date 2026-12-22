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

    /// Present a save panel and write the structure in the chosen format.
    func exportStructure(_ format: StructureExportFormat) {
        guard !scene.atoms.isEmpty || format == .crystalNew else {
            state.setStructureEditStatus("No atoms to export.")
            return
        }
        let panel = NSSavePanel()
        let base = scene.title.isEmpty ? "structure" : scene.title
        panel.nameFieldStringValue = "\(base).\(format.fileExtension)"
        panel.allowedContentTypes = [UTType(filenameExtension: format.fileExtension) ?? .plainText]
        panel.canCreateDirectories = true
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            self.exportStructure(format, to: url)
        }
    }

    /// Write the structure in `format` directly to `url` (used by the File menu).
    func exportStructure(_ format: StructureExportFormat, to url: URL) {
        do {
            try App.validateGUIWriteDestination(url, source: sourceURL)
            let text = try structureExportText(format)
            try text.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Structure Export Failed"
            alert.informativeText = (error as? LocalizedError)?.errorDescription
                ?? error.localizedDescription
            alert.addButton(withTitle: "OK")
            alert.beginSheetModal(for: window)
        }
    }

    /// File > Print… — render the currently visible layer (Metal scene or graph)
    /// through PrintSupport and run a print operation sheet on the main window.
    @objc func printDocument(_ sender: Any?) {
        // All AppKit work (panel, image views) must happen on the main thread.
        guard Thread.isMainThread else {
            print("[mcrysden] printDocument called off main thread — ignoring.")
            return
        }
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
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Print Failed"
            alert.informativeText = (error as? LocalizedError)?.errorDescription
                ?? error.localizedDescription
            alert.addButton(withTitle: "OK")
            alert.beginSheetModal(for: window)
            return
        }
        let view = NSImageView(frame: NSRect(origin: .zero, size: pageRect.size))
        view.image = nsImage
        let operation = NSPrintOperation(view: view, printInfo: printInfo)
        operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }

    /// Build the renderer options for the layer currently visible in the viewport.
    /// Coordination data is only exportable while a complete, current analysis is
    /// installed for the displayed atom ordering.
    internal var currentRenderExportOptions: RenderExportOptions {
        let metalCanvasVisible = !canvas.isHidden
        let labels = metalCanvasVisible ? labelOverlay.labels.filter(\.isExportable) : []
        return makeRenderExportOptions(labels: labels, metalCanvasVisible: metalCanvasVisible)
    }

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
        let viewport = SIMD2<Float>(Float(validated.width), Float(validated.height))
        let labels = persistentLabels(viewport: viewport, camera: renderCamera())
        return makeRenderExportOptions(labels: labels, metalCanvasVisible: true)
    }

    /// Export the layer currently displayed in the viewport. Graph and color-plane
    /// payloads hidden by the view state must not supersede the Metal canvas.
    @MainActor
    @discardableResult
    internal func exportCurrentView(to url: URL, size: CGSize, options: ExportOptions? = nil) throws -> CGImage {
        let renderOptions = try exportRenderOptions(for: size)
        var visibleScene = scene
        if linkedGraphs.isHidden || !linkedGraphs.dosPresent { visibleScene.densityOfStates = nil }
        if linkedGraphs.isHidden || !linkedGraphs.bandPresent { visibleScene.bandStructure = nil }
        if bandSurfaceView.isHidden || !scene.showBandSurface { visibleScene.bandSurface = nil }
        if !bandSurfaceView.isHidden, scene.showBandSurface {
            visibleScene.bandSurfaceOrientation = BandSurfaceOrientation(
                azimuthDegrees: bandSurfaceView.azimuthDegrees,
                elevationDegrees: bandSurfaceView.elevationDegrees)
        }
        // The color plane is now drawn by the renderer in the Metal scene, so the
        // exported scene keeps grid2D intact (the renderer gates on showColorPlane).
        // Apply export options: if the caller passes explicit options, use them;
        // otherwise render with the scene's own background (preserving gradients).
        if let options {
            // Apply background override to the scene copy for ALL export paths
            // (graph, vector, and Metal) so background/transparency settings are
            // honored uniformly.
            if !options.isTransparent {
                visibleScene.background = options.backgroundHex
                visibleScene.backgroundType = .solid
            }
            return try App.exportScene(visibleScene, camera: camera, to: url, size: size,
                                       options: renderOptions, exportOptions: options)
        }
        return try App.exportScene(visibleScene, camera: camera, to: url, size: size,
                                   options: renderOptions)
    }
}
