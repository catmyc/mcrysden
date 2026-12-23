import SwiftUI

/// Shared measurements, so that controls line up from section to section.
enum InspectorLayout {
    static let margin: CGFloat = 12
    static let labelWidth: CGFloat = 86
    static let fieldWidth: CGFloat = 60
    static let rowHeight: CGFloat = 20
}

/// A text field that hands over what was typed on Return or when it loses focus.
///
/// SwiftUI's own value fields write on every keystroke, so typing "12" would first
/// apply "1". Here a draft stays local until it is finished. Escape drops it, and
/// so does a change of the stored text from elsewhere, such as the slider beside it.
struct CommitTextField: View {
    let label: String
    let text: String
    /// Called with the typed text. Ignoring it brings the stored text back.
    let commit: (String) -> Void

    @State private var draft: String?
    @FocusState private var isEditing: Bool

    init(_ label: String, text: String, commit: @escaping (String) -> Void) {
        self.label = label
        self.text = text
        self.commit = commit
    }

    var body: some View {
        TextField(label, text: Binding(get: { draft ?? text }, set: { draft = $0 }), prompt: Text(verbatim: ""))
            .textFieldStyle(.plain)
            .labelsHidden()   // a form would print the label inside the field
            .focused($isEditing)
            .onSubmit(finish)
            .onChange(of: isEditing) { _, editing in if !editing { finish() } }
            .onChange(of: text) { _, _ in draft = nil }
            .onExitCommand { draft = nil }
            // Switching tabs removes the field without a focus change.
            .onDisappear(perform: finish)
            .padding(.horizontal, 4)
            .frame(height: InspectorLayout.rowHeight)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 5))
            .overlay(border)
    }

    private var border: some View {
        RoundedRectangle(cornerRadius: 5)
            .strokeBorder(isEditing ? Color.accentColor : Color(nsColor: .separatorColor),
                          lineWidth: isEditing ? 2 : 1)
    }

    private func finish() {
        if let draft, draft != text { commit(draft) }
        draft = nil
    }
}

/// A number typed with either "." or ",". Out-of-range input is clamped and text
/// that is not a number restores the old value.
struct NumberField: View {
    private let label: String
    private let unit: String
    private let range: ClosedRange<Double>
    private let format: DecimalFormat
    @Binding private var value: Double

    init(_ label: String, value: Binding<Float>, in range: ClosedRange<Float>,
         format: DecimalFormat = .decimals(2), unit: String = "") {
        self.init(label, number: Self.binding(to: value, read: { Double($0) }, write: { Float($0) }),
                  range: Double(range.lowerBound)...Double(range.upperBound), format: format, unit: unit)
    }

    init(_ label: String, value: Binding<Int>, in range: ClosedRange<Int>, unit: String = "") {
        self.init(label, number: Self.binding(to: value, read: { Double($0) }, write: { Int($0.rounded()) }),
                  range: Double(range.lowerBound)...Double(range.upperBound), format: .fixed(0), unit: unit)
    }

    /// Typing the number that is already there writes nothing, because a write
    /// counts as a change of the document.
    private static func binding<Number: Equatable>(to value: Binding<Number>, read: @escaping (Number) -> Double,
                                                   write: @escaping (Double) -> Number) -> Binding<Double> {
        Binding(get: { read(value.wrappedValue) }, set: { typed in
            let number = write(typed)
            if number != value.wrappedValue { value.wrappedValue = number }
        })
    }

    private init(_ label: String, number: Binding<Double>, range: ClosedRange<Double>,
                 format: DecimalFormat, unit: String) {
        self.label = label
        self.unit = unit
        self.range = range
        self.format = format
        _value = number
    }

    var body: some View {
        CommitTextField(label, text: format.string(value)) { typed in
            guard let number = DecimalFormat.value(of: typed) else { return }
            value = min(range.upperBound, max(range.lowerBound, number))
        }
        .multilineTextAlignment(.trailing)
        .monospacedDigit()
        .accessibilityLabel(unit.isEmpty ? label : "\(label), \(unit)")
    }
}

/// A color as "#RRGGBB", for matching a published figure exactly.
struct HexField: View {
    let label: String
    @Binding var hex: String

    var body: some View {
        CommitTextField("\(label) as hex", text: hex) { typed in
            if let color = HexColor(typed) { hex = color.text }
        }
        .monospacedDigit()
    }
}

/// Converts between the stored "#RRGGBB" text and the color well's color.
struct HexColor: Equatable {
    let text: String
    private let rgb: UInt32

    /// Nil unless `text` is six hexadecimal digits, with or without a leading "#".
    init?(_ text: String) {
        var digits = text.trimmingCharacters(in: .whitespaces)
        if digits.hasPrefix("#") { digits.removeFirst() }
        guard digits.count == 6, digits.allSatisfy(\.isHexDigit), let rgb = UInt32(digits, radix: 16) else { return nil }
        self.rgb = rgb
        self.text = "#" + digits.uppercased()
    }

    init(_ color: Color) {
        let converted = NSColor(color).usingColorSpace(.sRGB)
        self.init(red: converted?.redComponent ?? 1, green: converted?.greenComponent ?? 1,
                  blue: converted?.blueComponent ?? 1)
    }

    init(_ rgb: SIMD3<Float>) {
        self.init(red: CGFloat(rgb.x), green: CGFloat(rgb.y), blue: CGFloat(rgb.z))
    }

    private init(red: CGFloat, green: CGFloat, blue: CGFloat) {
        // Colors picked outside sRGB have components beyond 0...1.
        func byte(_ component: CGFloat) -> UInt32 { UInt32((min(1, max(0, component)) * 255).rounded()) }
        let packed: UInt32 = byte(red) << 16 | byte(green) << 8 | byte(blue)
        rgb = packed
        text = String(format: "#%06X", packed)
    }

    var color: Color {
        Color(.sRGB, red: Double(rgb >> 16 & 0xFF) / 255, green: Double(rgb >> 8 & 0xFF) / 255,
              blue: Double(rgb & 0xFF) / 255)
    }
}
