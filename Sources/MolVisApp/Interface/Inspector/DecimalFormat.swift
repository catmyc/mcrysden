import Foundation

/// Number text for the inspector, the tables and the panels.
///
/// Scientific values always show "." as the decimal separator, whatever region
/// the Mac is set to. Typing accepts "," as well, because that is the decimal key
/// on many keyboards. Foundation's own number styles follow the region instead: in
/// one that groups thousands with ".", they read a typed "5.43" as 543.
struct DecimalFormat: Equatable {
    private enum Style: Equatable {
        case decimals(least: Int, most: Int)
        case significant(Int)
    }

    private let style: Style

    /// `digits` decimals. A typed value that is finer shows up to three more, so
    /// the field never hides what it stores.
    static func decimals(_ digits: Int) -> DecimalFormat {
        DecimalFormat(style: .decimals(least: digits, most: digits + 3))
    }

    /// Exactly `digits` decimals, for columns and readouts.
    static func fixed(_ digits: Int) -> DecimalFormat {
        DecimalFormat(style: .decimals(least: digits, most: digits))
    }

    /// `digits` significant digits, for quantities that span many magnitudes.
    static func significant(_ digits: Int) -> DecimalFormat {
        DecimalFormat(style: .significant(digits))
    }

    func string(_ value: Double) -> String {
        guard value.isFinite else { return "—" }
        switch style {
        case .significant(let digits):
            return String(format: "%.\(digits)g", value)
        case .decimals(let least, let most):
            var text = String(format: "%.\(most)f", value)
            for _ in least..<most where text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
            // A tiny negative value rounds to "-0.00", which reads like a mistake.
            let isZero = !text.contains { ("1"..."9").contains($0) }
            return isZero && text.hasPrefix("-") ? String(text.dropFirst()) : text
        }
    }

    func string(_ value: Float) -> String { string(Double(value)) }

    /// The number the user typed, or nil when the text is not one finite number.
    static func value(of text: String) -> Double? {
        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines).map { character -> Character in
            switch character {
            // The last three are what a Chinese input method types for "," and ".".
            case ",", "，", "．", "。": return "."
            case "\u{2212}": return "-"
            default: return character
            }
        }
        // `Double` also reads "nan", "infinity" and hexadecimal, never meant here.
        guard normalized.allSatisfy({ "0123456789.+-eE".contains($0) }),
              let value = Double(String(normalized)), value.isFinite else { return nil }
        return value
    }
}
