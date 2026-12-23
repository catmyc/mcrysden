import Foundation

/// Round values for the ticks of an axis, and their labels.
struct PlotTicks {
    /// The ticks inside the range, in increasing order.
    let values: [Double]
    /// Power of ten that the labels leave out. It belongs into the title of the axis.
    let exponent: Int
    private let decimals: Int

    /// About `count` ticks from `lower` to `upper`, 1, 2 or 5 times a power of ten apart.
    init(from lower: Double, to upper: Double, about count: Int) {
        let span = upper - lower
        guard span.isFinite, span > 0 else {
            self.init(values: [], step: 1)
            return
        }
        let step = Self.roundStep(near: span / Double(max(1, count)))
        let first = (lower / step - 1e-6).rounded(.up)
        let last = (upper / step + 1e-6).rounded(.down)
        // Further from zero, neighbouring ticks are no longer different numbers.
        guard abs(first) < 1e12, abs(last) < 1e12, first <= last else {
            self.init(values: [], step: step)
            return
        }
        self.init(values: stride(from: first, through: last, by: 1).map { $0 * step }, step: step)
    }

    private init(values: [Double], step: Double) {
        self.values = values
        let largest = values.map(abs).max() ?? 0
        let isAwkward = largest > 0 && (largest >= 1e5 || largest < 1e-2)
        exponent = isAwkward ? Int(floor(log10(largest) + 1e-9)) : 0
        let digits = -Int(floor(log10(step) + 1e-9)) + exponent
        decimals = min(12, max(0, digits))
    }

    func label(_ value: Double) -> String {
        Self.number(value / pow(10, Double(exponent)), decimals: decimals)
    }

    /// The factor that the labels leave out, such as "10³", or an empty text.
    var factor: String {
        guard exponent != 0 else { return "" }
        let raised = String(exponent).map { Self.superscripts[$0] ?? $0 }
        return "10" + String(raised)
    }

    private static let superscripts: [Character: Character] = [
        "-": "⁻", "0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴",
        "5": "⁵", "6": "⁶", "7": "⁷", "8": "⁸", "9": "⁹"
    ]

    /// A number with a decimal point in every locale, and with a real minus sign.
    static func number(_ value: Double, decimals: Int) -> String {
        let text = String(format: "%.\(decimals)f", value)
        guard text.hasPrefix("-") else { return text }
        let digits = text.dropFirst()
        let isZero = digits.allSatisfy { $0 == "0" || $0 == "." }
        return isZero ? String(digits) : "−" + digits
    }

    /// 1, 2 or 5 times a power of ten, whichever is closest to `ideal`.
    private static func roundStep(near ideal: Double) -> Double {
        let magnitude = pow(10, floor(log10(ideal)))
        let steps: [Double] = [1, 2, 5, 10].map { $0 * magnitude }
        return steps.min { abs(log($0 / ideal)) < abs(log($1 / ideal)) } ?? ideal
    }
}

/// The part of an axis that shows given values.
enum PlotRange {
    /// A little more than the range of the finite values. A single value gets some room around it.
    /// Without any finite value there is no range.
    static func covering(_ values: some Sequence<Float>, margin: Double = 0.04) -> ClosedRange<Double>? {
        var lowest = Float.infinity
        var highest = -Float.infinity
        for value in values where value.isFinite {
            lowest = min(lowest, value)
            highest = max(highest, value)
        }
        guard lowest <= highest else { return nil }
        return widened(Double(lowest)...Double(highest), by: margin)
    }

    static func widened(_ range: ClosedRange<Double>, by margin: Double) -> ClosedRange<Double> {
        let span = range.upperBound - range.lowerBound
        let largest = max(abs(range.lowerBound), abs(range.upperBound))
        // Closer values than this look the same in single precision.
        let room = span > largest * 1e-6 ? span * margin : max(0.5, largest * 0.05)
        return (range.lowerBound - room)...(range.upperBound + room)
    }

    static func union(_ first: ClosedRange<Double>?, _ second: ClosedRange<Double>?) -> ClosedRange<Double>? {
        guard let first else { return second }
        guard let second else { return first }
        let lower = min(first.lowerBound, second.lowerBound)
        let upper = max(first.upperBound, second.upperBound)
        return lower...upper
    }
}
