import SwiftUI

// The rows take their bindings as autoclosures. SwiftUI reads the value of a
// binding where the binding is made, so one made by a section would update the
// whole section on every tick of a slider. Made inside the row, only the row updates.

/// A label in a fixed column with its control beside it.
struct InspectorRow<Control: View>: View {
    private let label: String
    private let control: Control

    init(_ label: String, @ViewBuilder control: () -> Control) {
        self.label = label
        self.control = control()
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(label)
                .frame(width: InspectorLayout.labelWidth, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityHidden(true)   // the control carries the same label
            control
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: InspectorLayout.rowHeight)
    }
}

/// A value to drag or to type. Dragging moves in whole steps; typing may be finer.
struct SliderRow: View {
    private let label: String
    private let value: () -> Binding<Float>
    private let range: ClosedRange<Float>
    private let step: Double?
    private let format: DecimalFormat
    private let unit: String

    /// A nil `step` drags freely, for ranges whose scale is not known beforehand.
    init(_ label: String, value: @autoclosure @escaping () -> Binding<Float>, in range: ClosedRange<Float>,
         step: Double? = 0.01, format: DecimalFormat = .decimals(2), unit: String = "") {
        self.label = label
        self.value = value
        self.range = range
        self.step = step
        self.format = format
        self.unit = unit
    }

    var body: some View {
        let binding = value()
        InspectorRow(label) {
            HStack(spacing: 6) {
                ValueSlider(label, value: binding, in: range, step: step)
                NumberField(label, value: binding, in: range, format: format, unit: unit)
                    .frame(width: InspectorLayout.fieldWidth)
                UnitText(unit)
            }
        }
    }
}

/// The unit beside a field. It keeps its width when empty, so fields stay aligned.
struct UnitText: View {
    let unit: String

    init(_ unit: String) { self.unit = unit }

    var body: some View {
        Text(unit)
            .foregroundStyle(.secondary)
            .frame(width: 14, alignment: .leading)
            .fixedSize()
            .accessibilityHidden(true)   // part of the field's label
    }
}

/// SwiftUI's own stepped slider draws a tick per step, which is unreadable (and
/// slow) with hundreds of steps, so the value is rounded here instead.
struct ValueSlider: View {
    private let label: String
    @Binding private var value: Float
    private let range: ClosedRange<Float>
    private let step: Double?

    init(_ label: String, value: Binding<Float>, in range: ClosedRange<Float>, step: Double?) {
        self.label = label
        _value = value
        // A constant field has an empty range, which a slider cannot show.
        self.range = range.lowerBound < range.upperBound ? range : range.lowerBound...(range.lowerBound + 1)
        self.step = step
    }

    var body: some View {
        Slider(value: Binding(get: { value }, set: { value = rounded($0) }), in: range) { Text(label) }
            .labelsHidden()
    }

    private func rounded(_ value: Float) -> Float {
        guard let step else { return value }
        let snapped = (Double(value) / step).rounded() * step
        return min(range.upperBound, max(range.lowerBound, Float(snapped)))
    }
}

/// A pop-up menu beside its label.
struct PickerRow<Value: Hashable, Options: View>: View {
    private let label: String
    @Binding private var selection: Value
    private let options: Options

    init(_ label: String, selection: Binding<Value>, @ViewBuilder options: () -> Options) {
        self.label = label
        _selection = selection
        self.options = options()
    }

    var body: some View {
        InspectorRow(label) {
            Picker(label, selection: $selection) { options }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
        }
    }
}

/// A color well, with the hex code as a second way to set the same color.
struct ColorRow: View {
    private let label: String
    private let hex: () -> Binding<String>

    init(_ label: String, hex: @autoclosure @escaping () -> Binding<String>) {
        self.label = label
        self.hex = hex
    }

    var body: some View {
        let binding = hex()
        InspectorRow(label) {
            HStack(spacing: 6) {
                ColorWell(label: label, hex: binding)
                HexField(label: label, hex: binding).frame(width: 72)
            }
        }
    }
}

struct ColorWell: View {
    let label: String
    @Binding var hex: String

    var body: some View {
        ColorPicker(label, selection: Binding(get: { HexColor(hex)?.color ?? .gray },
                                              set: { hex = HexColor($0).text }),
                    supportsOpacity: false)
            .labelsHidden()
            .fixedSize()
    }
}

/// Three typed values that belong together, such as x, y and z.
struct TripleNumberRow: View {
    private let label: String
    private let names: [String]
    private let values: () -> [Binding<Float>]
    private let range: ClosedRange<Float>
    private let format: DecimalFormat

    init(_ label: String, _ names: [String], _ values: @autoclosure @escaping () -> [Binding<Float>],
         in range: ClosedRange<Float>, format: DecimalFormat = .decimals(2)) {
        self.label = label
        self.names = names
        self.values = values
        self.range = range
        self.format = format
    }

    var body: some View {
        let bindings = values()
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
            HStack(spacing: 8) {
                ForEach(Array(names.enumerated()), id: \.offset) { index, name in
                    HStack(spacing: 3) {
                        AxisName(name)
                        NumberField("\(label) \(name)", value: bindings[index], in: range, format: format)
                    }
                }
            }
        }
    }
}

/// Three small whole numbers with steppers, such as Miller indices.
struct TripleIndexRow: View {
    private let label: String
    private let names: [String]
    private let values: () -> [Binding<Int>]
    private let range: ClosedRange<Int>

    init(_ label: String, _ names: [String], _ values: @autoclosure @escaping () -> [Binding<Int>],
         in range: ClosedRange<Int>) {
        self.label = label
        self.names = names
        self.values = values
        self.range = range
    }

    var body: some View {
        let bindings = values()
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
            HStack(spacing: 10) {
                ForEach(Array(names.enumerated()), id: \.offset) { index, name in
                    HStack(spacing: 3) {
                        AxisName(name)
                        StepperField(label: "\(label) \(name)", value: bindings[index], range: range)
                    }
                }
            }
        }
    }
}

/// The short name in front of one of three fields.
private struct AxisName: View {
    let name: String

    init(_ name: String) { self.name = name }

    var body: some View {
        Text(name).foregroundStyle(.secondary).fixedSize().accessibilityHidden(true)
    }
}

/// A whole number to type or to step.
struct StepperField: View {
    let label: String
    @Binding var value: Int
    let range: ClosedRange<Int>

    var body: some View {
        HStack(spacing: 2) {
            NumberField(label, value: $value, in: range)
            Stepper(label, value: $value, in: range).labelsHidden().fixedSize()
        }
    }
}

struct StepperRow: View {
    private let label: String
    private let value: () -> Binding<Int>
    private let range: ClosedRange<Int>

    init(_ label: String, value: @autoclosure @escaping () -> Binding<Int>, in range: ClosedRange<Int>) {
        self.label = label
        self.value = value
        self.range = range
    }

    var body: some View {
        InspectorRow(label) {
            StepperField(label: label, value: value(), range: range).frame(width: 78)
        }
    }
}

/// A name and a value that can be selected and copied.
struct ReadoutRow: View {
    let label: String
    let value: String

    init(_ label: String, _ value: String) {
        self.label = label
        self.value = value
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .foregroundStyle(.secondary)
                .frame(width: InspectorLayout.labelWidth, alignment: .leading)
            Text(value)
                .monospacedDigit()
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }
}

/// One line that explains a control or says what is missing. Shows nothing when empty.
struct InspectorNote: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        if !text.isEmpty {
            Text(text)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

extension String {
    /// "band 3" as "Band 3".
    var withCapital: String { prefix(1).uppercased() + dropFirst() }

    /// A reason such as "no unit cell" as a sentence of its own.
    var asSentence: String { withCapital + (hasSuffix(".") ? "" : ".") }
}

/// The name of a group of controls inside a section.
struct InspectorSubheading: View {
    let title: String

    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title)
            .fontWeight(.semibold)
            .padding(.top, 6)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Places its subviews left to right and starts a new line when one does not fit,
/// so that groups of buttons never overflow a narrow sidebar.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let frames = frames(of: subviews, width: proposal.width ?? .infinity)
        let width = frames.map(\.maxX).max() ?? 0
        let height = frames.map(\.maxY).max() ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, frames(of: subviews, width: bounds.width)) {
            let origin = CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY)
            subview.place(at: origin, proposal: ProposedViewSize(frame.size))
        }
    }

    private func frames(of subviews: Subviews, width: CGFloat) -> [CGRect] {
        var frames: [CGRect] = []
        var x: CGFloat = 0, y: CGFloat = 0, lineHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += lineHeight + spacing
                lineHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
        return frames
    }
}

extension Binding {
    /// One element of a list. Rows can outlive the element they show, so an index
    /// that is gone reads `fallback` and drops writes instead of trapping.
    init(element index: Int, of list: Binding<[Value]>, fallback: Value) {
        self.init(
            get: { list.wrappedValue.indices.contains(index) ? list.wrappedValue[index] : fallback },
            set: { if list.wrappedValue.indices.contains(index) { list.wrappedValue[index] = $0 } })
    }
}

extension Array {
    /// The element, or nil when the index is out of range.
    func element(at index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
