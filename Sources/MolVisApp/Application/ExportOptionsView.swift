import SwiftUI

/// Size, background and quality of exported images.
struct ExportOptionsView: View {
    @ObservedObject var options: ExportOptions

    var body: some View {
        Form {
            Section {
                sizeRow("Width", value: $options.width)
                sizeRow("Height", value: $options.height)
                if let problem {
                    Text(problem).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
            }
            Section {
                Toggle("Transparent background", isOn: $options.isTransparent)
                ColorPicker("Background color", selection: background, supportsOpacity: false)
                    .disabled(options.isTransparent)
            }
            Section {
                Picker("Antialiasing", selection: $options.msaaSampleCount) {
                    ForEach(ExportOptions.msaaOptions, id: \.self) { Text(Self.antialiasingName($0)).tag($0) }
                }
                .help("Smooths jagged edges. This choice applies to exported images only.")
            }
        }
        .formStyle(.grouped)
    }

    private var problem: String? {
        do {
            try options.validate()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private static func antialiasingName(_ samples: Int?) -> String {
        guard let samples else { return "As in the window" }
        return MSAASampleCount(rawValue: samples)?.label ?? "\(samples)x"
    }

    private func sizeRow(_ label: String, value: Binding<Int>) -> some View {
        LabeledContent(label) {
            HStack(spacing: 6) {
                NumberField(label, value: value, in: ExportOptions.minDimension...ExportOptions.maxDimension)
                    .frame(width: 80)
                Text("px").foregroundStyle(.secondary)
            }
        }
    }

    private var background: Binding<Color> {
        Binding(get: { Color(nsColor: options.backgroundColor) }, set: { options.backgroundColor = NSColor($0) })
    }
}
