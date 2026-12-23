import SwiftUI

/// The panel in the corner of the viewport with the selected atoms and the measured value.
struct SelectionPanel: View {
    let model: ShellModel
    let copy: () -> Void
    let clear: () -> Void

    @AppStorage("ViewerPanelShowsFractional") private var showsFractional = false

    var body: some View {
        if let readout = model.readout {
            VStack(alignment: .leading, spacing: 8) {
                header(readout)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        AtomGrid(readout: readout, showsFractional: showsFractional)
                        ForEach(readout.coordination) { CoordinationList(entry: $0) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: 220)
                .fixedSize(horizontal: false, vertical: true)
            }
            .font(.system(size: 11))
            .textSelection(.enabled)
            .padding(12)
            .frame(width: 256)
            .floatingPanel()
        }
    }

    private func header(_ readout: SelectionReadout) -> some View {
        HStack(alignment: .top, spacing: 4) {
            if let measurement = readout.measurement {
                VStack(alignment: .leading, spacing: 2) {
                    Text(measurement.value).font(.system(size: 20, weight: .semibold)).monospacedDigit()
                    Text("\(measurement.mode.label) \(measurement.names.joined(separator: " – "))")
                        .foregroundStyle(.secondary)
                }
            } else {
                Text(verbatim: readout.selectedCount == 1 ? "1 atom" : "\(readout.selectedCount) atoms")
                    .font(.system(size: 13, weight: .semibold))
            }
            Spacer(minLength: 4)
            if readout.atoms.contains(where: { $0.fractional != nil }) { unitPicker }
            button("doc.on.doc", "Copy all values as text", copy)
            button("xmark", "Clear the selection", clear)
        }
    }

    private var unitPicker: some View {
        Picker("Coordinates", selection: $showsFractional) {
            Text("Å").tag(false).help("Cartesian coordinates in angstrom")
            Text("abc").tag(true).help("Fractions of the lattice vectors")
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.small)
        .fixedSize()
    }

    private func button(_ symbol: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).frame(width: 18, height: 18) }
            .buttonStyle(.borderless)
            .help(help)
            .accessibilityLabel(help)
    }
}

/// One row per selected atom.
private struct AtomGrid: View {
    let readout: SelectionReadout
    let showsFractional: Bool

    var body: some View {
        Grid(alignment: .trailing, horizontalSpacing: 8, verticalSpacing: 3) {
            GridRow {
                Text("Atom").gridColumnAlignment(.leading)
                ForEach(showsFractional ? ["a", "b", "c"] : ["x", "y", "z"], id: \.self) { Text($0) }
            }
            .foregroundStyle(.secondary)
            ForEach(readout.atoms, content: row)
        }
        if readout.omittedAtoms > 0 {
            Text(verbatim: "… and \(readout.omittedAtoms) more").foregroundStyle(.secondary)
        }
    }

    private func row(_ atom: SelectionReadout.AtomRow) -> some View {
        GridRow {
            HStack(spacing: 5) {
                ElementDot(atomicNumber: atom.atomicNumber)
                Text(atom.name).fixedSize()
            }
            let numbers = SelectionReadout.numbers(showsFractional ? atom.fractional ?? atom.position : atom.position)
            ForEach(numbers.indices, id: \.self) { Text(numbers[$0]).monospacedDigit().fixedSize() }
        }
    }
}

/// The neighbours of one atom, nearest first.
private struct CoordinationList: View {
    let entry: SelectionReadout.Coordination

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: "\(entry.name): coordination number \(entry.number)").fontWeight(.medium)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 2) {
                ForEach(entry.neighbours.indices, id: \.self) { index in
                    let neighbour = entry.neighbours[index]
                    GridRow {
                        Text(neighbour.name)
                        Text(SelectionReadout.number(neighbour.distance) + " Å").monospacedDigit()
                        Text(neighbour.image.isEmpty ? "" : "cell \(neighbour.image)").foregroundStyle(.secondary)
                    }
                }
            }
            if entry.omitted > 0 { Text("… and \(entry.omitted) more").foregroundStyle(.secondary) }
        }
    }
}

private struct ElementDot: View {
    let atomicNumber: Int

    var body: some View {
        let color = ElementTable.color(atomicNumber)
        Circle()
            .fill(Color(red: Double(color.x), green: Double(color.y), blue: Double(color.z)))
            .overlay { Circle().strokeBorder(.primary.opacity(0.25)) }
            .frame(width: 9, height: 9)
    }
}
