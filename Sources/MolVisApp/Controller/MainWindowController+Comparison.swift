import AppKit
import simd
import UniformTypeIdentifiers

/// Two-structure comparison lifecycle.
extension MainWindowController {
    /// Asks for a structure to compare the displayed one with.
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

    /// Reads the reference and compares it with the displayed atoms, in the background. Clearing the
    /// comparison, another reference and any change of the atoms drop the result.
    func startComparison(from url: URL) {
        // The arrows of the previous comparison disappear now, not when the new one is ready.
        invalidateComparisonRequest(render: true)
        state.comparisonCalculating = true
        state.comparisonStatusText = "Calculating…"

        let atoms = scene.atoms
        let cell = effectiveCoordinationCell(for: scene)
        let periodicDim = scene.periodicDim
        live.comparison.start(work: { isCancelled in
            Result {
                try Self.compare(atoms, cell: cell, periodicDim: periodicDim, withReferenceAt: url,
                                 isCancelled: isCancelled)
            }
        }, deliver: { [weak self] result in
            guard let self else { return }
            self.state.comparisonCalculating = false
            switch result {
            case .success(let comparison):
                self.installComparison(comparison, referenceTitle: url.lastPathComponent)
                self.showComparisonWindow()
            case .failure(let error):
                self.state.comparisonStatusText = ""
                self.presentError(error, title: "\(url.lastPathComponent) could not be compared")
            }
        })
    }

    /// `cell` is that of the whole supercell, so that atoms are matched with the periodic images
    /// that are on screen.
    private static func compare(_ atoms: [Atom], cell: Cell?, periodicDim: Int, withReferenceAt url: URL,
                                isCancelled: @escaping () -> Bool) throws -> StructureComparisonResult {
        let reference = try Parser.load(url).atoms
        guard !reference.isEmpty else {
            throw ParseError.parse(path: url.path, line: 0, reason: "the file contains no atoms")
        }
        guard let result = StructureComparator.compare(source: atoms, target: reference, sourceCell: cell,
                                                       periodicDim: periodicDim, isCancelled: isCancelled) else {
            throw ParseError.parse(path: url.path, line: 0,
                                   reason: "the structures are too large or have invalid positions")
        }
        return result
    }

    /// Shows a comparison in the sidebar, in the panel and as arrows.
    func installComparison(_ result: StructureComparisonResult, referenceTitle: String) {
        comparisonResult = result
        comparisonReferenceTitle = referenceTitle
        let deviation = result.rmsDisplacement.map { String(format: "%.4f Å", $0) } ?? "—"
        state.comparisonStatusText = """
            Reference: \(referenceTitle)
            RMSD: \(deviation)
            Matched \(result.matchedPairCount) / \(scene.atoms.count) atoms
            """
        comparisonPanel.update(referenceTitle: referenceTitle, result: result)
        setNeedsRender()
    }

    private func showComparisonWindow() {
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
        comparisonWindow?.makeKeyAndOrderFront(nil)
    }

    /// Stops a comparison that is running and removes the one on screen.
    func clearComparison() {
        invalidateComparisonRequest(render: true)
    }

    /// Hands the arrows of the comparison to the renderer. They start at the atoms, so this runs
    /// with every redraw, but works them out again only when the atoms or the comparison changed.
    func updateDisplacementArrows() {
        guard let result = comparisonResult else {
            live.arrowSource = nil
            if renderer?.displacementArrows.isEmpty == false { renderer?.displacementArrows = [] }
            return
        }
        if let source = live.arrowSource, source.atoms == scene.atoms, source.matches == result.matches { return }
        live.arrowSource = (scene.atoms, result.matches)
        renderer?.displacementArrows = currentDisplacementArrows()
    }

    /// Labels and titles come from files, so they are never part of a format string, and every such
    /// field is escaped.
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

    func exportComparisonCSV() {
        guard let result = comparisonResult else { return }
        saveText(Self.comparisonCSV(for: result, referenceTitle: comparisonReferenceTitle,
                                    sourceAtoms: scene.atoms), named: "comparison.csv")
    }

    /// Drops the comparison on screen and one that is running, because the atoms changed or the user
    /// asked for it. Pass `render: false` if the caller redraws anyway.
    func invalidateComparisonRequest(render: Bool) {
        live.comparison.cancel()
        comparisonResult = nil
        comparisonReferenceTitle = nil
        state.show("", in: \.comparisonStatusText)
        state.show(false, in: \.comparisonCalculating)
        renderer?.showDisplacementArrows = false
        updateDisplacementArrows()
        // Held, because the assignment would start a sync in the middle of the caller's change.
        holdingSync { state.show(false, in: \.showComparisonArrows) }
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
        if render { setNeedsRender() }
    }
}
