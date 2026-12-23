import Foundation

/// Splits a Tcl file into commands and their words. It knows comments, quotes, braces, line
/// continuations and `$env(NAME)`, but calculates nothing.
struct TclReader {
    struct Problem: Error {
        let line: Int
        let reason: String
    }

    /// Where the last command began.
    private(set) var commandLine = 1

    private let characters: [Character]
    private let environment: [String: String]
    private var place = 0
    private var line = 1

    init(_ text: String, environment: [String: String] = [:]) {
        // A character pair for the line end is one Character in Swift, so make it a simple one.
        characters = Array(text.replacingOccurrences(of: "\r\n", with: "\n"))
        self.environment = environment
    }

    /// The words of the next command, or nil at the end of the file.
    mutating func nextCommand() throws -> [String]? {
        skipToCommand()
        guard place < characters.count else { return nil }
        commandLine = line
        var words: [String] = []
        while place < characters.count {
            skipSpaces()
            guard let next = peek, next != "\n", next != ";" else { break }
            words.append(try readWord())
        }
        return words
    }

    private var peek: Character? { place < characters.count ? characters[place] : nil }

    private mutating func take() -> Character {
        let character = characters[place]
        place += 1
        if character == "\n" { line += 1 }
        return character
    }

    private var isContinuation: Bool {
        peek == "\\" && place + 1 < characters.count && characters[place + 1] == "\n"
    }

    private mutating func skipSpaces() {
        while let next = peek {
            if isContinuation { place += 1; _ = take() } else if next == " " || next == "\t" { place += 1 } else { return }
        }
    }

    private mutating func skipToCommand() {
        while let next = peek {
            if next == "#" {
                while let character = peek, character != "\n" { _ = character; place += 1 }
            } else if next.isWhitespace || next == ";" {
                _ = take()
            } else if isContinuation {
                skipSpaces()
            } else {
                return
            }
        }
    }

    private mutating func readWord() throws -> String {
        switch peek {
        case "{": return try readBraces()
        case "\"":
            place += 1
            let word = try readText { $0 == "\"" }
            guard peek == "\"" else { throw Problem(line: commandLine, reason: "a quotation mark is not closed") }
            place += 1
            return word
        default: return try readText { $0.isWhitespace || $0 == ";" }
        }
    }

    private mutating func readBraces() throws -> String {
        var word = "", depth = 0
        while place < characters.count {
            let character = take()
            if character == "{" { depth += 1 } else if character == "}" { depth -= 1 }
            if depth == 0 { return String(word.dropFirst()) }
            word.append(character)
        }
        throw Problem(line: commandLine, reason: "a brace is not closed")
    }

    private mutating func readText(until isEnd: (Character) -> Bool) throws -> String {
        var word = ""
        while let next = peek, !isEnd(next), !isContinuation {
            switch next {
            case "$": word += try readVariable()
            case "[": throw Problem(line: line, reason: "the script calculates a value, which is not supported")
            case "\\":
                place += 1
                if place < characters.count { word.append(take()) }
            default: word.append(take())
            }
        }
        return word
    }

    private mutating func readVariable() throws -> String {
        let rest = characters[place...].prefix { $0 != "\n" && $0 != ")" }
        guard rest.count < 200, String(rest.prefix(5)) == "$env(", place + rest.count < characters.count,
              characters[place + rest.count] == ")" else {
            throw Problem(line: line, reason: "the script uses a variable, which is not supported")
        }
        let name = String(rest.dropFirst(5))
        guard let value = environment[name] else {
            throw Problem(line: line, reason: "the environment variable \(name) is not set")
        }
        place += rest.count + 1
        return value
    }

    /// The text as one word.
    static func quoted(_ text: String) -> String {
        let isPlain = text.allSatisfy { $0.isLetter || $0.isNumber || "/._-+~,:@%".contains($0) }
        guard !isPlain || text.isEmpty else { return text }
        let escaped = text.map { "\\\"$[]{}".contains($0) ? "\\\($0)" : String($0) }.joined()
        return "\"\(escaped)\""
    }
}
