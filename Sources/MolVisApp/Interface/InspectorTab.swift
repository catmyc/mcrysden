import Foundation

/// The sidebar's top-level groups, ordered as they appear in its tab strip.
enum InspectorTab: Int, CaseIterable, Identifiable {
    case structure, display, reciprocal, volume, analysis

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .structure: return "Structure"
        case .display: return "Display"
        case .reciprocal: return "Reciprocal"
        case .volume: return "Volume"
        case .analysis: return "Analysis"
        }
    }

    /// SF Symbol shown in the tab strip and the View menu.
    var symbolName: String {
        switch self {
        case .structure: return "cube"
        case .display: return "paintbrush"
        case .reciprocal: return "hexagon"
        case .volume: return "drop"
        case .analysis: return "chart.xyaxis.line"
        }
    }
}
