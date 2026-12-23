import Foundation

/// Status tag for an electronic-analysis row.
enum ElectronicAnalysisStatus: String {
    case available
    case unavailable
    case insufficientData
}

/// One row of an electronic-analysis report: a metric name, its formatted
/// value, and a status tag. Unavailable/insufficient rows are still included
/// so the user sees which metrics the data cannot provide.
struct ElectronicAnalysisRow: Equatable {
    let metric: String
    let value: String
    let status: ElectronicAnalysisStatus
}

/// A computed electronic-analysis report: tabular rows, a concise multiline
/// summary, and a CSV payload. Produced by `ElectronicAnalysisPresentation`.
struct ElectronicAnalysisReport: Equatable {
    let rows: [ElectronicAnalysisRow]

    /// Multiline summary that includes ALL rows (never blank). Available rows
    /// show their value; unavailable/insufficient rows show the reason.
    var summaryText: String {
        rows.map { "\($0.metric): \($0.value) [\($0.status.rawValue)]" }.joined(separator: "\n")
    }

    /// RFC4180-escaped CSV with a deterministic header and row order.
    var csv: String {
        var lines = ["metric,value,status"]
        for row in rows {
            lines.append("\(csvEscape(row.metric)),\(csvEscape(row.value)),\(csvEscape(row.status.rawValue))")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private func csvEscape(_ field: String) -> String {
        if field.contains(",") || field.contains("\"") || field.contains("\r") || field.contains("\n") {
            return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return field
    }
}

/// Turns the results of `BandAnalysis` and `DOSAnalysis` into rows for the sidebar, text and CSV.
/// The rows are always the same, and a result that is missing says why.
enum ElectronicAnalysisPresentation {
    private typealias Row = ElectronicAnalysisRow

    static func bandReport(_ bands: BandStructure) -> ElectronicAnalysisReport {
        ElectronicAnalysisReport(rows: bandRows(bands, gap: BandAnalysis.bandGap(bands)))
    }

    static func dosReport(_ dos: DensityOfStates) -> ElectronicAnalysisReport {
        ElectronicAnalysisReport(rows: dosRows(dos, gap: DOSAnalysis.dosGap(dos)))
    }

    /// The rows of both reports, and whether they agree.
    static func linkedReport(band: BandStructure, dos: DensityOfStates) -> ElectronicAnalysisReport {
        let bandGap = BandAnalysis.bandGap(band)
        let dosGap = DOSAnalysis.dosGap(dos)
        let edge = bandGap.flatMap { $0.isMetallic ? nil : $0.vbm }
        return ElectronicAnalysisReport(rows: bandRows(band, gap: bandGap) + dosRows(dos, gap: dosGap) + [
            agreement("Gap agreement (bands vs DOS)", bandGap?.gap, dosGap?.gapWidth),
            agreement("Band-edge agreement (bands vs DOS)", edge, dosGap?.vbmEstimate)
        ])
    }

    // MARK: - Bands

    private static func bandRows(_ bands: BandStructure, gap: BandGapResult?) -> [Row] {
        let metrics = ["VBM", "CBM", "Gap", "Gap type", "Metallicity", "Electron effective mass", "Hole effective mass"]
        if let reason = problem(with: bands) {
            return metrics.map { Row(metric: $0, value: reason, status: .insufficientData) }
        }
        let missing = gap == nil ? "No band gap determined" : "Bands cross the Fermi level"
        let edges = gap.flatMap { $0.isMetallic ? nil : $0 }
        let masses = edges.map { (BandAnalysis.electronMass(bands, at: $0), BandAnalysis.holeMass(bands, at: $0)) }
        let missingMass = edges == nil ? missing : reasonWithoutMass(bands)
        let values: [(String?, String)] = [
            (edges.map { energy($0.vbm) }, missing),
            (edges.map { energy($0.cbm) }, missing),
            (gap.map { energy($0.gap) + (bands.isInterpolated ? " (interpolated)" : "") }, missing),
            (gap.map { $0.isMetallic ? "metallic" : ($0.isDirect ? "direct" : "indirect") }, missing),
            (gap.map { $0.isMetallic ? "yes" : "no" }, missing),
            (masses?.0.map { number($0) + " m0" }, missingMass),
            (masses?.1.map { number($0) + " m0" }, missingMass)
        ]
        return zip(metrics, values).map { row($0, $1.0, otherwise: $1.1) }
    }

    /// Why these bands give no result at all, or nil.
    private static func problem(with bands: BandStructure) -> String? {
        guard let level = bands.occupationLimit else { return "No Fermi level" }
        guard level.isFinite else { return "Non-finite Fermi level" }
        guard bands.nBands > 0, bands.hasValidChannelLayout else { return "Malformed band structure" }
        let isFinite = bands.kPoints.allSatisfy { point in
            (point.k.x + point.k.y + point.k.z).isFinite && point.energies.allSatisfy(\.isFinite)
        }
        return isFinite ? nil : "Non-finite k-points or energies"
    }

    private static func reasonWithoutMass(_ bands: BandStructure) -> String {
        if bands.isMesh || bands.isInterpolated { return "Needs energies along a path" }
        return bands.kPointsInInverseAngstrom == nil ? "Unknown lattice" : "Could not be determined"
    }

    // MARK: - Density of states

    private static func dosRows(_ dos: DensityOfStates, gap: DOSTransitionResult?) -> [Row] {
        if let reason = problem(with: dos) {
            return ["DOS center", "DOS width", "Gap estimate", "Spin moment", "Occupied states"].map {
                Row(metric: $0, value: reason, status: .insufficientData)
            }
        }
        let estimate = gap.map {
            "\(energy($0.gapWidth)) (VBM ~\(number($0.vbmEstimate)), CBM ~\(number($0.cbmEstimate)))"
        }
        let hasSpins = DOSAnalysis.spinPair(of: dos) != nil
        return [
            row("DOS center", DOSAnalysis.bandCenter(dos).map(energy), otherwise: "Zero DOS weight"),
            row("DOS width", DOSAnalysis.bandWidth(dos).map(energy), otherwise: "Zero DOS weight"),
            row("Gap estimate", estimate, otherwise: "No gap detected"),
            row("Spin moment", DOSAnalysis.spinMoment(dos).map { number($0) + " μB per cell" },
                otherwise: hasSpins ? "No Fermi level" : "No recognizable spin pair (up/down)"),
            row("Occupied states", DOSAnalysis.occupiedStates(dos).map { String(format: "%.2f per cell", $0) },
                otherwise: "No Fermi level")
        ]
    }

    private static func problem(with dos: DensityOfStates) -> String? {
        guard !dos.series.isEmpty else { return "No DOS series" }
        guard dos.energies.count >= 2 else { return "Insufficient energy grid" }
        guard dos.series.allSatisfy({ $0.values.count == dos.energies.count }) else {
            return "Mismatched energy/value counts"
        }
        guard dos.energies.allSatisfy(\.isFinite) else { return "Non-finite energy values" }
        guard zip(dos.energies, dos.energies.dropFirst()).allSatisfy(<) else {
            return "Energy grid not strictly increasing"
        }
        let isFinite = dos.series.allSatisfy { $0.values.allSatisfy(\.isFinite) }
        return isFinite ? nil : "Non-finite DOS values"
    }

    // MARK: - Rows

    private static func row(_ metric: String, _ value: String?, otherwise reason: String) -> Row {
        Row(metric: metric, value: value ?? reason, status: value == nil ? .unavailable : .available)
    }

    private static func agreement(_ metric: String, _ bands: Float?, _ density: Float?) -> Row {
        guard let bands else { return row(metric, nil, otherwise: "No band gap determined") }
        guard let density else { return row(metric, nil, otherwise: "No DOS gap detected") }
        let difference = abs(bands - density)
        return row(metric, "\(difference <= 0.5 ? "agree" : "disagree") (Δ \(energy(difference)))", otherwise: "")
    }

    private static func number(_ value: Float) -> String { String(format: "%.3f", value) }
    private static func energy(_ value: Float) -> String { number(value) + " eV" }
}
