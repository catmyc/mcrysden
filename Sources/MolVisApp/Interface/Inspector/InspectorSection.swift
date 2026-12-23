import SwiftUI

/// The inspector's collapsible sections. The raw value is the preference that
/// remembers whether the section is open, so keep it stable. (It says "Collapsed",
/// but a stored `true` means open.)
enum InspectorSectionID: String, CaseIterable {
    // Structure
    case summary = "SideBarCollapsed.structureSummary"
    case symmetry = "SideBarCollapsed.symmetry"
    case supercell = "SideBarCollapsed.supercell"
    case slab = "SideBarCollapsed.slab"
    case cellTools = "SideBarCollapsed.structureTools"
    case surfaceBuilder = "SideBarCollapsed.surfaceBuilder"
    case editing = "SideBarCollapsed.editing"
    case comparison = "SideBarCollapsed.comparison"
    // Display
    case style = "SideBarCollapsed.display"
    case visibility = "SideBarCollapsed.appearance"
    case elements = "SideBarCollapsed.elementOverrides"
    case view = "SideBarCollapsed.view"
    case savedViews = "SideBarCollapsed.savedViews"
    case lights = "SideBarCollapsed.lighting"
    case background = "SideBarCollapsed.background"
    case quality = "SideBarCollapsed.rendering"
    case clipping = "SideBarCollapsed.clipping"
    case hydrogenBonds = "SideBarCollapsed.hBonds"
    case stereo = "SideBarCollapsed.stereo"
    // Reciprocal
    case brillouinZone = "SideBarCollapsed.brillouinZone"
    case kPath = "SideBarCollapsed.kPath"
    // Volume
    case isosurface = "SideBarCollapsed.isosurface"
    case colorPlane = "SideBarCollapsed.colorPlane"
    case slices = "SideBarCollapsed.volumeSlices"
    case fermiSurface = "SideBarCollapsed.fermiSurface"
    case molecularSurface = "SideBarCollapsed.molecularSurface"
    case region = "SideBarCollapsed.region"
    // Analysis
    case measurement = "SideBarCollapsed.measurement"
    case coordination = "SideBarCollapsed.coordination"
    case electronic = "SideBarCollapsed.electronicStructure"
    case bandSurface = "SideBarCollapsed.bandSurface"
    case xrd = "SideBarCollapsed.xrd"
    case forces = "SideBarCollapsed.forces"
    case animation = "SideBarCollapsed.animation"

    var title: String {
        switch self {
        case .summary: return "Summary"
        case .symmetry: return "Symmetry"
        case .supercell: return "Supercell"
        case .slab: return "Slab cut"
        case .cellTools: return "Cell and cluster tools"
        case .surfaceBuilder: return "Surface builder"
        case .editing: return "Edit structure"
        case .comparison: return "Compare structures"
        case .style: return "Style"
        case .visibility: return "Show"
        case .elements: return "Elements"
        case .view: return "View"
        case .savedViews: return "Saved views"
        case .lights: return "Lights"
        case .background: return "Background"
        case .quality: return "Quality"
        case .clipping: return "Clipping plane"
        case .hydrogenBonds: return "Hydrogen bonds"
        case .stereo: return "3D glasses"
        case .brillouinZone: return "Brillouin zone"
        case .kPath: return "K-path"
        case .isosurface: return "Isosurface"
        case .colorPlane: return "Color plane"
        case .slices: return "Slices"
        case .fermiSurface: return "Fermi surface"
        case .molecularSurface: return "Molecular surface"
        case .region: return "Integral over a region"
        case .measurement: return "Measure"
        case .coordination: return "Coordination"
        case .electronic: return "Bands and DOS"
        case .bandSurface: return "Band surface"
        case .xrd: return "Powder diffraction"
        case .forces: return "Forces"
        case .animation: return "Animation"
        }
    }

    /// Specialist tools start closed, so that a tab opens on what is used most.
    var opensByDefault: Bool {
        switch self {
        case .slab, .cellTools, .surfaceBuilder, .editing, .comparison, .savedViews, .lights, .background,
             .quality, .clipping, .hydrogenBonds, .stereo, .region:
            return false
        default:
            return true
        }
    }
}

/// A titled group of controls that remembers whether it is open.
struct InspectorSection<Content: View>: View {
    private let section: InspectorSectionID
    private let content: () -> Content
    @AppStorage private var isOpen: Bool

    init(_ section: InspectorSectionID, @ViewBuilder content: @escaping () -> Content) {
        self.section = section
        self.content = content
        _isOpen = AppStorage(wrappedValue: section.opensByDefault, section.rawValue)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            // Built only while open, so that closed sections cost nothing.
            if isOpen { content() }
        }
        .padding(.horizontal, InspectorLayout.margin)
        .padding(.bottom, isOpen ? 12 : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
        Divider()
    }

    private var header: some View {
        Button { isOpen.toggle() } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
                    .frame(width: 10)
                Text(section.title).font(.system(size: 12, weight: .semibold))
                Spacer(minLength: 0)
            }
            .frame(height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isHeader)
        .accessibilityValue(isOpen ? "open" : "closed")
    }
}

/// Shown when a tab has nothing to act on: what is missing and which files have it.
struct EmptyTabMessage: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(spacing: 6) {
            Text(title).font(.system(size: 13, weight: .semibold))
            Text(detail)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 20)
        .padding(.vertical, 24)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}
