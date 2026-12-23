import SwiftUI

/// Projection and standard directions.
struct ViewSection: View {
    @Bindable var state: SideBarState

    var body: some View {
        InspectorSection(.view) {
            PickerRow("Projection", selection: $state.orthographic) {
                Text("Orthographic").tag(true)
                Text("Perspective").tag(false)
            }
            if state.isCrystal {
                InspectorRow("Look along") {
                    FlowLayout(spacing: 4) {
                        ForEach(StandardCrystalView.allCases, id: \.self) { direction in
                            Button(direction.label) { state.onStandardCrystalView?(direction) }
                                .accessibilityLabel("Look along \(direction.label)")
                        }
                    }
                    .disabled(!state.standardCrystalViewAvailable)
                    .help(state.standardCrystalViewHelp)
                }
            }
            Button("Reset view") { state.onResetView?() }
        }
    }
}

/// Camera positions stored with the project, one short line per slot.
struct SavedViewsSection: View {
    let state: SideBarState

    var body: some View {
        InspectorSection(.savedViews) {
            ForEach(0..<CameraBookmark.slotCount, id: \.self) { slot in
                HStack(spacing: 6) {
                    CommitTextField("Name of saved view \(slot + 1)", text: state.cameraBookmarkName(at: slot)) {
                        state.setCameraBookmarkName(at: slot, to: $0)
                    }
                    if state.cameraBookmarkIsAvailable(at: slot) {
                        Button("Show") { state.onRecallCameraBookmark?(slot) }
                        Menu("Change") {
                            Button("Replace with current view") { state.onSaveCameraBookmark?(slot) }
                            Button("Delete view", role: .destructive) { state.onClearCameraBookmark?(slot) }
                        }
                        .fixedSize()
                    } else {
                        Button("Save current view") { state.onSaveCameraBookmark?(slot) }
                    }
                }
            }
        }
    }
}

struct StereoSection: View {
    @Bindable var state: SideBarState

    var body: some View {
        InspectorSection(.stereo) {
            PickerRow("Glasses", selection: $state.anaglyphMode) {
                Text("Off").tag(AnaglyphMode.off)
                Text("Red and cyan").tag(AnaglyphMode.redCyan)
                Text("Green and magenta").tag(AnaglyphMode.greenMagenta)
            }
        }
    }
}
