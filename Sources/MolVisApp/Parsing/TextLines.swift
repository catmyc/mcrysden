import Foundation

/// What is wrong with a text, and on which line. Whoever knows the file adds its name.
struct TextProblem: Error {
    var reason: String
    /// Counts from 1; 0 when the problem belongs to no line.
    var line = 0
}

/// The lines of a text, one after the other.
struct TextLines {
    private let text: String
    private var next: String.Index
    /// The number of the current line, from 1.
    private(set) var number: Int

    init(_ text: String, linesBefore: Int = 0) {
        self.text = text
        next = text.startIndex
        number = linesBefore
    }

    /// Moves to the next line and returns it; nil at the end of the text.
    mutating func read() -> Substring? {
        guard next < text.endIndex else { return nil }
        let newline = UInt8(ascii: "\n")
        let end = text.utf8[next...].firstIndex(of: newline) ?? text.endIndex
        let line = text[next..<end]
        next = end < text.endIndex ? text.utf8.index(after: end) : end
        number += 1
        return line
    }

    /// The next line that has something on it.
    mutating func readNonblank() -> Substring? {
        while let line = read() {
            if !line.utf8.allSatisfy({ $0 <= 32 }) { return line }
        }
        return nil
    }

    /// Moves to the next line that satisfies a condition.
    mutating func find(where matches: (Substring) -> Bool) -> Substring? {
        while let line = read() {
            if matches(line) { return line }
        }
        return nil
    }

    func problem(_ reason: String) -> TextProblem { TextProblem(reason: reason, line: number) }
}

extension Substring {
    /// The words of a line, which spaces, tabs and other control characters separate.
    var words: [Substring] { utf8.split { $0 <= 32 }.map { Substring($0) } }
}

extension StringProtocol {
    func hasPrefixIgnoringCase(_ prefix: String) -> Bool {
        range(of: prefix, options: [.anchored, .caseInsensitive]) != nil
    }
}

extension Parser {
    /// Runs a parser on the text of a file, and names the file in its errors.
    static func parseText(_ url: URL, _ parse: (String) throws -> LoadedScene) throws -> LoadedScene {
        do {
            var loaded = try parse(readCappedText(url))
            if loaded.title.isEmpty { loaded.title = url.lastPathComponent }
            return loaded
        } catch let problem as TextProblem {
            throw ParseError.parse(path: url.path, line: problem.line, reason: problem.reason)
        }
    }
}
