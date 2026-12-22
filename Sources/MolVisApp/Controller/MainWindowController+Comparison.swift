import AppKit
import MetalKit
import simd
import SwiftUI
import UniformTypeIdentifiers

/// Two-structure comparison lifecycle.
extension MainWindowController {
    /// Present an open panel to choose a reference structure, then load it and
    /// compare it against the currently displayed atoms off the main thread.
    /// The synchronous `loadComparisonReference(from:)` seam is preserved for
    /// tests and programmatic use sites.
    func chooseComparisonReference() {
        let panel = NSOpenPanel()
        panel.title = "Choose Reference Structure"
        panel.message = "Compare the displayed structure against a reference file."
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        let contentTypes = App.openPanelExtensions.compactMap { UTType(filenameExtension: $0) }
        if !contentTypes.isEmpty {
            panel.allowedContentTypes = contentTypes
        }
        panel.beginSheetModal(for: window) { [weak self] result in
            guard let self, result == .OK, let url = panel.url else { return }
            self.startComparison(from: url)
        }
    }

    /// Parse + compare off the main thread with generation/cancellation
    /// guarding. A stale completion after a clear / new request / window close
    /// / geometry change never installs. Uses `LoadedScene.atoms` directly —
    /// no `Scene` or symmetry analysis is constructed for the reference.
    ///
    /// All mutable controller state (generation, token identity) is captured
    /// as local lets BEFORE the background block, and the main-thread
    /// completion checks only against those captures — never reading
    /// mutable state off-main.
    func startComparison(from url: URL) {
        // Cancel any prior work and clear stale arrows/result before showing
        // the Calculating state. Suppress the geometry-path render (a fresh
        // result will render on install), but request ONE immediate render so
        // the previously drawn arrows/readouts are erased right away instead
        // of persisting on screen for the duration of the parse/compare.
        invalidateComparisonRequest(render: false)
        comparisonGeneration += 1
        let generation = comparisonGeneration
        let token = CoordinationCancellationToken()
        comparisonCancellationToken = token
        state.comparisonCalculating = true
        state.comparisonStatusText = "Calculating…"
        setNeedsRender()

        let sourceAtoms = scene.atoms
        // Use the effective widened coordination cell so a supercell
        // expansion matches against the displayed periodic images rather than
        // the base cell.
        let sourceCell = effectiveCoordinationCell(for: scene)
        let periodicDim = scene.periodicDim
        let title = url.lastPathComponent

        let work = DispatchWorkItem {
            // Background work reads ONLY captured locals — never self or
            // mutable instance state. No strong reference to the controller.
            guard !token.isCancelled() else { return }
            do {
                let loaded = try Parser.load(url)
                let targetAtoms = loaded.atoms
                guard !targetAtoms.isEmpty else {
                    throw ParseError.parse(path: url.path, line: 0,
                                           reason: "reference file contains no atoms")
                }
                guard let result = StructureComparator.compare(
                    source: sourceAtoms, target: targetAtoms,
                    sourceCell: sourceCell, periodicDim: periodicDim,
                    isCancelled: { token.isCancelled() }) else {
                    throw ParseError.parse(path: url.path, line: 0,
                                           reason: "comparison failed: invalid geometry or limits exceeded")
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    guard !token.isCancelled(),
                          self.comparisonGeneration == generation else { return }
                    self.installComparison(result, referenceTitle: title)
                    self.state.comparisonCalculating = false
                    self.comparisonCancellationToken = nil
                    self.comparisonWorkItem = nil
                }
            } catch {
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    guard !token.isCancelled(),
                          self.comparisonGeneration == generation else { return }
                    self.state.comparisonCalculating = false
                    self.comparisonCancellationToken = nil
                    self.comparisonWorkItem = nil
                    self.state.comparisonStatusText = ""
                    self.presentComparisonError(error, url: url)
                }
            }
        }
        comparisonWorkItem = work
        DispatchQueue.global(qos: .userInitiated).async(execute: work)
    }

    /// Cancel any in-flight async comparison and bump the generation so its
    /// stale completion cannot install. Cancellation-only: does not touch
    /// published UI state or the installed result. Used only from `deinit`;
    /// the synchronous load seam now uses `invalidateComparisonRequest`.
    func cancelComparisonRequestOnly() {
        comparisonGeneration += 1
        comparisonCancellationToken?.cancel()
        comparisonCancellationToken = nil
        comparisonWorkItem?.cancel()
        comparisonWorkItem = nil
    }

    /// Synchronous seam: load a reference structure from `url`, compare it
    /// against the currently displayed atoms, and install the result. Uses
    /// `LoadedScene.atoms` directly (no `Scene`/symmetry construction) and
    /// the effective widened coordination cell so supercell expansions match
    /// against the displayed periodic images. Preserved for tests and
    /// programmatic use sites; the open-panel user path goes through
    /// `startComparison` (async).
    ///
    /// Supersedes any in-flight async request: the full render-suppressed
    /// invalidation clears comparisonCalculating, status text, arrows, and
    /// the panel placeholder before parsing, so a superseded async request
    /// cannot leave the UI in a disabled Calculating state or overwrite this
    /// synchronous result.
    func loadComparisonReference(from url: URL) throws {
        invalidateComparisonRequest(render: false)
        let loaded = try Parser.load(url)
        let targetAtoms = loaded.atoms
        guard !targetAtoms.isEmpty else {
            throw ParseError.parse(path: url.path, line: 0,
                                   reason: "reference file contains no atoms")
        }
        let result = StructureComparator.compare(
            source: scene.atoms, target: targetAtoms,
            sourceCell: effectiveCoordinationCell(for: scene),
            periodicDim: scene.periodicDim)
        guard let result else {
            throw ParseError.parse(path: url.path, line: 0,
                                   reason: "comparison failed: invalid geometry or limits exceeded")
        }
        installComparison(result, referenceTitle: url.lastPathComponent)
    }

    /// Install a completed comparison: update the sidebar readout, the panel,
    /// the displacement arrows, and request a render.
    func installComparison(_ result: StructureComparisonResult,
                                   referenceTitle: String) {
        comparisonResult = result
        comparisonReferenceTitle = referenceTitle
        var lines: [String] = []
        lines.append("Reference: \(referenceTitle)")
        if let rms = result.rmsDisplacement {
            lines.append(String(format: "RMSD: %.4f Å", rms))
        } else {
            lines.append("RMSD: —")
        }
        lines.append("Matched \(result.matchedPairCount) / \(scene.atoms.count) atoms")
        state.comparisonStatusText = lines.joined(separator: "\n")
        if comparisonWindow == nil {
            let win = NSWindow(contentRect: comparisonPanel.frame,
                               styleMask: [.titled, .closable, .miniaturizable],
                               backing: .buffered, defer: false)
            win.title = "Structure Comparison"
            win.isReleasedWhenClosed = false
            win.contentView = comparisonPanel
            comparisonWindow = win
        }
        comparisonPanel.onChooseReference = { [weak self] in self?.chooseComparisonReference() }
        comparisonPanel.update(referenceTitle: referenceTitle, result: result)
        comparisonWindow?.makeKeyAndOrderFront(nil)
        updateDisplacementArrows()
        setNeedsRender()
    }

    /// Test seam: install a comparison result without presenting panels or
    /// open panels. Mirrors the production installation path (readouts,
    /// panel content, arrows, render request).
    internal func installComparisonForTesting(_ result: StructureComparisonResult,
                                              referenceTitle: String) {
        comparisonResult = result
        comparisonReferenceTitle = referenceTitle
        var lines: [String] = []
        lines.append("Reference: \(referenceTitle)")
        if let rms = result.rmsDisplacement {
            lines.append(String(format: "RMSD: %.4f Å", rms))
        } else {
            lines.append("RMSD: —")
        }
        lines.append("Matched \(result.matchedPairCount) / \(scene.atoms.count) atoms")
        state.comparisonStatusText = lines.joined(separator: "\n")
        comparisonPanel.update(referenceTitle: referenceTitle, result: result)
        updateDisplacementArrows()
        setNeedsRender()
    }

    /// User Clear action: cancel any in-flight comparison immediately, drop
    /// the installed result/arrows/readouts, and render once. Always enabled
    /// (including while `comparisonCalculating`) so the user can abort a
    /// long-running compare.
    func clearComparison() {
        invalidateComparisonRequest(render: true)
    }

    /// Rebuild the renderer's displacement arrows from the active comparison
    /// and the current scene atom positions. Indices that no longer exist (e.g.
    /// after a frame reload) are dropped. Called on every render so a changed
    /// atom ordering cannot leave stale arrows.
    func updateDisplacementArrows() {
        guard let result = comparisonResult else {
            renderer?.displacementArrows = []
            return
        }
        let atoms = scene.atoms
        renderer?.displacementArrows = result.matches.compactMap { match in
            guard match.sourceIndex >= 0, match.sourceIndex < atoms.count else { return nil }
            let start = atoms[match.sourceIndex].coord
            guard start.isFinite, match.displacement.isFinite else { return nil }
            return (start: start, vector: match.displacement)
        }
    }

    /// Pure helper that builds the comparison CSV text. Never interpolates
    /// user-controlled labels/titles into a String(format:) format string —
    /// every user field is escaped via csvEscape and concatenated. `sourceAtoms`
    /// is the snapshot captured BEFORE the save-panel completion so a concurrent
    /// geometry change cannot reorder atoms under us mid-write.
    static func comparisonCSV(for result: StructureComparisonResult,
                              referenceTitle: String?,
                              sourceAtoms: [Atom]) -> String {
        var lines: [String] = []
        // Sanitize the reference title for the comment line: collapse line
        // breaks so a malicious title cannot inject CSV header/row lines.
        let sanitizedTitle = (referenceTitle ?? "").replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
        if !sanitizedTitle.isEmpty {
            lines.append("# Reference: " + sanitizedTitle)
        }
        if let rms = result.rmsDisplacement {
            lines.append(String(format: "# RMSD: %.4f Å", rms))
        }
        lines.append(String(format: "# Cutoff: %.4f Å; matched: %d",
                            result.maxMatchDistance, result.matchedPairCount))
        lines.append("source_index,target_index,element,label,dx,dy,dz,distance_angstrom")
        for match in result.matches {
            guard match.sourceIndex >= 0, match.sourceIndex < sourceAtoms.count else { continue }
            let atom = sourceAtoms[match.sourceIndex]
            let symbol = csvEscape(ElementTable.symbol(atom.atomicNumber))
            let label = csvEscape(atom.label)
            lines.append(String(format: "%d,%d,", match.sourceIndex + 1, match.targetIndex + 1)
                            + symbol + "," + label + ","
                            + String(format: "%.6f,%.6f,%.6f,%.6f",
                                     match.displacement.x, match.displacement.y,
                                     match.displacement.z, match.distance))
        }
        lines.append("# Unmatched source atoms: "
            + result.unmatchedSourceIndices.map { String($0 + 1) }.joined(separator: ","))
        lines.append("# Unmatched reference atoms: "
            + result.unmatchedTargetIndices.map { String($0 + 1) }.joined(separator: ","))
        return lines.joined(separator: "\n")
    }

    /// RFC 4180 field escaping: wrap in double quotes and double any embedded
    /// quotes when the field contains a comma, quote, or newline. Empty
    /// fields are emitted as two consecutive delimiters (bare empty).
    static func csvEscape(_ field: String) -> String {
        if field.contains(",") || field.contains("\"") || field.contains("\n") || field.contains("\r") {
            return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return field
    }

    /// Present a save panel and write the comparison as CSV. Snapshots the
    /// source atoms before the panel completes so a concurrent geometry change
    /// cannot reorder atoms under us. Surfaces write errors to the user.
    func exportComparisonCSV() {
        guard let result = comparisonResult else { return }
        // Snapshot before the modal so the completion closure sees a
        // consistent atom ordering even if the scene changes while the panel
        // is open.
        let sourceAtoms = scene.atoms
        let referenceTitle = comparisonReferenceTitle
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "comparison.csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            let text = Self.comparisonCSV(for: result, referenceTitle: referenceTitle,
                                          sourceAtoms: sourceAtoms)
            do { try text.write(to: url, atomically: true, encoding: .utf8) }
            catch {
                print("[mcrysden] comparison CSV export failed: \(error)")
                self.presentExportWriteError(error, kind: "Comparison")
            }
        }
    }

    /// Present a generic file-write failure as an alert sheet on the main window.
    func presentExportWriteError(_ error: Error, kind: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "\(kind) Export Failed"
        alert.informativeText = (error as? LocalizedError)?.errorDescription
            ?? error.localizedDescription
        alert.addButton(withTitle: "OK")
        alert.beginSheetModal(for: window)
    }

    /// Present the comparison load failure as an alert sheet on the main window.
    func presentComparisonError(_ error: Error, url: URL) {
        let alert = NSAlert()
        alert.messageText = "Comparison Failed"
        alert.informativeText = "\(url.lastPathComponent): \(error.localizedDescription)"
        alert.alertStyle = .warning
        alert.beginSheetModal(for: window)
    }

    /// Cancel any in-flight comparison, clear the installed result + arrows,
    /// and reset the calculating flag. Coordination enable/scale changes go
    /// through `cancelCoordinationRequest` and must NOT touch this — the two
    /// lifecycles are independent. `render` controls whether a single
    /// setNeedsRender is issued (user Clear) or suppressed (geometry paths
    /// that render later anyway). The generation is bumped on every call so a
    /// stale background completion can never install.
    ///
    /// Always resets the auxiliary comparisonPanel placeholder (even for
    /// render-suppressed geometry invalidations) so the panel never shows
    /// stale metrics after a coordinate/supercell/slab/frame change. The
    /// `showComparisonArrows` reset is wrapped in the `isSyncingState` guard
    /// so its `didSet` → `onChange` → `syncFromState` fires into the early
    /// return instead of triggering a nested sync/render.
    func invalidateComparisonRequest(render: Bool) {
        comparisonGeneration += 1
        comparisonCancellationToken?.cancel()
        comparisonCancellationToken = nil
        comparisonWorkItem?.cancel()
        comparisonWorkItem = nil
        comparisonResult = nil
        comparisonReferenceTitle = nil
        state.comparisonStatusText = ""
        state.comparisonCalculating = false
        renderer?.displacementArrows = []
        renderer?.showDisplacementArrows = false
        // Always reset the arrow-toggle default. Wrap in isSyncingState so the
        // published didSet callback returns early in syncFromState instead of
        // triggering a nested sync/render.
        let wasSyncingState = isSyncingState
        isSyncingState = true
        state.showComparisonArrows = false
        isSyncingState = wasSyncingState
        // Always refresh the auxiliary panel placeholder so it never shows
        // stale metrics, regardless of whether this invalidation renders.
        if let window = comparisonWindow, window.isVisible {
            comparisonPanel.update(referenceTitle: "—",
                                   result: StructureComparisonResult(
                                       matches: [], unmatchedSourceIndices: [],
                                       unmatchedTargetIndices: [],
                                       rmsDisplacement: nil, meanDisplacement: nil,
                                       maxDisplacement: nil, perElement: [],
                                       maxMatchDistance: StructureComparator.defaultMaxMatchDistance,
                                       isComplete: true))
        }
        if render {
            setNeedsRender()
        }
    }
}
