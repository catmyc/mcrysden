import SwiftUI

/// Playback controls under the viewport, shown while the file has more than one frame.
struct PlaybackBar: View {
    @Bindable var state: SideBarState

    /// Speed 1 stands for ten frames per second.
    private static let frameRates = [1, 2, 5, 10, 15, 24, 30, 60]

    var body: some View {
        if state.frameCount > 1 {
            HStack(spacing: 10) {
                transport
                Slider(value: position, in: 0...Double(lastFrame)) { Text("Frame") }
                    .labelsHidden()
                    .help("Drag to another frame")
                frameNumber
                speedMenu
                Toggle(isOn: $state.loopPlayback) { Image(systemName: "repeat") }
                    .toggleStyle(.button)
                    .help("Start again after the last frame")
                    .accessibilityLabel("Repeat")
            }
            .controlSize(.small)
            .font(.system(size: 11))
            .padding(.horizontal, 12)
            .frame(height: 36)
            .frame(maxWidth: .infinity)
            .background(.bar)
            .overlay(alignment: .top) { Divider() }
        }
    }

    private var lastFrame: Int { state.frameCount - 1 }

    private var position: Binding<Double> {
        Binding(get: { Double(state.frameIndex) }, set: { show(Int($0.rounded())) })
    }

    /// Setting the index reads the frame from the file, so set it only when it changes.
    private func show(_ frame: Int) {
        let frame = min(max(0, frame), lastFrame)
        if frame != state.frameIndex { state.frameIndex = frame }
    }

    private var transport: some View {
        HStack(spacing: 2) {
            button("backward.end.fill", "First frame (Home)", isEnabled: state.frameIndex > 0) { show(0) }
            button("backward.frame.fill", "Previous frame (Left Arrow)", isEnabled: state.frameIndex > 0) {
                show(state.frameIndex - 1)
            }
            button(state.isPlaying ? "pause.fill" : "play.fill", state.isPlaying ? "Pause (Space)" : "Play (Space)") {
                state.isPlaying.toggle()
            }
            button("forward.frame.fill", "Next frame (Right Arrow)", isEnabled: state.frameIndex < lastFrame) {
                show(state.frameIndex + 1)
            }
            button("forward.end.fill", "Last frame (End)", isEnabled: state.frameIndex < lastFrame) { show(lastFrame) }
        }
    }

    private func button(_ symbol: String, _ help: String, isEnabled: Bool = true,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).frame(width: 22, height: 20) }
            .buttonStyle(.borderless)
            .disabled(!isEnabled)
            .help(help)
            .accessibilityLabel(help)
    }

    /// Takes the space of the longest number, so that the slider does not move while playing.
    private var frameNumber: some View {
        Text(verbatim: "Frame \(state.frameCount) of \(state.frameCount)")
            .hidden()
            .overlay(alignment: .trailing) { Text(verbatim: "Frame \(state.frameIndex + 1) of \(state.frameCount)") }
            .monospacedDigit()
            .fixedSize()
    }

    private var speedMenu: some View {
        Menu {
            ForEach(Self.frameRates, id: \.self) { rate in
                Button("\(rate) frames per second") { state.playbackSpeed = Float(rate) / 10 }
            }
        } label: {
            Text(verbatim: "\(max(1, Int((state.playbackSpeed * 10).rounded()))) fps")
        }
        .fixedSize()
        .help("Frames per second")
    }
}
