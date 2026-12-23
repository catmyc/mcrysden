import AppKit
import simd

/// The window itself: its layout, title and life cycle, and which layer the viewport shows.
extension MainWindowController {
    func installWindow() {
        window.delegate = self
        window.toolbar = viewerToolbar.toolbar
        window.registerForDraggedTypes([.fileURL])
        window.onKey = { [weak self] event in self?.handleKey(event) ?? false }
        installOverlays()
        shell.settle()
    }

    /// Puts the start page, the details, the messages and the status bar around the viewport.
    private func installOverlays() {
        shell.stage.setCover(WelcomeView(
            model: shell.model, recentFiles: RecentFiles.urls,
            chooseFile: { NSApp.sendAction(#selector(App.openDocument(_:)), to: nil, from: nil) },
            open: { [weak self] url in self?.open(url) }))
        let panel = SelectionPanel(model: shell.model,
                                   copy: { [weak self] in self?.copySelection() },
                                   clear: { [weak self] in self?.clearSelection() })
        shell.stage.addOverlay(NoticeStack(model: shell.model))
        shell.stage.addOverlay(panel)
        shell.stage.addBar(PlaybackBar(state: state))
        shell.stage.addBar(StatusBar(model: shell.model, state: state))
    }

    /// Esc goes back one step. The other keys play the animation, if there is one.
    private func handleKey(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift]) else { return false }
        if event.keyCode == 53 { return clearSelection() }
        guard state.frameCount > 1 else { return false }
        if event.charactersIgnoringModifiers == " " {
            state.isPlaying.toggle()
            return true
        }
        switch event.specialKey {
        case .leftArrow: seekToFrame(state.frameIndex - 1)
        case .rightArrow: seekToFrame(state.frameIndex + 1)
        case .home: seekToFrame(0)
        case .end: seekToFrame(state.frameCount - 1)
        default: return false
        }
        return true
    }

    /// The layers are siblings: hiding the canvas must not hide the plot in front of it.
    func installViewport() {
        // A plot fills the whole area it is asked to redraw, which can reach under the toolbar.
        viewport.clipsToBounds = true
        for layer in [canvas, bandSurfaceView, linkedGraphs] {
            layer.frame = viewport.bounds
            layer.autoresizingMask = [.width, .height]
            viewport.addSubview(layer)
        }
        bandSurfaceView.isHidden = true
        linkedGraphs.isHidden = true
        labelOverlay.frame = canvas.bounds
        labelOverlay.autoresizingMask = [.width, .height]
        canvas.addSubview(labelOverlay)
        canvas.delegate = renderer
        canvas.world = self
        xrdGrapher.autoresizingMask = [.width, .height]
    }

    /// Shows the window where the last one was, or a step away from `neighbour`.
    func present(near neighbour: NSWindow? = nil) {
        viewerToolbar.toolbar.autosavesConfiguration = true
        shell.rememberSidebarWidth()
        window.place(near: neighbour)
        window.makeKeyAndOrderFront(nil)
    }

    /// Called after the displayed document changes: a file was opened, reverted,
    /// edited, or another frame was shown. Refreshes window chrome only, so it
    /// must not write to `state` or `scene`.
    func documentDidChange() {
        window.title = documentURL?.lastPathComponent ?? "mcrysden"
        window.representedURL = documentURL
        window.subtitle = DocumentSubtitle.text(for: state.structureSummary)
        shell.stage.isCovered = !hasDocument
        refreshShell()
    }

    /// Brings the details, the status line and the toolbar in step with the scene. It runs with
    /// every redraw, so it writes only what has changed.
    func refreshShell() {
        let readout = SelectionReadout(scene, analysis: state.coordinationEnabled ? coordinationAnalysis : nil,
                                       coordinationNumbers: installedCoordinationNumbers)
        if shell.model.readout != readout { shell.model.readout = readout }
        let status = StatusLine(situation(with: readout))
        if shell.model.status != status { shell.model.status = status }
        shell.model.bondProblem = scene.bondProblem
        viewerToolbar.update(style: scene.displayMode, isOrthographic: state.orthographic,
                             measuring: scene.measurementMode)
    }

    private func situation(with readout: SelectionReadout?) -> StatusLine.Situation {
        StatusLine.Situation(
            openingFile: shell.model.openingFile,
            isEmpty: !hasDocument,
            isEditingKPath: state.editKPathOnBZ && scene.isCrystal,
            plot: visiblePlot,
            mode: scene.measurementMode,
            atomCount: scene.atoms.count,
            selectedCount: readout?.selectedCount ?? 0,
            selectedNames: readout?.atoms.prefix(4).map(\.name) ?? [],
            result: readout?.measurement?.value)
    }

    var hasDocument: Bool { documentURL != nil || !scene.atoms.isEmpty }

    private var visiblePlot: StatusLine.Plot? {
        if !bandSurfaceView.isHidden { return .bandSurface }
        guard !linkedGraphs.isHidden else { return nil }
        if linkedGraphs.bandPresent && linkedGraphs.dosPresent { return .bandsAndDensity }
        return linkedGraphs.dosPresent ? .density : .bands
    }

    /// Make the sidebar visible if the user has hidden it.
    func revealInspector() { shell.showSidebar() }

    /// Build the Forces sidebar readout from scene.forceSet (total force, total
    /// energy, number of iterations, optional stress). Returns a placeholder when
    /// no forceSet is present (the sidebar section is hidden then, so unused).
    func buildForceSummary() -> String {
        guard let fs = scene.forceSet else { return "" }
        var lines: [String] = []
        // totalForce/totalEnergy are optional: a parsed value (even ~0) shows the number; nil shows
        // "—" so the readout never presents an absent measurement as a physical zero (P2 fix).
        if let tf = fs.totalForce {
            lines.append(String(format: "Total force: %.5f eV/Å", tf))
        } else {
            lines.append("Total force: —")
        }
        if let te = fs.totalEnergy {
            lines.append(String(format: "Total energy: %.5f eV", te))
        } else {
            lines.append("Total energy: —")
        }
        lines.append("Iterations: \(fs.nIterations)")
        if let s = fs.stress {
            lines.append(String(format: "Stress (Ry/Bohr³): %.4f %.4f %.4f", s[0].x, s[0].y, s[0].z))
            lines.append(String(format: "                  %.4f %.4f %.4f", s[1].x, s[1].y, s[1].z))
            lines.append(String(format: "                  %.4f %.4f %.4f", s[2].x, s[2].y, s[2].z))
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - NSWindowDelegate

    /// An edit made in the atom table can be undone while its window is in front.
    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { self.window.undoManager }

    func windowDidMove(_ notification: Notification) { window.rememberFrame() }

    func windowDidResize(_ notification: Notification) { window.rememberFrame() }

    /// Ends everything that belongs to the window. Its auxiliary windows close too: left open,
    /// they would show a document that is gone and keep the app running.
    func windowWillClose(_ notification: Notification) {
        guard (notification.object as? NSWindow) == window else { return }
        stopFileWatching()
        cancelBackgroundWork()
        loadGeneration += 1
        auxiliaryWindows.forEach { $0.close() }
        owner?.viewerDidClose(self)
    }

    private var auxiliaryWindows: [NSWindow] {
        [atomTableWindow, neighborTableWindow, polyhedronTableWindow,
         comparisonWindow, xrdWindow, framePlotsWindow].compactMap { $0 }
    }

    func owns(_ window: NSWindow) -> Bool { window == self.window || auxiliaryWindows.contains(window) }

    /// Stops every computation that would report to this window.
    func cancelBackgroundWork() {
        live.cancelAll()                // playback, animation data and the symmetry search
        cancelCoordinationRequest()     // includes the distribution analysis
        cancelPolyhedronRequest()
        cancelComparisonRequestOnly()
        cancelXRDRequest()
        coordinationGeneration += 1
        distributionGeneration += 1
        xrdGeneration += 1
    }

    /// Select exactly one viewport layer. Keeping the graph views as siblings of
    /// Metal avoids overlapping plots and avoids hiding a graph with its parent.
    func updateContentVisibility() {
        // k-path edit mode needs the Metal canvas (the BZ is rendered there); suppress
        // every graph sibling so the editor is usable even on a crystal that also
        // carries band/DOS/grid data. Exiting edit mode falls through to the normal
        // precedence below.
        // The color plane now lives in the Metal scene (drawn as a textured quad by
        // the renderer), so it no longer swaps the canvas — the canvas stays visible
        // and the plane composites with the structure via depth testing.
        let editingReciprocal = state.editKPathOnBZ && scene.isCrystal
        let hasDOS = scene.densityOfStates != nil
        let hasBands = scene.bandStructure != nil
        let showSurface = !editingReciprocal && scene.showBandSurface && scene.bandSurface != nil
        bandSurfaceView.isHidden = !showSurface
        let showGraphs = !editingReciprocal && !showSurface && (hasDOS || hasBands)
        linkedGraphs.isHidden = !showGraphs
        if showGraphs {
            linkedGraphs.bandPresent = hasBands
            linkedGraphs.dosPresent = hasDOS
            linkedGraphs.needsDisplay = true
        }
        // Canvas yields to graphs and the band surface (band surface wins).
        canvas.isHidden = editingReciprocal ? false : (showGraphs || showSurface)
    }
}

/// The line under the window title, such as "TiO₂ · 6 atoms · P4₂/mnm (136)".
enum DocumentSubtitle {
    static func text(for summary: StructureSummary?) -> String {
        guard let summary else { return "" }
        var parts = [formula(summary.formula)]
        parts.append(summary.atomCount == 1 ? "1 atom" : "\(summary.atomCount) atoms")
        if let symbol = summary.spaceGroupSymbol, let number = summary.spaceGroupNumber {
            parts.append("\(symbol) (\(number))")
        }
        return parts.joined(separator: " · ")
    }

    /// Writes the counts in a formula as subscripts.
    static func formula(_ text: String) -> String {
        let subscripts = Array("₀₁₂₃₄₅₆₇₈₉")
        return String(text.map { character in
            guard character.isASCII, let digit = character.wholeNumberValue else { return character }
            return subscripts[digit]
        })
    }
}
