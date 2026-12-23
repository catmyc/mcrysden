import SwiftUI

/// How atoms and bonds are drawn.
struct StyleSection: View {
    @Bindable var state: SideBarState

    var body: some View {
        InspectorSection(.style) {
            PickerRow("Style", selection: $state.displayMode) {
                ForEach(DisplayMode.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            SliderRow("Atom size", value: $state.atomScale, in: 0.05...1)
            SliderRow("Bond radius", value: $state.bondRadius, in: 0.02...0.4, unit: "Å")
            SliderRow("Bond factor", value: $state.bondFactor, in: Scene.bondFactorRange)
                .help("Two atoms are bonded when they are closer than this factor times the sum of their covalent radii.")
            PickerRow("Color atoms by", selection: $state.atomColorScheme) {
                Text("Element").tag(AtomColorScheme.elemental)
                Text("Coordination").tag(AtomColorScheme.coordination)
                Text("Depth in slab").tag(AtomColorScheme.slabFraction)
                Text("Slab plane A").tag(AtomColorScheme.distanceProportional)
            }
            .help("Depth in slab runs from slab plane A to plane B. Slab plane A colors by the distance from that plane.")
            if needsSlab { InspectorNote("Turn on the slab cut in the Structure tab to see these colors.") }
            Toggle("Draw all bonds in one color", isOn: $state.unicolorBonds)
            if state.unicolorBonds { ColorRow("Bond color", hex: $state.unicolorBondHex) }
        }
    }

    private var needsSlab: Bool {
        let usesSlab = state.atomColorScheme == .slabFraction || state.atomColorScheme == .distanceProportional
        return usesSlab && !state.slabEnabled
    }
}

/// What is drawn at all.
struct VisibilitySection: View {
    @Bindable var state: SideBarState

    var body: some View {
        InspectorSection(.visibility) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), alignment: .leading)], alignment: .leading, spacing: 6) {
                Toggle("Atoms, bonds", isOn: $state.showStructure)
                if state.isCrystal { Toggle("Unit cell", isOn: $state.showCellFrame) }
                Toggle("Axes", isOn: $state.showAxes)
                Toggle("Atom labels", isOn: $state.showLabels)
                Toggle("Bond lengths", isOn: $state.showBondDistances)
                Toggle("Scale bar", isOn: $state.showScaleIndicator)
            }
            if state.isCrystal, state.showCellFrame {
                Toggle("Draw the cell as solid rods", isOn: $state.cellRodsEnabled)
                if state.cellRodsEnabled {
                    SliderRow("Rod thickness", value: $state.cellRodFactor, in: 0.1...1)
                }
            }
        }
    }
}

/// Color, radii and label of each element in the structure.
struct ElementsSection: View {
    let state: SideBarState
    @State private var openElement: Int?

    var body: some View {
        InspectorSection(.elements) {
            ForEach(elements, id: \.self) { element in
                ElementRow(state: state, element: element, isOpen: openElement == element) {
                    openElement = openElement == element ? nil : element
                }
            }
        }
    }

    /// Elements in the structure, and any that were changed for another one.
    private var elements: [Int] {
        let present = state.structureSummary.map { Array($0.elementCounts.keys) } ?? []
        return Set(present).union(state.elementOverrides.keys).sorted()
    }
}

private struct ElementRow: View {
    let state: SideBarState
    let element: Int
    let isOpen: Bool
    let toggle: () -> Void

    private var symbol: String { ElementTable.symbol(element) }

    var body: some View {
        HStack(spacing: 8) {
            Text(symbol).fontWeight(.medium).frame(width: 24, alignment: .leading)
            ColorWell(label: "\(symbol) color", hex: color)
            HexField(label: "\(symbol) color", hex: color).frame(width: 72)
            Spacer(minLength: 0)
            Button(isOpen ? "Less" : "More", action: toggle)
                .accessibilityLabel("\(isOpen ? "Hide" : "Show") radii and label of \(symbol)")
        }
        if isOpen {
            SliderRow("Covalent radius", value: override(\.covalentRadius, default: ElementTable.covalentRadius(element)),
                      in: 0.2...3, unit: "Å")
            SliderRow("Van der Waals", value: override(\.vdwRadius, default: ElementTable.vdwRadius(element)),
                      in: 0.5...4, unit: "Å")
            InspectorRow("Label") {
                CommitTextField("Label of \(symbol)", text: state.elementOverrides[element]?.labelOverride ?? symbol) { typed in
                    let label = typed.trimmingCharacters(in: .whitespaces)
                    change { $0.labelOverride = label.isEmpty || label == symbol ? nil : label }
                }
                .frame(width: 72)
            }
            SliderRow("Label size", value: override(\.fontScale, default: 1), in: 0.5...2, step: 0.05, unit: "×")
            Button("Reset \(symbol) to defaults") { state.elementOverrides[element] = nil }
                .disabled(state.elementOverrides[element] == nil)
        }
    }

    private var color: Binding<String> {
        Binding(get: { state.elementOverrides[element]?.colorHex ?? HexColor(ElementTable.color(element)).text },
                set: { hex in change { $0.colorHex = hex } })
    }

    private func override(_ field: WritableKeyPath<ElementOverride, Float?>, default standard: Float) -> Binding<Float> {
        Binding(get: { state.elementOverrides[element]?[keyPath: field] ?? standard },
                set: { value in change { $0[keyPath: field] = value } })
    }

    private func change(_ edit: (inout ElementOverride) -> Void) {
        var changed = state.elementOverrides[element] ?? ElementOverride()
        edit(&changed)
        state.elementOverrides[element] = changed
    }
}

struct HydrogenBondSection: View {
    @Bindable var state: SideBarState

    var body: some View {
        InspectorSection(.hydrogenBonds) {
            Toggle("Show hydrogen bonds", isOn: $state.hbondSettings.enabled)
            if state.hbondSettings.enabled {
                SliderRow("Longest H···A", value: $state.hbondSettings.maxDistance, in: 1.5...4, step: 0.05, unit: "Å")
                    .help("Largest distance between the hydrogen and the acceptor atom.")
                SliderRow("Smallest angle", value: $state.hbondSettings.minAngleDegrees, in: 90...180, step: 1,
                          format: .decimals(0), unit: "°")
                    .help("Smallest angle donor–hydrogen–acceptor. 180° is a straight line.")
                ColorRow("Color", hex: $state.hbondSettings.colorHex)
            }
        }
    }
}

struct ClippingSection: View {
    @Bindable var state: SideBarState

    var body: some View {
        InspectorSection(.clipping) {
            Toggle("Hide everything below a plane", isOn: Binding(get: { state.clipPlane?.enabled ?? false },
                                                                  set: { state.clipPlane = $0 ? enabledPlane : nil }))
            if state.clipPlane?.enabled == true {
                PlaneControls("Plane", [plane.h, plane.k, plane.l], offset: plane.distance)
                Toggle("Cut atoms and bonds", isOn: plane.applyToStructure)
                Toggle("Cut isosurfaces", isOn: plane.applyToIsosurfaces)
            }
        }
    }

    private var enabledPlane: ClipPlane {
        var plane = state.clipPlane ?? ClipPlane()
        plane.enabled = true
        return plane
    }

    private var plane: Binding<ClipPlane> {
        Binding(get: { state.clipPlane ?? ClipPlane() }, set: { state.clipPlane = $0 })
    }
}
