import SwiftUI

/// The slim bar along the bottom of the window.
struct StatusBar: View {
    let model: ShellModel
    let state: SideBarState

    var body: some View {
        HStack(spacing: 7) {
            if model.openingFile != nil {
                ProgressView().controlSize(.mini)
            } else {
                Image(systemName: model.status.symbol).foregroundStyle(.secondary)
            }
            Text(model.status.text).layoutPriority(1)
            Text(model.status.hint).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            // The values under the pointer in a plot.
            if !state.electronicStructureCursorText.isEmpty {
                Text(state.electronicStructureCursorText).monospacedDigit().layoutPriority(2)
            }
        }
        .font(.system(size: 11))
        .lineLimit(1)
        .padding(.horizontal, 12)
        .frame(height: 26)
        .frame(maxWidth: .infinity)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
        .accessibilityElement(children: .combine)
    }
}
