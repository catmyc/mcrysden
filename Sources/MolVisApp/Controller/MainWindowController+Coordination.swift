import AppKit
import MetalKit
import simd
import SwiftUI
import UniformTypeIdentifiers

/// Debounced coordination, distribution and polyhedron analysis.
extension MainWindowController {
    func exportDistributionCSV(_ distribution: DistributionAnalysis) {
        saveText(Self.distributionCSV(distribution), named: "distribution.csv")
    }

    /// The three distributions one after the other. The last one holds g(r), not raw counts.
    static func distributionCSV(_ distribution: DistributionAnalysis) -> String {
        let radial = distribution.radialDistribution
        var lines = [
            "# Bond-length distribution (\(distribution.uniquePairCount) unique pairs)",
            distribution.bondLengthHistogram.csv(),
            "",
            "# Bond-angle distribution (\(distribution.uniqueAngleCount) unique angles)",
            distribution.bondAngleHistogram.csv(),
            "",
            "# Radial distribution function",
        ]
        if radial.isAvailable {
            lines.append("# maxRadius: \(radial.maxRadius) Å" + (radial.wasCapped ? " (capped)" : ""))
        }
        lines.append(radial.csv())
        return lines.joined(separator: "\n")
    }

    func updateCoordinationTable() {
        guard let window = atomTableWindow, window.isVisible else { return }
        coordinationTableUpdateCount += 1
        atomTable.updateCoordinationNumbers(installedCoordinationNumbers.isEmpty
                                            ? nil : installedCoordinationNumbers)
    }

    /// Push complete CN data only when analysis data is installed or cleared.
    func installCoordinationNumbers(_ numbers: [Int]) {
        installedCoordinationNumbers = numbers
        renderer?.coordinationNumbers = numbers
        renderer2D?.coordinationNumbers = numbers
        coordinationRendererUpdateCount += 1
        updateCoordinationTable()
        applyCoordinationColors()
    }

    func clearCoordinationNumbers() {
        installedCoordinationNumbers = []
        renderer?.coordinationNumbers = []
        renderer2D?.coordinationNumbers = []
        coordinationRendererUpdateCount += 1
        updateCoordinationTable()
        applyCoordinationColors()
    }

    /// Color is a renderer toggle, not an analysis input. Changing it must not
    /// copy or derive the CN array again.
    func applyCoordinationColors() {
        let enabled = !installedCoordinationNumbers.isEmpty && state.showCoordinationColors
        renderer?.showCoordinationColors = enabled
        renderer2D?.showCoordinationColors = enabled
    }

    // MARK: - Coordination lifecycle

    /// Keep analysis work behind an explicit opt-in. Geometry changes are routed
    /// here only after the final displayed atom array (including supercell and
    /// slab filtering) has been installed.
    func syncCoordinationState(geometryChanged: Bool) {
        let enabledChanged = state.coordinationEnabled != lastCoordinationEnabled
        let scaleChanged = state.coordinationRadiusScale != lastCoordinationScale
        lastCoordinationEnabled = state.coordinationEnabled
        lastCoordinationScale = state.coordinationRadiusScale

        guard state.coordinationEnabled else {
            if coordinationCancellationToken != nil || coordinationAnalysis != nil
                || !installedCoordinationNumbers.isEmpty
                || state.coordinationAnalysisAvailable
                || state.coordinationStatusText != "Off" || !state.coordinationSummaryText.isEmpty {
                clearCoordinationAnalysis(status: "Off", summary: "")
            }
            if state.showCoordinationColors { state.showCoordinationColors = false }
            return
        }

        if geometryChanged || enabledChanged {
            startCoordinationAnalysis(debounced: false)
        } else if scaleChanged {
            startCoordinationAnalysis(debounced: true)
        } else {
            applyCoordinationColors()
        }
    }

    /// Called by file/frame/slab paths that replace `scene` outside the normal
    /// sidebar mirror transaction. The generation bump invalidates every result
    /// from the old atom ordering before launching work for the new one.
    func coordinationGeometryDidChange() {
        if state.coordinationEnabled {
            lastCoordinationEnabled = true
            lastCoordinationScale = state.coordinationRadiusScale
            startCoordinationAnalysis(debounced: false)
        } else {
            if coordinationCancellationToken != nil || coordinationAnalysis != nil
                || !installedCoordinationNumbers.isEmpty {
                clearCoordinationAnalysis(status: "Off", summary: "")
            }
        }
    }

    /// The analyzer receives the displayed atoms, not `baseAtoms`. For an explicit
    /// supercell, widen only the periodic cell vectors so replicas do not collapse
    /// onto one another through the minimum-image search. Non-periodic axes retain
    /// their original vector and the slab-filtered atom set remains unchanged.
    internal func effectiveCoordinationCell(for scene: Scene) -> Cell? {
        guard let cell = scene.cell else { return nil }
        let n1 = scene.periodicDim >= 1 ? max(1, scene.superCell.n1) : 1
        let n2 = scene.periodicDim >= 2 ? max(1, scene.superCell.n2) : 1
        let n3 = scene.periodicDim >= 3 ? max(1, scene.superCell.n3) : 1
        return Cell(a: cell.a * Float(n1), b: cell.b * Float(n2), c: cell.c * Float(n3))
    }

    func cancelCoordinationRequest() {
        coordinationCancellationToken?.cancel()
        coordinationCancellationToken = nil
        coordinationWorkItem?.cancel()
        coordinationWorkItem = nil
        coordinationDebounceCancellation?()
        coordinationDebounceCancellation = nil
        live.distribution.cancel()
        live.polyhedra.cancel()
    }

    func startCoordinationAnalysis(debounced: Bool) {
        cancelCoordinationRequest()
        coordinationGeneration += 1
        let generation = coordinationGeneration
        let token = CoordinationCancellationToken()
        coordinationCancellationToken = token
        coordinationAnalysis = nil
        clearCoordinationNumbers()
        // Nothing derived from the old result stays on screen while the new one is on its way. The
        // table keeps its rows during playback, or it would flicker with every frame.
        clearPolyhedronMetrics()
        if live.playback == nil { updateNeighborTable() }
        state.coordinationAnalysisAvailable = false
        state.coordinationStatusText = scene.atoms.isEmpty ? "Unavailable" : "Calculating…"
        state.coordinationSummaryText = scene.atoms.isEmpty ? "No atoms" : ""
        guard !scene.atoms.isEmpty else {
            token.cancel()
            coordinationCancellationToken = nil
            coordinationAnalysisDidUpdate?()
            return
        }

        let atoms = scene.atoms
        let cell = effectiveCoordinationCell(for: scene)
        let periodicDim = scene.periodicDim
        let scale = state.coordinationRadiusScale
        let slab = scene.slab
        let override = coordinationAnalyzerOverride

        let launch = { [weak self, weak token] in
            guard let self, let token,
                  self.coordinationGeneration == generation,
                  self.coordinationCancellationToken === token,
                  !token.isCancelled() else { return }
            self.launchCoordinationAnalysis(generation: generation, token: token,
                                            atoms: atoms, cell: cell, periodicDim: periodicDim,
                                            scale: scale, slab: slab, override: override)
        }

        if debounced {
            coordinationDebounceCancellation = coordinationDebounceScheduler(0.20, launch)
        } else {
            launch()
        }
    }

    func launchCoordinationAnalysis(
        generation: Int,
        token: CoordinationCancellationToken,
        atoms: [Atom],
        cell: Cell?,
        periodicDim: Int,
        scale: Float,
        slab: Slab?,
        override: CoordinationAnalyzerOverride?
    ) {
        guard !token.isCancelled() else { return }
        coordinationDebounceCancellation = nil
        let work = DispatchWorkItem { [weak self] in
            guard !token.isCancelled() else { return }
            let result: CoordinationAnalysis?
            if let override {
                result = override(atoms, cell, periodicDim, scale, token.isCancelled)
            } else {
                result = CoordinationAnalyzer.analyze(atoms: atoms, cell: cell,
                                                       periodicDim: periodicDim,
                                                       radiusScale: scale,
                                                       isCancelled: token.isCancelled)
            }
            guard !token.isCancelled() else { return }
            DispatchQueue.main.async {
                guard !token.isCancelled() else { return }
                self?.installCoordinationAnalysis(result, generation: generation,
                                                  token: token, atoms: atoms, cell: cell,
                                                  periodicDim: periodicDim, scale: scale,
                                                  slab: slab)
            }
        }
        coordinationWorkItem = work
        DispatchQueue.global(qos: .userInitiated).async(execute: work)
    }

    func installCoordinationAnalysis(_ result: CoordinationAnalysis?,
                                             generation: Int,
                                             token: CoordinationCancellationToken,
                                             atoms: [Atom], cell: Cell?,
                                             periodicDim: Int, scale: Float,
                                             slab: Slab?) {
        guard generation == coordinationGeneration,
              coordinationCancellationToken === token,
              !token.isCancelled(),
              state.coordinationEnabled,
              state.coordinationRadiusScale == scale,
              scene.atoms == atoms,
              scene.periodicDim == periodicDim,
              scene.slab == slab,
              cellsEqual(effectiveCoordinationCell(for: scene), cell) else { return }

        guard let result else {
            finishCoordinationUnavailable(summary: "No complete coordination result")
            return
        }
        let numbers = result.coordinationNumbers
        guard numbers.count == atoms.count, !atoms.isEmpty,
              numbers.allSatisfy({ $0 >= 0 }) else {
            finishCoordinationUnavailable(summary: "No complete coordination result")
            return
        }

        coordinationAnalysis = result
        state.coordinationAnalysisAvailable = true
        state.coordinationStatusText = "Ready"
        let lo = numbers.min() ?? 0
        let hi = numbers.max() ?? 0
        state.coordinationSummaryText = "Atoms: \(numbers.count); coordination range: \(lo)…\(hi)"
        installCoordinationNumbers(numbers)
        coordinationWorkItem = nil
        coordinationCancellationToken = nil
        setNeedsRender()

        updateNeighborTable()
        analyzeDistribution(of: result)
        analyzePolyhedra(of: result)
        coordinationAnalysisDidUpdate?()
    }

    /// Works out how bond lengths, bond angles and distances are distributed.
    private func analyzeDistribution(of analysis: CoordinationAnalysis) {
        let atoms = scene.atoms
        // Volume and density must belong to the cell in which the neighbours were found.
        let cell = effectiveCoordinationCell(for: scene)
        let periodicDim = scene.periodicDim
        live.distribution.start(work: { isCancelled in
            DistributionAnalyzer.analyze(analysis, atoms: atoms, cell: cell, periodicDim: periodicDim,
                                         isCancelled: isCancelled)
        }, deliver: { [weak self] distribution in
            self?.state.distributionAnalysis = distribution
            self?.state.distributionAnalysisAvailable = distribution != nil
        })
    }

    /// Works out volume and distortion of the polyhedron around each atom.
    private func analyzePolyhedra(of analysis: CoordinationAnalysis) {
        let atoms = scene.atoms
        live.polyhedra.start(work: { isCancelled in
            PolyhedronAnalyzer.analyze(analysis: analysis, atoms: atoms, isCancelled: isCancelled)
        }, deliver: { [weak self] metrics in
            guard let self else { return }
            if let metrics, metrics.count == self.scene.atoms.count {
                self.polyhedronMetrics = metrics
                self.state.polyhedronSummaryText = Self.polyhedronSummary(metrics: metrics)
            } else {
                self.polyhedronMetrics = nil
                // Say why, so that the button for the table does not vanish without a word.
                let reason = atoms.count > PolyhedronAnalyzer.maxAtoms
                    ? "structure exceeds the \(PolyhedronAnalyzer.maxAtoms)-atom cap"
                    : "coordination analysis produced no result"
                self.state.polyhedronSummaryText = "Polyhedron metrics unavailable: \(reason)."
            }
            self.updatePolyhedronTable()
            self.polyhedronAnalysisDidUpdate?()
        })
    }

    func finishCoordinationUnavailable(summary: String) {
        coordinationCancellationToken?.cancel()
        coordinationCancellationToken = nil
        coordinationWorkItem = nil
        live.distribution.cancel()
        live.polyhedra.cancel()
        coordinationAnalysis = nil
        updateNeighborTable()
        state.distributionAnalysis = nil
        state.distributionAnalysisAvailable = false
        clearPolyhedronMetrics()
        clearCoordinationNumbers()
        state.coordinationAnalysisAvailable = false
        state.coordinationStatusText = "Unavailable"
        state.coordinationSummaryText = summary
        coordinationAnalysisDidUpdate?()
    }

    func clearCoordinationAnalysis(status: String, summary: String) {
        cancelCoordinationRequest()
        coordinationGeneration += 1
        coordinationAnalysis = nil
        updateNeighborTable()
        state.distributionAnalysis = nil
        state.distributionAnalysisAvailable = false
        clearPolyhedronMetrics()
        clearCoordinationNumbers()
        state.coordinationAnalysisAvailable = false
        state.coordinationStatusText = status
        state.coordinationSummaryText = summary
        coordinationAnalysisDidUpdate?()
    }

    /// Drop the derived polyhedron metrics and their sidebar/table readouts.
    func clearPolyhedronMetrics() {
        polyhedronMetrics = nil
        state.polyhedronSummaryText = ""
        if let window = polyhedronTableWindow, window.isVisible {
            polyhedronTable.update(atoms: scene.atoms, metrics: nil)
        }
    }

    /// Human-readable summary of the per-atom polyhedron metrics. Means are
    /// computed in Double with finite guards. When a completed analysis yields
    /// a non-empty metrics array but no atom has an available first-shell
    /// polyhedra, an explicit message is returned so the metrics-table button
    /// remains reachable rather than showing a blank section.
    static func polyhedronSummary(metrics: [PolyhedronMetrics]) -> String {
        let volumes = metrics.compactMap { $0.volume }
        let distortions = metrics.compactMap { $0.bondLengthDistortion }
        let angles = metrics.compactMap { $0.angleDeviation }
        var parts: [String] = []
        if !volumes.isEmpty {
            let mean = volumes.reduce(0.0) { Double($0) + Double($1) } / Double(volumes.count)
            if mean.isFinite {
                parts.append(String(format: "Mean polyhedron volume: %.3f Å³", mean))
            }
        }
        if !distortions.isEmpty {
            let mean = distortions.reduce(0.0) { Double($0) + Double($1) } / Double(distortions.count)
            if mean.isFinite {
                parts.append(String(format: "Mean bond-length distortion: %.4f", mean))
            }
        }
        if !angles.isEmpty {
            let mean = angles.reduce(0.0) { Double($0) + Double($1) } / Double(angles.count)
            if mean.isFinite {
                parts.append(String(format: "Mean angle deviation: %.2f°", mean))
            }
        }
        if parts.isEmpty {
            // Completed analysis but no available first-shell polyhedra.
            return "No first-shell polyhedra available for these atoms."
        }
        return parts.joined(separator: "\n")
    }

    func cellsEqual(_ lhs: Cell?, _ rhs: Cell?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil): return true
        case let (l?, r?): return l.a == r.a && l.b == r.b && l.c == r.c
        default: return false
        }
    }
}
