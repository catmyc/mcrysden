import SwiftUI

extension InspectorTab {
    /// The sections that have something to act on in the open document, in order.
    func sections(for state: SideBarState) -> [InspectorSectionID] {
        let atoms = state.hasAtoms, crystal = state.isCrystal
        let candidates: [(InspectorSectionID, Bool)]
        switch self {
        case .structure:
            candidates = [
                (.summary, atoms), (.symmetry, atoms && crystal), (.supercell, atoms && crystal),
                (.slab, atoms && crystal), (.cellTools, atoms), (.surfaceBuilder, atoms && crystal),
                (.editing, atoms), (.comparison, atoms),
            ]
        case .display:
            let drawn = !state.showsOnlyGraph
            candidates = [
                (.style, atoms), (.visibility, drawn), (.elements, atoms), (.view, drawn), (.savedViews, drawn),
                (.lights, drawn), (.background, drawn), (.quality, drawn), (.clipping, crystal),
                (.hydrogenBonds, atoms), (.stereo, drawn),
            ]
        case .reciprocal:
            candidates = [(.brillouinZone, crystal), (.kPath, crystal)]
        case .volume:
            let field = state.hasScalarField
            candidates = [
                (.isosurface, field), (.colorPlane, state.hasGrid2D), (.slices, field && crystal),
                (.fermiSurface, state.hasFermiSurface), (.region, field), (.molecularSurface, atoms),
            ]
        case .analysis:
            candidates = [
                (.electronic, state.electronicStructureEnabled), (.bandSurface, !state.bandSurfaceCandidates.isEmpty),
                (.animation, state.frameCount > 1), (.forces, state.hasForceSet), (.measurement, atoms),
                (.coordination, atoms), (.xrd, atoms && crystal),
            ]
        }
        return candidates.filter { $0.1 }.map { $0.0 }
    }

    /// What to say when the open document lacks what this tab is for, and which
    /// files have it. Nil when it lacks nothing.
    func missingContent(in state: SideBarState) -> (title: String, detail: String)? {
        let onlyGraph = "This file contains only a graph. Its settings are in the Analysis tab."
        switch self {
        case .structure where state.showsOnlyGraph:
            return ("No structure", onlyGraph)
        case .structure where !state.hasAtoms:
            return ("No structure", "Open a structure, such as an XSF, CIF, XYZ, PDB or POSCAR file, or the input or output of a calculation.")
        case .display where state.showsOnlyGraph:
            return ("Nothing to style", onlyGraph)
        case .reciprocal where !state.isCrystal:
            return ("No reciprocal lattice", "The Brillouin zone and the k-path need a crystal: a file with cell vectors, such as XSF, CIF, POSCAR or Quantum ESPRESSO.")
        case .volume where !(state.hasScalarField || state.hasGrid2D || state.hasFermiSurface):
            return ("No volume data", "Isosurfaces, slices and Fermi surfaces need data on a grid: a Gaussian cube file, an XSF file with a data grid, or a BXSF file.")
        case .analysis where sections(for: state).isEmpty:
            return ("Nothing to analyze", "Open a structure to measure it, or a band structure or density of states to read its energies.")
        default:
            return nil
        }
    }
}

extension SideBarState {
    /// A band structure or density of states without a structure covers the
    /// viewport with its graph, so nothing is drawn that could be styled.
    var showsOnlyGraph: Bool {
        electronicStructureEnabled && !hasAtoms && !isCrystal && !hasScalarField && !hasGrid2D && !hasFermiSurface
    }
}

/// The content of the chosen tab.
struct InspectorTabContent: View {
    let state: SideBarState
    let tab: InspectorTab

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            if let missing = tab.missingContent(in: state) {
                EmptyTabMessage(title: missing.title, detail: missing.detail)
            }
            ForEach(tab.sections(for: state), id: \.self) { InspectorSectionContent(section: $0, state: state) }
        }
    }
}

/// One `View` struct per section, so that a change updates only the sections that read it.
private struct InspectorSectionContent: View {
    let section: InspectorSectionID
    let state: SideBarState

    var body: some View {
        switch section {
        case .summary: SummarySection(state: state)
        case .symmetry: SymmetrySection(state: state)
        case .supercell: SupercellSection(state: state)
        case .slab: SlabSection(state: state)
        case .cellTools: CellToolsSection(state: state)
        case .surfaceBuilder: SurfaceBuilderSection(state: state)
        case .editing: EditingSection(state: state)
        case .comparison: ComparisonSection(state: state)
        case .style: StyleSection(state: state)
        case .visibility: VisibilitySection(state: state)
        case .elements: ElementsSection(state: state)
        case .view: ViewSection(state: state)
        case .savedViews: SavedViewsSection(state: state)
        case .lights: LightsSection(state: state)
        case .background: BackgroundSection(state: state)
        case .quality: QualitySection(state: state)
        case .clipping: ClippingSection(state: state)
        case .hydrogenBonds: HydrogenBondSection(state: state)
        case .stereo: StereoSection(state: state)
        case .brillouinZone: BrillouinZoneSection(state: state)
        case .kPath: KPathSection(state: state)
        case .isosurface: IsosurfaceSection(state: state)
        case .colorPlane: ColorPlaneSection(state: state)
        case .slices: SlicesSection(state: state)
        case .fermiSurface: FermiSurfaceSection(state: state)
        case .molecularSurface: MolecularSurfaceSection(state: state)
        case .region: RegionSection(state: state)
        case .electronic: ElectronicSection(state: state)
        case .bandSurface: BandSurfaceSection(state: state)
        case .animation: AnimationSection(state: state)
        case .forces: ForcesSection(state: state)
        case .measurement: MeasurementSection(state: state)
        case .coordination: CoordinationSection(state: state)
        case .xrd: PowderDiffractionSection(state: state)
        }
    }
}
