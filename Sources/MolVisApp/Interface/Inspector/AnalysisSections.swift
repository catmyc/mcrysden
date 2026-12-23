import SwiftUI

struct MeasurementSection: View {
    let state: SideBarState

    var body: some View {
        InspectorSection(.measurement) {
            Picker("Measure", selection: Binding(get: { state.measurementMode },
                                                 set: { state.onSelectMeasurementMode?($0) })) {
                Text("Off").tag(MeasurementMode.none)
                Text("Distance").tag(MeasurementMode.distance)
                Text("Angle").tag(MeasurementMode.angle)
                Text("Dihedral").tag(MeasurementMode.dihedral)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            if state.measurementMode != .none {
                InspectorNote(state.measurementSummary.isEmpty
                    ? "Click \(state.measurementMode.selectionCap) atoms in the viewport."
                    : state.measurementSummary)
            }
        }
    }
}

struct CoordinationSection: View {
    @Bindable var state: SideBarState

    var body: some View {
        InspectorSection(.coordination) {
            Toggle("Find the neighbors of each atom", isOn: $state.coordinationEnabled)
            if state.coordinationEnabled {
                SliderRow("Reach", value: $state.coordinationRadiusScale, in: 0.5...2, step: 0.05, unit: "×")
                    .help("Atoms count as neighbors up to this multiple of the sum of their covalent radii.")
                if state.coordinationAnalysisAvailable {
                    InspectorNote(state.coordinationSummaryText)
                    if !state.polyhedronSummaryText.isEmpty { InspectorNote(state.polyhedronSummaryText) }
                    Toggle("Color atoms by coordination", isOn: $state.showCoordinationColors)
                    if let analysis = state.distributionAnalysis {
                        DistributionReadout(analysis: analysis) { state.onExportDistributionCSV?(analysis) }
                    }
                    FlowLayout {
                        Button("Neighbor table…") { state.onShowNeighborTable?() }
                        Button("Polyhedron table…") { state.onShowPolyhedronTable?() }
                            .disabled(state.polyhedronSummaryText.isEmpty)
                    }
                } else {
                    InspectorNote(state.coordinationStatusText)
                }
            }
        }
    }
}

/// Bond lengths, bond angles and the radial distribution, in one line each. The
/// export has the full histograms.
private struct DistributionReadout: View {
    let analysis: DistributionAnalysis
    let export: () -> Void

    var body: some View {
        ReadoutRow("Bond lengths", Self.range(analysis.bondLengthHistogram, unit: "Å"))
        ReadoutRow("Bond angles", Self.range(analysis.bondAngleHistogram, unit: "°"))
        ReadoutRow("Pair distances", Self.radial(analysis.radialDistribution))
        Button("Export histograms…", action: export)
            .help("Save the histograms of bond lengths and angles and the radial distribution g(r) as CSV.")
    }

    /// From the first to the last filled bin.
    static func range(_ histogram: Histogram, unit: String) -> String {
        let filled = histogram.bins.filter { $0.count > 0 }
        guard let first = filled.first, let last = filled.last else { return "None" }
        let format = DecimalFormat.fixed(2)
        if first.center == last.center { return "\(format.string(first.center)) \(unit)" }
        return "\(format.string(first.center)) to \(format.string(last.center)) \(unit)"
    }

    static func radial(_ result: RDFResult) -> String {
        guard result.isAvailable else { return result.unavailableReason ?? "Not available" }
        let format = DecimalFormat.fixed(2)
        guard let peak = result.bins.max(by: { $0.g < $1.g }), peak.g > 0 else {
            return "None below \(format.string(result.maxRadius)) Å"
        }
        return "g(r) is largest at \(format.string(peak.center)) Å"
    }
}

/// Energy window, reference level and key numbers of the band or DOS graph.
struct ElectronicSection: View {
    @Bindable var state: SideBarState

    var body: some View {
        InspectorSection(.electronic) {
            Toggle("Limit the energy range", isOn: $state.energyWindowEnabled)
            if state.energyWindowEnabled {
                InspectorRow("From (eV)") {
                    HStack(spacing: 6) {
                        energyField("Lowest energy", $state.energyWindowMin)
                        Text("to").foregroundStyle(.secondary)
                        energyField("Highest energy", $state.energyWindowMax)
                    }
                }
            }
            SliderRow("Shift zero by", value: $state.fermiShift, in: -5...5, unit: "eV")
                .help("Moves the energy that the graph shows as zero.")
            GraphCursorReadout(state: state)
            if let report = state.electronicAnalysisReport {
                InspectorSubheading("Results")
                ElectronicResults(report: report)
                Menu("Export analysis") {
                    Button("Text…") { state.onExportElectronicAnalysisText?(report) }
                    Button("CSV…") { state.onExportElectronicAnalysisCSV?(report) }
                }
                .fixedSize()
            }
        }
    }

    private func energyField(_ label: String, _ value: Binding<Float>) -> some View {
        NumberField(label, value: value, in: -10_000...10_000, format: .decimals(1), unit: "eV")
            .frame(maxWidth: InspectorLayout.fieldWidth)
    }
}

private struct ElectronicResults: View {
    let report: ElectronicAnalysisReport

    var body: some View {
        if let reason = Self.commonReason(in: report) {
            InspectorNote("Gap, band edges and masses are not available. \(reason.asSentence)")
        } else {
            ForEach(Array(report.rows.enumerated()), id: \.offset) { _, row in
                ReadoutRow(row.metric, row.value)
            }
        }
    }

    /// The reason when all results are missing for the same one, which then is
    /// said once and not on every line.
    static func commonReason(in report: ElectronicAnalysisReport) -> String? {
        guard let first = report.rows.first,
              report.rows.allSatisfy({ $0.status != .available && $0.value == first.value }) else { return nil }
        return first.value
    }
}

/// Its own view, because the text changes with every move over the graph.
private struct GraphCursorReadout: View {
    let state: SideBarState

    var body: some View {
        if !state.electronicStructureCursorText.isEmpty {
            ReadoutRow("At the pointer", state.electronicStructureCursorText)
        }
    }
}

struct BandSurfaceSection: View {
    let state: SideBarState

    var body: some View {
        InspectorSection(.bandSurface) {
            let most = max(1, min(8, state.bandSurfaceCandidates.count))
            StepperRow("Bands shown", value: Binding(
                get: { min(most, max(1, state.bandSurfaceEffectiveSelection.count)) },
                set: { state.onBandSurfaceClosestCount?($0) }), in: 1...most)
                .help("Shows this many bands closest to the Fermi level. Tick bands below to choose others.")
            LazyVGrid(columns: columns, alignment: .leading, spacing: 6) {
                ForEach(state.bandSurfaceCandidates) { band in
                    Toggle(band.label.withCapital, isOn: isShown(band))
                }
            }
        }
    }

    /// As many columns as fit. A name such as "Band 12 (spin down)" needs more room.
    private var columns: [GridItem] {
        let namesSpin = state.bandSurfaceCandidates.contains { $0.spin > 0 }
        return [GridItem(.adaptive(minimum: namesSpin ? 130 : 64), spacing: 6, alignment: .leading)]
    }

    private func isShown(_ band: BandSurfaceBandInfo) -> Binding<Bool> {
        Binding(get: { state.bandSurfaceEffectiveSelection.contains(band.selectionKey) }, set: { show in
            // No explicit choice yet means that the default bands are on show.
            var selection = state.bandSurfaceBandSelection
            if selection.isEmpty { selection = state.bandSurfaceEffectiveSelection }
            if show { selection.insert(band.selectionKey) } else { selection.remove(band.selectionKey) }
            state.bandSurfaceBandSelection = selection
        })
    }
}

struct PowderDiffractionSection: View {
    @Bindable var state: SideBarState

    var body: some View {
        InspectorSection(.xrd) {
            PickerRow("Radiation", selection: $state.xrdWavelengthIndex) {
                ForEach(PowderXRD.wavelengthOptions.indices, id: \.self) { Text(Self.radiationName($0)).tag($0) }
            }
            SliderRow("Largest 2θ", value: $state.xrdMaxTwoTheta, in: 10...160, step: 1, format: .decimals(0), unit: "°")
            SliderRow("Peak width", value: $state.xrdFWHM, in: 0.05...2, step: 0.05, unit: "°")
                .help("Full width of a peak at half its height, in degrees of 2θ.")
            Toggle("Label peaks with h k l", isOn: $state.xrdShowLabels)
            if state.hasScalarField {
                Toggle("Use the loaded electron density", isOn: $state.xrdUseElectronDensity)
                    .help("Computes intensities from the volume data instead of from the atoms.")
            }
            InspectorNote(state.xrdStatusText)
            FlowLayout {
                Button("Show pattern…") { state.onShowXRDWindow?() }
                Button("Export CSV…") { state.onExportXRDCSV?() }
                    .disabled(state.xrdPattern?.peaks.isEmpty ?? true)
            }
        }
    }

    private static func radiationName(_ index: Int) -> String {
        let option = PowderXRD.wavelengthOptions[index]
        return "\(option.name), \(DecimalFormat.fixed(4).string(option.wavelength)) Å"
    }
}

struct ForcesSection: View {
    @Bindable var state: SideBarState

    var body: some View {
        InspectorSection(.forces) {
            Toggle("Show force arrows", isOn: $state.showForces)
                .disabled(state.displayMode.is2D)
            SliderRow("Arrow scale", value: $state.forceScale, in: 5...200, step: 1, format: .decimals(0))
                .disabled(state.displayMode.is2D || !state.showForces)
            if state.displayMode.is2D { InspectorNote("Arrows are drawn in the 3D styles only.") }
            Text(state.forceSummary)
                .monospacedDigit()
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Trails, alignment and per-frame numbers. The transport controls are below the viewport.
struct AnimationSection: View {
    @Bindable var state: SideBarState

    var body: some View {
        InspectorSection(.animation) {
            FrameMetricReadout(state: state)
            Toggle("Draw the path of each atom", isOn: $state.showTrajectoryTrails)
            Toggle("Keep the structure centered", isOn: $state.alignTrajectory)
                .help("Removes the drift of the whole structure from frame to frame.")
            FlowLayout {
                Button("Plots…") { state.onShowFramePlots?() }
                    .disabled(state.frameMetrics.isEmpty)
                Button("Export values as CSV…") { state.onExportFrameMetricsCSV?(FrameMetrics.csv(state.frameMetrics)) }
                    .disabled(state.frameMetrics.isEmpty)
                Button("Export animation…") { exportAnimation() }
                    .help("Save as GIF, animated PNG or MP4, depending on the file extension.")
            }
        }
    }

    @MainActor private func exportAnimation() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "animation.gif"
        panel.allowsOtherFileTypes = true
        panel.begin { result in
            guard result == .OK, let url = panel.url else { return }
            state.onExportAnimation?(url)
        }
    }
}

/// Its own view, because it follows the frame during playback.
private struct FrameMetricReadout: View {
    let state: SideBarState

    var body: some View {
        ReadoutRow("Frame", "\(state.frameIndex + 1) of \(state.frameCount)")
        if let metric = state.frameMetrics.element(at: state.frameIndex) {
            value("Volume", metric.volume, decimals: 2, unit: "Å³")
            value("Energy", metric.totalEnergy, decimals: 4, unit: "eV")
            value("Force", metric.totalForce, decimals: 4, unit: "eV/Å")
            value("Moved", metric.rmsdFromPrevious, decimals: 4, unit: "Å")
                .help("Root-mean-square movement of the atoms since the previous frame.")
        }
    }

    @ViewBuilder private func value(_ label: String, _ value: Float?, decimals: Int, unit: String) -> some View {
        if let value { ReadoutRow(label, "\(DecimalFormat.fixed(decimals).string(value)) \(unit)") }
    }
}
