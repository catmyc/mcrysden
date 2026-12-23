import SwiftUI

struct BrillouinZoneSection: View {
    @Bindable var state: SideBarState

    var body: some View {
        InspectorSection(.brillouinZone) {
            Toggle("Show Brillouin zone", isOn: $state.showBrillouinZone)
            Toggle("Pick k-points in the viewport", isOn: $state.editKPathOnBZ)
                .disabled(!state.reciprocalEditorAvailable)
            if let reason = state.reciprocalEditorStatusText {
                InspectorNote("Picking is not available: \(reason)")
            } else if state.editKPathOnBZ {
                InspectorNote("Click a white cross to add that point to the path. Drag to turn the zone.")
            }
        }
    }
}

/// The k-path: its points, the editor of the selected point, and import and export.
struct KPathSection: View {
    @Bindable var state: SideBarState

    var body: some View {
        InspectorSection(.kPath) {
            if state.kPathPoints.isEmpty {
                InspectorNote("The path is empty. Pick points in the viewport, import a file or use the standard path.")
            } else {
                // Lazy: an imported path can have a thousand points.
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(state.kPathPoints.indices, id: \.self) { KPathPointRow(state: state, index: $0) }
                }
                ReadoutRow("Path length", KPathText.distance(state.kPathTotalDistance))
            }
            FlowLayout {
                Button("Undo") { state.undoLast() }.disabled(!state.canUndo)
                Button("Standard path") { state.resetToDefault() }
                    .help("Use the high-symmetry path recommended for this lattice.")
                Button("Clear path") { state.clear() }.disabled(state.kPathPoints.isEmpty)
                Button("Import…") { state.onImportKPath?() }
                    .help("Read a path from Quantum ESPRESSO K_POINTS, VASP KPOINTS, Wannier90 or an XCrySDen .kpf file.")
                KPathExportMenu(state: state)
            }
            StepperRow("Points per line", value: $state.kPathSampling, in: 2...200)
                .help("How many k-points an exported file gets between two points of the path.")
        }
    }
}

enum KPathText {
    static func distance(_ value: Float?) -> String {
        guard let value, value.isFinite else { return "—" }
        return "\(DecimalFormat.fixed(3).string(value)) Å⁻¹"
    }

    static func name(_ point: KPoint, at index: Int) -> String {
        point.label.isEmpty ? "point \(index + 1)" : point.label
    }
}

/// One point of the path. Clicking it opens its editor.
private struct KPathPointRow: View {
    let state: SideBarState
    let index: Int

    var body: some View {
        // The row can outlive its point while the list is being updated.
        if state.kPathPoints.indices.contains(index) {
            let point = state.kPathPoints[index]
            let isSelected = state.selectedKPathIndex == index
            VStack(alignment: .leading, spacing: 6) {
                summary(point, isSelected: isSelected)
                if isSelected { KPathPointEditor(state: state, index: index, point: point) }
                if state.kPathBreaks.contains(index), index + 1 < state.kPathPoints.count { breakMarker }
            }
            .background(isSelected ? Color.accentColor.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 5))
        }
    }

    private func summary(_ point: KPoint, isSelected: Bool) -> some View {
        Button { state.selectKPathPoint(isSelected ? nil : index) } label: {
            HStack(spacing: 6) {
                Text("\(index + 1)").foregroundStyle(.secondary).frame(width: 22, alignment: .trailing)
                Text(point.label).fontWeight(.medium).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                ForEach(0..<3, id: \.self) { axis in
                    Text(DecimalFormat.fixed(3).string(point.frac[axis])).frame(width: 42, alignment: .trailing)
                }
            }
            .monospacedDigit()
            .padding(.horizontal, 4)
            .frame(height: 22)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityText(point))
        .accessibilityHint(isSelected ? "Closes the editor" : "Edits this point")
    }

    private func accessibilityText(_ point: KPoint) -> String {
        let coordinates = (0..<3).map { DecimalFormat.fixed(3).string(point.frac[$0]) }.joined(separator: ", ")
        return "\(KPathText.name(point, at: index)), \(coordinates)"
    }

    private var breakMarker: some View {
        HStack(spacing: 6) {
            VStack { Divider() }
            Text("not connected").foregroundStyle(.secondary).fixedSize()
            VStack { Divider() }
        }
        .padding(.horizontal, 4)
        .frame(height: 16)
    }
}

private struct KPathPointEditor: View {
    let state: SideBarState
    let index: Int
    let point: KPoint

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            InspectorRow("Label") {
                CommitTextField("Label", text: point.label) { update(label: $0) }.frame(width: 72)
            }
            // Digits beyond these are kept, because an unchanged field writes nothing.
            TripleNumberRow("Coordinates (fractional)", ["x", "y", "z"], (0..<3).map(coordinate), in: -1000...1000, format: .fixed(5))
            if let distance = state.kPathDistanceReadouts.element(at: index), !distance.isComponentStart {
                ReadoutRow("From previous", KPathText.distance(distance.incomingDistance))
            }
            FlowLayout {
                Button("Up") { state.moveUp(at: index) }
                    .disabled(index == 0)
                    .accessibilityLabel("Move point up")
                Button("Down") { state.moveDown(at: index) }
                    .disabled(index + 1 >= state.kPathPoints.count)
                    .accessibilityLabel("Move point down")
                Button(isBroken ? "Connect to next" : "Disconnect from next") { state.toggleBreak(at: index) }
                    .disabled(index + 1 >= state.kPathPoints.count)
                Button("Delete point", role: .destructive) { state.remove(at: index) }
            }
        }
        .padding([.horizontal, .bottom], 6)
    }

    private var isBroken: Bool { state.kPathBreaks.contains(index) }

    private func coordinate(_ axis: Int) -> Binding<Float> {
        Binding(get: { point.frac[axis] }, set: { value in
            var changed = point.frac
            changed[axis] = value
            state.updateKPathPoint(at: index, fractionalCoordinate: changed, label: point.label)
        })
    }

    private func update(label: String) {
        state.updateKPathPoint(at: index, fractionalCoordinate: point.frac, label: label)
    }
}

private struct KPathExportMenu: View {
    let state: SideBarState

    private static let formats: [(KPathExportFormat, String)] = [
        (.qe, "Quantum ESPRESSO, all points (crystal)"),
        (.qeCrystalB, "Quantum ESPRESSO, band path (crystal_b)"),
        (.qeTpibaB, "Quantum ESPRESSO, band path (tpiba_b)"),
        (.vasp, "VASP KPOINTS"),
        (.wannier90, "Wannier90 kpoint_path"),
        (.kpf, "XCrySDen .kpf"),
    ]

    var body: some View {
        Menu("Export") {
            let path = KPath(points: state.kPathPoints, breaks: state.kPathBreaks)
            ForEach(Self.formats, id: \.0) { format, name in
                let isPossible = KPathExport.isEnabledInEditor(path, as: format)
                Button(isPossible ? "\(name)…" : name) { state.onExportKPath?(path, format) }
                    .disabled(!isPossible)
                    .help(KPathExport.editorHelp(path, as: format))
            }
        }
        .fixedSize()
        .disabled(state.kPathPoints.isEmpty)
    }
}
