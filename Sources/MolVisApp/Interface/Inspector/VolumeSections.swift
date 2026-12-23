import SwiftUI

struct IsosurfaceSection: View {
    @Bindable var state: SideBarState

    var body: some View {
        InspectorSection(.isosurface) {
            Toggle("Show isosurface", isOn: $state.showIsoSurface)
            if state.orbitalCount > 1 {
                InspectorRow("Orbital") {
                    HStack(spacing: 6) {
                        StepperField(label: "Orbital", value: orbital, range: 1...state.orbitalCount).frame(width: 78)
                        Text("of \(state.orbitalCount)").foregroundStyle(.secondary)
                    }
                }
            }
            if state.isoSurfaces.isEmpty {
                SliderRow("Level (±)", value: $state.isoLevel, in: state.isoRange, step: nil, format: .significant(4))
                    .help("Draws one surface at this value and one at its negative.")
            } else {
                ForEach(state.isoSurfaces.indices, id: \.self) { IsosurfaceLevelRow(state: state, index: $0) }
            }
            ReadoutRow("Data range", "\(text(state.isoRange.lowerBound)) to \(text(state.isoRange.upperBound))")
            FlowLayout {
                Button(state.isoSurfaces.isEmpty ? "Use separate levels" : "Add level") { state.addIsoSurfaceSpec() }
                    .disabled(state.isoSurfaces.count >= SideBarState.maxIsoSurfaces)
                if !state.isoSurfaces.isEmpty {
                    Button("Back to one ± level") { state.resetIsoSurfaces() }
                }
            }
        }
    }

    /// Counted from 1 here and from 0 in the file.
    private var orbital: Binding<Int> {
        Binding(get: { state.currentOrbital + 1 }, set: { state.currentOrbital = $0 - 1 })
    }

    private func text(_ value: Float) -> String { DecimalFormat.significant(4).string(value) }
}

private struct IsosurfaceLevelRow: View {
    @Bindable var state: SideBarState
    let index: Int

    var body: some View {
        let level = Binding(element: index, of: $state.isoSurfaces,
                            fallback: IsoSurfaceSpec(level: 0, colorHex: "#FFFFFF", sign: 1, enabled: false))
        HStack(spacing: 6) {
            Toggle("Show level \(index + 1)", isOn: level.enabled).labelsHidden()
            ColorWell(label: "Color of level \(index + 1)", hex: level.colorHex)
            ValueSlider("Level \(index + 1)", value: level.signedLevel, in: state.isoRange, step: nil)
            NumberField("Level \(index + 1)", value: level.signedLevel, in: state.isoRange, format: .significant(4))
                .frame(width: InspectorLayout.fieldWidth)
            Button { state.removeIsoSurfaceSpec(at: index) } label: { Image(systemName: "minus.circle") }
                .buttonStyle(.borderless)
                .accessibilityLabel("Remove level \(index + 1)")
                .help("Remove this level")
        }
    }
}

struct ColorPlaneSection: View {
    @Bindable var state: SideBarState

    var body: some View {
        InspectorSection(.colorPlane) {
            Toggle("Show color plane", isOn: $state.showColorPlane)
            PickerRow("Colors", selection: $state.colorPlaneColormap) {
                ForEach(Colormap.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }
            Toggle("Draw contour lines", isOn: $state.colorPlaneContourEnabled)
            if state.colorPlaneContourEnabled {
                StepperRow("Contour lines", value: $state.colorPlaneContourCount, in: 2...20)
            }
        }
    }
}

struct SlicesSection: View {
    @Bindable var state: SideBarState

    var body: some View {
        InspectorSection(.slices) {
            if state.volumeSlices.isEmpty {
                InspectorNote("A slice colors a lattice plane by the value of the volume data.")
            }
            ForEach(state.volumeSlices.indices, id: \.self) { SliceControls(state: state, index: $0) }
            Button("Add slice") { state.addVolumeSlice() }
                .disabled(state.volumeSlices.count >= 3)
        }
    }
}

private struct SliceControls: View {
    @Bindable var state: SideBarState
    let index: Int

    var body: some View {
        let slice = Binding(element: index, of: $state.volumeSlices, fallback: VolumeSlice())
        HStack {
            Toggle(isOn: slice.enabled) { Text("Slice \(index + 1)").fontWeight(.semibold) }
            Spacer()
            Button("Remove") { state.removeVolumeSlice(at: index) }
                .accessibilityLabel("Remove slice \(index + 1)")
        }
        PlaneControls("Plane", [slice.h, slice.k, slice.l], offset: slice.distance, in: -2...2)
    }
}

struct FermiSurfaceSection: View {
    @Bindable var state: SideBarState

    var body: some View {
        InspectorSection(.fermiSurface) {
            Toggle("Show Fermi surface", isOn: $state.showFermiSurface)
        }
    }
}

struct MolecularSurfaceSection: View {
    @Bindable var state: SideBarState

    var body: some View {
        InspectorSection(.molecularSurface) {
            Toggle("Show molecular surface", isOn: $state.molecularSurfaceSettings.enabled)
            if state.molecularSurfaceSettings.enabled {
                SliderRow("Probe radius", value: $state.molecularSurfaceSettings.probeRadius, in: 0.5...3, step: 0.1,
                          unit: "Å")
                    .help("Radius of the ball that rolls over the atoms. 1.4 Å stands for a water molecule.")
                SliderRow("Opacity", value: $state.molecularSurfaceSettings.opacity, in: 0.1...1)
                ColorRow("Color", hex: $state.molecularSurfaceSettings.colorHex)
            }
        }
    }
}

/// Integrates the volume data over a box or a sphere.
struct RegionSection: View {
    @Bindable var state: SideBarState

    var body: some View {
        InspectorSection(.region) {
            PickerRow("Shape", selection: $state.regionShape) {
                ForEach(RegionShape.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }
            TripleNumberRow("Center (Å)", ["x", "y", "z"], axes($state.regionCenter), in: -1000...1000)
            if state.regionShape == .box {
                TripleNumberRow("Half width (Å)", ["x", "y", "z"], axes($state.regionHalfExtents), in: 0.1...1000)
            } else {
                SliderRow("Radius", value: $state.regionRadius, in: 0.1...20, step: 0.1, unit: "Å")
            }
            InspectorNote(state.regionComputeError ?? state.regionResultSummary)
            Button("Integrate all data") { state.onComputeWholeField?() }
            InspectorNote(state.regionWholeFieldSummary)
        }
    }
}
