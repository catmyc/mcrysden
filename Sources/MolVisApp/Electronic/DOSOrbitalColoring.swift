import Foundation

/// The orbital that a projected density of states belongs to, and its place in the palette of plots.
enum DOSOrbitalColoring {
    /// 's', 'p', 'd', or 'f' when the label contains that exact single-letter
    /// orbital token; nil otherwise. Tokens are matched WORD-wise: split the
    /// lowercased label on non-letter characters and require a token equal to
    /// exactly one of "s","p","d","f". The LAST such token wins, because QE projwfc
    /// labels are "<Species> <orbital>" and single-letter element symbols (S, P, F
    /// for sulfur, phosphorus, fluorine) are themselves in "spdf": "S p" -> "p", "F s"
    /// -> "s", "P d" -> "d". "pdos up" -> nil (token "pdos"), "Fe s" -> "s",
    /// "p up" -> "p", "sp" -> nil (length 2). Deterministic and testable.
    static func orbitalCharacter(of label: String) -> Character? {
        let tokens = label.lowercased().split(whereSeparator: { !$0.isLetter })
        var match: Character? = nil
        for token in tokens where token.count == 1 {
            let c = token.first!
            if "spdf".contains(c) { match = c }
        }
        return match
    }

    /// Blue for s, orange for p, green for d and violet for f, the same in every plot.
    static func paletteIndex(of label: String) -> Int? {
        orbitalCharacter(of: label).flatMap { ["s": 0, "p": 1, "d": 2, "f": 6][$0] }
    }
}
