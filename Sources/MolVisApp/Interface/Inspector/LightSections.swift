import SwiftUI

/// The light sources as the inspector shows them.
///
/// A scene without a light list has one white light of normal brightness, whose
/// direction lives in `lighting`. Showing that light as the first entry gives one
/// place for its direction. The list is created only when it is needed.
extension SideBarState {
    static let maxLights = 6

    var lightCount: Int { max(1, lights.count) }

    func light(at index: Int) -> SceneLightSource {
        if lights.indices.contains(index) { return lights[index] }
        return SceneLightSource(azimuth: lighting.azimuth, elevation: lighting.elevation)
    }

    func setLight(_ light: SceneLightSource, at index: Int) {
        if lights.indices.contains(index) {
            lights[index] = light
        } else if lights.isEmpty {
            let differsOnlyInDirection = light
                == SceneLightSource(azimuth: light.azimuth, elevation: light.elevation)
            if differsOnlyInDirection {
                var changed = lighting
                changed.azimuth = light.azimuth
                changed.elevation = light.elevation
                lighting = changed
            } else {
                lights = [light]
            }
        }
    }

    func addLight() {
        guard lightCount < Self.maxLights else { return }
        lights = (0..<lightCount).map(light(at:)) + [SceneLightSource()]
    }

    func removeLight(at index: Int) {
        guard lights.count > 1, lights.indices.contains(index) else { return }
        lights.remove(at: index)
    }
}

struct LightsSection: View {
    @Bindable var state: SideBarState

    var body: some View {
        InspectorSection(.lights) {
            SliderRow("Ambient", value: $state.lighting.ambient, in: 0...1)
                .help("Light that reaches every surface, also those facing away.")
            SliderRow("Diffuse", value: $state.lighting.diffuse, in: 0...1)
                .help("Light on surfaces that face a light source.")
            SliderRow("Highlight", value: $state.lighting.specular, in: 0...1)
                .help("Strength of the bright spot on shiny surfaces.")
            SliderRow("Sharpness", value: $state.lighting.shininess, in: 1...128, step: 1, format: .decimals(0))
                .help("A higher value makes the bright spot smaller.")
            ForEach(0..<state.lightCount, id: \.self) { LightControls(state: state, index: $0) }
            Button("Add light") { state.addLight() }
                .disabled(state.lightCount >= SideBarState.maxLights)
        }
    }
}

private struct LightControls: View {
    let state: SideBarState
    let index: Int

    private var light: Binding<SceneLightSource> {
        Binding(get: { state.light(at: index) }, set: { state.setLight($0, at: index) })
    }

    var body: some View {
        HStack {
            // Turning off the only light would leave the scene dark for no reason.
            if state.lightCount > 1 || !light.wrappedValue.enabled {
                Toggle(isOn: light.enabled) { Text("Light \(index + 1)").fontWeight(.semibold) }
            } else {
                Text("Light").fontWeight(.semibold)
            }
            Spacer()
            if state.lightCount > 1 {
                Button("Remove") { state.removeLight(at: index) }
                    .accessibilityLabel("Remove light \(index + 1)")
            }
        }
        .padding(.top, 6)
        SliderRow("Azimuth", value: light.azimuth, in: 0...360, step: 1, format: .decimals(0), unit: "°")
            .help("Direction of the light around the screen, counted from the right.")
        SliderRow("Elevation", value: light.elevation, in: -90...90, step: 1, format: .decimals(0), unit: "°")
            .help("90° shines from the viewer, 0° from the side.")
        SliderRow("Brightness", value: light.intensity, in: 0...3)
        ColorRow("Color", hex: light.colorHex)
    }
}

struct BackgroundSection: View {
    @Bindable var state: SideBarState

    var body: some View {
        InspectorSection(.background) {
            PickerRow("Fill", selection: $state.backgroundType) {
                Text("Color").tag(BackgroundType.solid)
                Text("Gradient").tag(BackgroundType.gradient_top)
                Text("Image").tag(BackgroundType.image)
            }
            switch state.backgroundType {
            case .solid:
                ColorRow("Color", hex: $state.backgroundHex)
            case .gradient_top:
                ColorRow("Top", hex: $state.backgroundHex)
                ColorRow("Bottom", hex: $state.backgroundBottomHex)
            case .image:
                InspectorRow("Image") {
                    Text(state.backgroundImagePath.map { ($0 as NSString).lastPathComponent } ?? "None chosen")
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(state.backgroundImagePath ?? "")
                }
                FlowLayout {
                    Button("Choose image…") { state.onPickBackgroundImage?() }
                    Button("Remove image") { state.backgroundImagePath = nil }
                        .disabled(state.backgroundImagePath == nil)
                }
            }
        }
    }
}

/// Rendering quality, with presets that set all of it at once.
struct QualitySection: View {
    @Bindable var state: SideBarState

    var body: some View {
        InspectorSection(.quality) {
            InspectorRow("Preset") {
                Menu("Apply preset") {
                    ForEach(PublicationPreset.allCases, id: \.self) { preset in
                        Button(preset.label) { state.applyPreset(preset) }
                    }
                }
                .fixedSize()
            }
            PickerRow("Smoothness", selection: $state.tessellationFactor) {
                ForEach(smoothnessLevels, id: \.self) { Text(Self.smoothnessName($0)).tag($0) }
            }
            .help("Roundness of spheres and cylinders.")
            PickerRow("Antialiasing", selection: $state.msaaSampleCount) {
                ForEach(MSAASampleCount.allCases, id: \.rawValue) { Text($0.label).tag($0.rawValue) }
            }
            .help("Smooths jagged edges.")
            SliderRow("Opacity", value: $state.opacity, in: 0.05...1)
            SliderRow("Line width", value: $state.lineWidth, in: 1...6, step: 0.1, format: .decimals(1), unit: "px")
            SliderRow("Depth cueing", value: $state.depthCueingStrength, in: 0...1)
                .help("Fades distant atoms into the background.")
            ShadingControls(name: "Ambient occlusion", help: "Darkens gaps between atoms, which makes depth easier to see.",
                            strength: $state.aoStrength, quality: $state.aoQuality)
            ShadingControls(name: "Soft shadows", help: "Atoms darken the ones behind them, as seen from the light.",
                            strength: $state.shadowStrength, quality: $state.shadowQuality)
        }
    }

    private static let standardLevels = [0, 16, 24, 32, 48]

    /// A saved scene may use a value that is not in the menu.
    private var smoothnessLevels: [Int] {
        Self.standardLevels.contains(state.tessellationFactor)
            ? Self.standardLevels : (Self.standardLevels + [state.tessellationFactor]).sorted()
    }

    private static func smoothnessName(_ level: Int) -> String {
        switch level {
        case 0: return "Standard"
        case 16: return "Medium"
        case 24: return "High"
        case 32: return "Very high"
        case 48: return "Highest"
        default: return "\(level) segments"
        }
    }
}

/// An effect that is on when its strength is above zero.
private struct ShadingControls: View {
    let name: String
    let help: String
    @Binding var strength: Float
    @Binding var quality: Int

    var body: some View {
        Toggle(name, isOn: Binding(get: { strength > 0 }, set: { strength = $0 ? 0.5 : 0 }))
            .help(help)
        if strength > 0 {
            SliderRow("Strength", value: $strength, in: 0.05...1)
            PickerRow("Quality", selection: Binding(get: { max(1, quality) }, set: { quality = $0 })) {
                Text("Low").tag(1)
                Text("Medium").tag(2)
                Text("High").tag(3)
            }
        }
    }
}
