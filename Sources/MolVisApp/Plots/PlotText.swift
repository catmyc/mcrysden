import AppKit

/// A short text in a plot. "_{…}" sets a subscript, as in "E_{F}".
struct PlotText {
    let string: NSAttributedString
    let size: CGSize

    init(_ text: String, font: NSFont, color: NSColor) {
        let result = NSMutableAttributedString()
        var rest = Substring(text)
        while let start = rest.range(of: "_{"), let end = rest[start.upperBound...].firstIndex(of: "}") {
            result.append(NSAttributedString(string: String(rest[..<start.lowerBound]),
                                             attributes: [.font: font, .foregroundColor: color]))
            let small = NSFontManager.shared.convert(font, toSize: font.pointSize * 0.75)
            result.append(NSAttributedString(string: String(rest[start.upperBound..<end]), attributes: [
                .font: small, .foregroundColor: color, .baselineOffset: -font.pointSize * 0.18
            ]))
            rest = rest[rest.index(after: end)...]
        }
        result.append(NSAttributedString(string: String(rest), attributes: [.font: font, .foregroundColor: color]))
        string = result
        size = result.size()
    }

    /// Where the text lies when the point at `anchor` of its box, (0, 0) at the top left and (1, 1)
    /// at the bottom right, is put on `point`.
    func frame(at point: CGPoint, anchor: CGPoint) -> CGRect {
        CGRect(x: point.x - size.width * anchor.x, y: point.y - size.height * anchor.y,
               width: size.width, height: size.height)
    }

    func draw(at point: CGPoint, anchor: CGPoint) {
        string.draw(at: frame(at: point, anchor: anchor).origin)
    }

    /// Draws the text from bottom to top, centred on `point`.
    func drawUpwards(at point: CGPoint) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.translateBy(x: point.x, y: point.y)
        context.rotate(by: -.pi / 2)
        string.draw(at: CGPoint(x: -size.width / 2, y: -size.height / 2))
        context.restoreGState()
    }
}

/// Keeps labels from covering each other: the first one to ask for a place gets it.
struct PlotLabelPlacer {
    private var taken: [CGRect] = []

    /// Whether `frame` is still free. If so, it is taken from now on.
    mutating func take(_ frame: CGRect, gap: CGFloat = 3) -> Bool {
        let wanted = frame.insetBy(dx: -gap, dy: 0)
        guard !taken.contains(where: { $0.intersects(wanted) }) else { return false }
        taken.append(frame)
        return true
    }
}

/// How the names of k-points are written in a plot.
enum KPointName {
    /// Turns spelled-out Greek letters into letters and numbers at the end into subscripts. A plain
    /// "G" means Γ, unless Γ is among the names and "G" therefore is another point.
    static func display(_ names: [String]) -> [String] {
        let trimmed = names.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\\$ ")) }
        let spellsOutGamma = trimmed.contains { $0.uppercased() == "GAMMA" || $0 == "Γ" }
        return trimmed.map { name in
            if !spellsOutGamma, name.uppercased() == "G" { return "Γ" }
            return display(name)
        }
    }

    private static let greek = ["GAMMA": "Γ", "SIGMA": "Σ", "DELTA": "Δ", "LAMBDA": "Λ"]

    private static func display(_ name: String) -> String {
        let letters = name.prefix { $0.isLetter }
        guard !letters.isEmpty else { return name }
        let base = greek[letters.uppercased()] ?? String(letters)
        let rest = name.dropFirst(letters.count)
        let number = rest.hasPrefix("_") ? rest.dropFirst() : rest
        guard !number.isEmpty, number.allSatisfy(\.isNumber) else { return base + rest }
        return "\(base)_{\(number)}"
    }
}
