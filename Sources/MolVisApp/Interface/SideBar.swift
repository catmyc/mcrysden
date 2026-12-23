import SwiftUI

/// The inspector beside the viewport: a tab strip above the sections of one tab.
///
/// Only the chosen tab exists, and each section is a view of its own. As
/// `SideBarState` is `@Observable`, a change updates just the rows that read the
/// changed property. Reading other state in this view would undo that.
struct SideBar: View {
    @Bindable var state: SideBarState

    var body: some View {
        VStack(spacing: 0) {
            InspectorTabStrip(selection: $state.inspectorTab)
                .padding(.horizontal, InspectorLayout.margin)
                .padding(.top, 8)
            Text(state.inspectorTab.title)
                .foregroundStyle(.secondary)
                .padding(.vertical, 4)
                // The tab strip already says it to VoiceOver.
                .accessibilityHidden(true)
            Divider()
            ScrollView {
                InspectorTabContent(state: state, tab: state.inspectorTab)
            }
            // A new identity makes the next tab start at its top.
            .id(state.inspectorTab)
        }
        .font(.system(size: 11))
        .controlSize(.small)
        // With every limit given, AppKit's size queries are answered here. They would
        // otherwise measure all sections several times for each tick of a slider.
        .frame(minWidth: 240, idealWidth: 260, maxWidth: .infinity,
               minHeight: 200, idealHeight: 600, maxHeight: .infinity)
    }
}

/// The tabs as a row of icons.
///
/// An AppKit control, because with SwiftUI's segmented picker VoiceOver reads the
/// names of the symbols, such as "Depth Effect", and not those of the tabs.
private struct InspectorTabStrip: NSViewRepresentable {
    @Binding var selection: InspectorTab

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl()
        control.segmentCount = InspectorTab.allCases.count
        control.trackingMode = .selectOne
        control.segmentDistribution = .fillEqually
        control.target = context.coordinator
        control.action = #selector(Coordinator.segmentClicked(_:))
        control.setAccessibilityLabel("Inspector tab")
        control.setContentHuggingPriority(.defaultLow, for: .horizontal)
        for tab in InspectorTab.allCases {
            let icon = NSImage(systemSymbolName: tab.symbolName, accessibilityDescription: tab.title)
            control.setImage(icon, forSegment: tab.rawValue)
            control.setToolTip(tab.title, forSegment: tab.rawValue)
        }
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.selection = $selection
        control.selectedSegment = selection.rawValue
    }

    func makeCoordinator() -> Coordinator { Coordinator(selection: $selection) }

    final class Coordinator: NSObject {
        var selection: Binding<InspectorTab>

        init(selection: Binding<InspectorTab>) { self.selection = selection }

        @MainActor @objc func segmentClicked(_ control: NSSegmentedControl) {
            guard let tab = InspectorTab(rawValue: control.selectedSegment) else { return }
            selection.wrappedValue = tab
        }
    }
}
