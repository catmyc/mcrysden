import SwiftUI

/// What the open structure is: formula, size, cell and density.
struct SummarySection: View {
    let state: SideBarState

    var body: some View {
        InspectorSection(.summary) {
            if let summary = state.structureSummary {
                ReadoutRow("Formula", summary.formula)
                ReadoutRow("Atoms", summary.isAsymmetricUnit ? "\(summary.atomCount) (asymmetric unit)" : "\(summary.atomCount)")
                if summary.isCrystal {
                    CellReadout(summary: summary)
                    ReadoutRow("Volume", Self.text(summary.cellVolume, decimals: 2, unit: "Å³"))
                    ReadoutRow("Density", Self.text(summary.density, decimals: 3, unit: "g/cm³"))
                }
            }
            FlowLayout {
                Button("Atom table…") { state.onShowAtomTable?() }
                Menu("Save as") {
                    Button("Project with view settings…") { saveProject() }
                    Section("Structure only") {
                        ForEach(StructureExportFormat.allCases, id: \.self) { format in
                            Button("\(format.label)…") { state.onExportStructure?(format) }
                        }
                    }
                }
                .fixedSize()
                .help("A project keeps the structure together with its view settings and saved views.")
            }
        }
    }

    private static func text(_ value: Double?, decimals: Int, unit: String) -> String {
        value.map { "\(DecimalFormat.fixed(decimals).string($0)) \(unit)" } ?? "—"
    }

    @MainActor private func saveProject() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "project.mvis"
        panel.allowsOtherFileTypes = true
        panel.begin { result in
            guard result == .OK, let url = panel.url else { return }
            state.onSaveProject?(url)
        }
    }
}

/// Cell lengths above cell angles, in three columns.
private struct CellReadout: View {
    let summary: StructureSummary

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 4) {
            GridRow {
                entry("a", summary.latticeA, 4)
                entry("b", summary.latticeB, 4)
                entry("c", summary.latticeC, 4)
                Text("Å").foregroundStyle(.secondary)
            }
            GridRow {
                entry("α", summary.alpha, 2)
                entry("β", summary.beta, 2)
                entry("γ", summary.gamma, 2)
                Text("°").foregroundStyle(.secondary)
            }
        }
    }

    private func entry(_ name: String, _ value: Double?, _ decimals: Int) -> some View {
        HStack(spacing: 4) {
            Text(name).foregroundStyle(.secondary)
            Text(value.map { DecimalFormat.fixed(decimals).string($0) } ?? "—")
                .monospacedDigit()
                .textSelection(.enabled)
        }
        .fixedSize()
    }
}

struct SymmetrySection: View {
    let state: SideBarState

    var body: some View {
        InspectorSection(.symmetry) {
            if let symmetry = state.crystalSymmetry?.symmetry {
                ReadoutRow("Space group", "\(symmetry.internationalSymbol) (No. \(symmetry.spaceGroupNumber))")
                ReadoutRow("Point group", symmetry.pointGroupSymbol)
                ReadoutRow("Lattice", Self.latticeName(symmetry.bravaisLattice))
                ReadoutRow("Sites", Self.wyckoffSites(symmetry.wyckoffLetters))
                ReadoutRow("Operations", "\(symmetry.symmetryOperations.count)")
                ReadoutRow("Tolerance", "\(DecimalFormat.decimals(5).string(symmetry.tolerance)) Å")
            } else {
                let reason = state.crystalSymmetry?.reasonDescription ?? "the structure was not analyzed"
                InspectorNote("Not determined. \(reason.asSentence)")
            }
        }
    }

    static func latticeName(_ lattice: CrystalBravaisLattice) -> String {
        let centering: String
        switch lattice.centering {
        case .primitive: centering = "primitive"
        case .baseA, .baseB, .baseC: centering = "base-centered"
        case .body: centering = "body-centered"
        case .face: centering = "face-centered"
        case .rhombohedral: centering = "rhombohedral"
        case .unknown: return lattice.system.label
        }
        return "\(lattice.system.label), \(centering)"
    }

    /// Atoms per Wyckoff letter, such as "4 a, 4 c". A big cell has thousands of
    /// atoms, so listing the letter of each one would be unreadable.
    static func wyckoffSites(_ letters: [String]) -> String {
        let counts = Dictionary(letters.map { ($0, 1) }, uniquingKeysWith: +)
        return counts.sorted { $0.key < $1.key }.map { "\($0.value) \($0.key)" }.joined(separator: ", ")
    }
}

struct SupercellSection: View {
    @Bindable var state: SideBarState

    var body: some View {
        InspectorSection(.supercell) {
            TripleIndexRow("Repeat along", names, counts, in: 1...6)
            PickerRow("Repeat unit", selection: $state.repetitionMode) {
                Text("Unit cell").tag(RepetitionMode.unitCell)
                Text("Asymmetric unit").tag(RepetitionMode.asymmetricUnit)
            }
            .disabled(state.n1 * state.n2 * state.n3 > 1)
            .help("Unit cell also draws the copies on cell faces, edges and corners. Asymmetric unit draws each atom once. Applies without a supercell.")
        }
    }

    /// Only periodic directions can be repeated, so a slab offers a and b.
    private var periodic: Int { min(3, max(1, state.periodicDimensions)) }
    private var names: [String] { Array(["a", "b", "c"].prefix(periodic)) }
    private var counts: [Binding<Int>] { Array([$state.n1, $state.n2, $state.n3].prefix(periodic)) }
}

struct SlabSection: View {
    @Bindable var state: SideBarState

    var body: some View {
        InspectorSection(.slab) {
            Toggle("Keep only the atoms between two planes", isOn: $state.slabEnabled)
            if state.slabEnabled {
                PlaneControls("Plane A, keeps atoms above it", [$state.slabA_h, $state.slabA_k, $state.slabA_l],
                              offset: $state.slabA_dist)
                PlaneControls("Plane B, keeps atoms below it", [$state.slabB_h, $state.slabB_k, $state.slabB_l],
                              offset: $state.slabB_dist)
            }
        }
    }
}

/// A lattice plane h k l and its position along the plane normal.
struct PlaneControls: View {
    private let label: String
    private let indices: () -> [Binding<Int>]
    private let offset: () -> Binding<Float>
    private let range: ClosedRange<Float>

    init(_ label: String, _ indices: @autoclosure @escaping () -> [Binding<Int>],
         offset: @autoclosure @escaping () -> Binding<Float>, in range: ClosedRange<Float> = -20...20) {
        self.label = label
        self.indices = indices
        self.offset = offset
        self.range = range
    }

    var body: some View {
        TripleIndexRow(label, ["h", "k", "l"], indices(), in: -8...8)
        SliderRow("Position", value: offset(), in: range)
            .help("0 passes through the cell origin; 1 is the next parallel lattice plane.")
    }
}

/// Cell choice, deformation and cluster cutting. They report into one status line.
struct CellToolsSection: View {
    @Bindable var state: SideBarState

    var body: some View {
        InspectorSection(.cellTools) {
            if state.isCrystal {
                PickerRow("Cell", selection: Binding(get: { state.cellRepresentation },
                                                     set: { state.onApplyBasisTransform?($0) })) {
                    ForEach(cells, id: \.self) { Text($0.label).tag($0) }
                }
                if !state.basisTransformHelp.isEmpty {
                    InspectorNote("Other cells need the symmetry, which could not be determined.")
                }
                InspectorSubheading("Deform the cell")
                DeformationMatrix(matrix: $state.deformationMatrix)
                FlowLayout {
                    Button("Apply") { state.onApplyDeformation?() }
                    Button("Reset to identity") { state.deformationMatrix = DeformationMatrix.identity }
                        .disabled(state.deformationMatrix == DeformationMatrix.identity)
                }
            }
            InspectorSubheading("Cut out a cluster")
            TripleNumberRow("Center (Å)", ["x", "y", "z"], axes($state.clusterCenter), in: -1000...1000)
            SliderRow("Radius", value: $state.clusterRadius, in: 1...20, step: 0.1, unit: "Å")
            Button("Cut cluster") { state.onCutCluster?() }
                .help("Keep only the atoms within the radius. Reopen the file to get the others back.")
            InspectorNote(state.structureToolsStatusText)
        }
    }

    /// The representations this structure has, plus the one that is shown now.
    private var cells: [CellRepresentation] {
        CellRepresentation.allCases.filter { cell in
            switch cell {
            case .input: return true
            case .primitive: return state.primitiveTransformAvailable || state.cellRepresentation == .primitive
            case .conventional: return state.conventionalTransformAvailable || state.cellRepresentation == .conventional
            }
        }
    }
}

/// The x, y and z of a vector as separate fields.
func axes(_ vector: Binding<SIMD3<Float>>) -> [Binding<Float>] { [vector.x, vector.y, vector.z] }

private struct DeformationMatrix: View {
    static let identity: [Float] = [1, 0, 0, 0, 1, 0, 0, 0, 1]
    @Binding var matrix: [Float]

    var body: some View {
        Grid(horizontalSpacing: 6, verticalSpacing: 4) {
            ForEach(0..<3, id: \.self) { row in
                GridRow {
                    ForEach(0..<3, id: \.self) { column in
                        NumberField("Row \(row + 1), column \(column + 1)", value: element(row * 3 + column),
                                    in: -100...100, format: .decimals(3))
                    }
                }
            }
        }
        .help("Each cell vector is multiplied by this matrix. 1.02 on the diagonal stretches by 2 percent; off-diagonal values shear.")
    }

    private func element(_ index: Int) -> Binding<Float> {
        Binding(element: index, of: $matrix, fallback: Self.identity[index])
    }
}

struct SurfaceBuilderSection: View {
    @Bindable var state: SideBarState

    var body: some View {
        InspectorSection(.surfaceBuilder) {
            if state.surfaceBuilderAvailable {
                TripleIndexRow("Surface plane", ["h", "k", "l"], [$state.surfaceH, $state.surfaceK, $state.surfaceL],
                               in: -8...8)
                StepperRow("Atomic layers", value: $state.surfaceLayers, in: 1...100)
                StepperRow("Copies", value: $state.surfaceStackCount, in: 1...10)
                    .help("How many times the layers repeat along the surface normal.")
                if state.surfaceTerminationOptions > 1 {
                    StepperRow("Top layer", value: termination, in: 1...state.surfaceTerminationOptions)
                        .help("Which atomic plane ends the slab.")
                }
                vacuum
                Button("Build surface") { state.onBuildSurface?() }
            } else if state.surfaceVacuumAdjustable {
                vacuum
            } else {
                InspectorNote("Needs a crystal that repeats in three directions.")
            }
            InspectorNote(state.surfaceStatusText)
        }
    }

    /// Counted from 1 here and from 0 in the builder.
    private var termination: Binding<Int> {
        Binding(get: { state.surfaceTermination + 1 }, set: { state.surfaceTermination = $0 - 1 })
    }

    /// Applies directly to a slab that is already open.
    private var vacuum: some View {
        SliderRow("Vacuum", value: Binding(get: { state.surfaceVacuum },
                                           set: { state.surfaceVacuum = $0; state.onSurfaceVacuumChange?() }),
                  in: 0...50, step: 0.1, unit: "Å")
    }
}

struct EditingSection: View {
    @Bindable var state: SideBarState

    var body: some View {
        InspectorSection(.editing) {
            if !state.structureEditingAvailable {
                InspectorNote("Editing needs a 1 × 1 × 1 supercell, no slab cut and at most 10,000 atoms.")
            }
            Group {
                if state.isCrystal { lattice }
                InspectorSubheading("Atoms")
                InspectorRow("Element") {
                    CommitTextField("Element", text: state.defectElementSymbol) { state.defectElementSymbol = $0 }
                        .frame(width: 44)
                }
                Button("Change selected atoms to this element") { state.onSubstituteSelected?() }
                TripleNumberRow(state.isCrystal ? "New atom at (fractional)" : "New atom at (Å)", ["x", "y", "z"],
                                [$state.interstitialFracX, $state.interstitialFracY, $state.interstitialFracZ],
                                in: -1000...1000, format: .decimals(3))
                Button("Insert atom") { state.onInsertInterstitial?() }
                InspectorSubheading("Move")
                TripleNumberRow("Shift (Å)", ["x", "y", "z"],
                                [$state.displaceDeltaX, $state.displaceDeltaY, $state.displaceDeltaZ],
                                in: -1000...1000, format: .decimals(3))
                PickerRow("Applies to", selection: $state.displaceAllAtoms) {
                    Text("All atoms").tag(true)
                    Text("Selected atoms").tag(false)
                }
                FlowLayout {
                    Button("Move") { state.onDisplaceAtoms?() }
                    Button("Delete selected atoms", role: .destructive) { state.onRemoveSelectedAtoms?() }
                }
            }
            .disabled(!state.structureEditingAvailable)
            InspectorNote(state.structureEditStatusText)
        }
    }

    @ViewBuilder private var lattice: some View {
        TripleNumberRow("Cell lengths (Å)", ["a", "b", "c"], [$state.latticeA, $state.latticeB, $state.latticeC],
                        in: 0.1...10_000, format: .fixed(4))
        TripleNumberRow("Cell angles (°)", ["α", "β", "γ"],
                        [$state.latticeAlpha, $state.latticeBeta, $state.latticeGamma], in: 1...179)
        FlowLayout {
            Button("Apply to cell") { state.onApplyLattice?() }
            Button("Reset") { state.onResetLattice?() }
                .help("Show the current cell again.")
        }
    }
}

struct ComparisonSection: View {
    @Bindable var state: SideBarState

    var body: some View {
        InspectorSection(.comparison) {
            Button("Compare with a file…") { state.onShowComparison?() }
            if !state.comparisonStatusText.isEmpty {
                InspectorNote(state.comparisonStatusText)
                Toggle("Show displacement arrows", isOn: $state.showComparisonArrows)
                    .disabled(state.comparisonCalculating)
                FlowLayout {
                    Button("Export CSV…") { state.onExportComparisonCSV?() }
                        .disabled(state.comparisonCalculating)
                    Button("End comparison") { state.onClearComparison?() }
                }
            }
        }
    }
}
