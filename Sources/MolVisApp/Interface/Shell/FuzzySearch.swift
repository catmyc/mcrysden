import Foundation

/// Finds commands by a few letters, such as "exim" for "Export Image".
enum FuzzySearch {
    /// How well `query` matches `text`, or nil if its characters do not occur in order. Letters at
    /// the start of a word and runs of letters count more; spaces in the query are ignored.
    static func score(_ query: String, in text: String) -> Int? {
        let wanted = characters(query).filter { $0 != " " }
        guard !wanted.isEmpty else { return 0 }
        let candidates = characters(text)
        var best: Int?
        // The first letter may occur more than once, and the best match can start at any of them.
        for start in candidates.indices where candidates[start] == wanted[0] {
            if let score = score(wanted, in: candidates, from: start), score > best ?? .min { best = score }
        }
        return best
    }

    private static func score(_ wanted: [Character], in text: [Character], from start: Int) -> Int? {
        var total = 0
        var position = start
        var previous = -2
        for character in wanted {
            guard let found = next(character, in: text, from: position, after: previous) else { return nil }
            if isWordStart(found, in: text) { total += 8 }
            if found == previous + 1 { total += 5 }
            total -= min(3, found - position)
            previous = found
            position = found + 1
        }
        // Of two equal matches, the shorter text is the closer one.
        return total * 100 - text.count
    }

    /// Continues a run if possible, else prefers the start of a later word over a letter inside one.
    private static func next(_ character: Character, in text: [Character], from position: Int, after previous: Int) -> Int? {
        if position < text.count, position == previous + 1, text[position] == character { return position }
        let matches = text.indices.dropFirst(position).filter { text[$0] == character }
        return matches.first { isWordStart($0, in: text) } ?? matches.first
    }

    private static func isWordStart(_ index: Int, in text: [Character]) -> Bool {
        index == 0 || !(text[index - 1].isLetter || text[index - 1].isNumber)
    }

    private static func characters(_ text: String) -> [Character] {
        Array(text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil))
    }
}
