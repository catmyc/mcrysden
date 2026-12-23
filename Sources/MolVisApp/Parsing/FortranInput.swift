import Foundation

extension Double {
    /// A number as Fortran writes it, with "d" as another letter for the exponent: "1.0D-3".
    init?(fortran text: Substring) {
        // Swift would also read "nan", "inf" and hexadecimal numbers.
        let digits = UInt8(ascii: "0")...UInt8(ascii: "9")
        let others = Set("+-.eEdD".utf8)
        guard text.utf8.allSatisfy({ digits.contains($0) || others.contains($0) }) else { return nil }
        let plain = String(decoding: text.utf8.map { $0 | 32 == UInt8(ascii: "d") ? UInt8(ascii: "e") : $0 },
                           as: UTF8.self)
        guard let value = Double(plain), value.isFinite else { return nil }
        self = value
    }
}

/// Arithmetic in place of a number, such as "1/2*3^(-1/2)" or "0.5*sqrt(3)". Quantum
/// ESPRESSO allows it in atomic positions; "1/2" is 0.5 there, not 0.
struct Arithmetic {
    private var rest: Substring.UTF8View
    private var depth = 0

    /// Returns nil when the text is no expression or has no finite value.
    static func value(_ text: Substring) -> Double? {
        if let number = Double(fortran: text) { return number }
        var reader = Arithmetic(rest: text.utf8)
        guard let value = reader.sum(), reader.rest.isEmpty, value.isFinite else { return nil }
        return value
    }

    private mutating func take(_ character: Unicode.Scalar) -> Bool {
        guard rest.first == UInt8(ascii: character) else { return false }
        rest.removeFirst()
        return true
    }

    private mutating func sum() -> Double? {
        // Every level of parentheses takes some of the stack.
        guard depth < 50, var value = product() else { return nil }
        while true {
            if take("+") {
                guard let other = product() else { return nil }
                value += other
            } else if take("-") {
                guard let other = product() else { return nil }
                value -= other
            } else {
                return value
            }
        }
    }

    private mutating func product() -> Double? {
        guard var value = factor() else { return nil }
        while true {
            if take("*") {
                guard let other = factor() else { return nil }
                value *= other
            } else if take("/") {
                guard let other = factor() else { return nil }
                value /= other
            } else {
                return value
            }
        }
    }

    /// A power with an optional sign: -2^2 is -4.
    private mutating func factor() -> Double? {
        depth += 1
        defer { depth -= 1 }
        guard depth < 50 else { return nil }
        if take("-") { return factor().map { -$0 } }
        if take("+") { return factor() }
        guard let base = operand() else { return nil }
        guard take("^") else { return base }
        return factor().map { pow(base, $0) }
    }

    private mutating func operand() -> Double? {
        if take("(") {
            guard let value = sum(), take(")") else { return nil }
            return value
        }
        if Substring(rest).hasPrefixIgnoringCase("sqrt(") {
            rest.removeFirst("sqrt(".utf8.count)
            guard let value = sum(), take(")") else { return nil }
            return value.squareRoot()
        }
        return number()
    }

    private mutating func number() -> Double? {
        func isDigit(_ byte: UInt8) -> Bool { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) }
        var end = rest.prefix { isDigit($0) || $0 == UInt8(ascii: ".") }.endIndex
        if end < rest.endIndex, "eEdD".utf8.contains(rest[end]) {
            var exponent = rest[rest.index(after: end)...]
            if let sign = exponent.first, "+-".utf8.contains(sign) { exponent.removeFirst() }
            let digits = exponent.prefix(while: isDigit)
            if !digits.isEmpty { end = digits.endIndex }
        }
        let value = Double(fortran: Substring(rest[..<end]))
        rest = rest[end...]
        return value
    }
}

/// The namelists of a Fortran program: groups of assignments between "&name" and "/".
struct FortranNamelists {
    private struct Value {
        var text: String
        var line: Int
    }

    private enum Token: Equatable {
        case word(String), quoted(String), equals, end
    }

    /// By group and variable, such as "system" and "celldm(1)".
    private var groups: [String: [String: Value]] = [:]
    /// The number of the line that starts a group.
    private(set) var firstLine: [String: Int] = [:]
    /// The lines between and after the namelists.
    private(set) var otherLines: [(text: Substring, number: Int)] = []

    init(_ text: String) throws {
        var lines = TextLines(text)
        while let line = lines.read() {
            let start = line.drop { $0 == " " || $0 == "\t" }
            guard start.first == "&" else {
                otherLines.append((line, lines.number))
                continue
            }
            let name = start.dropFirst().prefix { $0.isLetter || $0.isNumber || $0 == "_" }
            try readGroup(name.lowercased(), from: start.dropFirst(1 + name.count), &lines)
        }
    }

    private mutating func readGroup(_ name: String, from start: Substring, _ lines: inout TextLines) throws {
        let first = lines.number
        firstLine[name] = first
        var variable: (name: String, index: Int)?
        var values = groups[name] ?? [:]
        var line = start
        while true {
            let tokens = Self.tokens(of: line)
            for (position, token) in tokens.enumerated() {
                switch token {
                case .equals:
                    continue
                case .end:
                    groups[name] = values
                    return
                case .word(let text) where position + 1 < tokens.count && tokens[position + 1] == .equals:
                    variable = Self.variable(text)
                case .word(let text), .quoted(let text):
                    // Further values belong to the next elements of the array.
                    guard let (array, index) = variable else { continue }
                    values["\(array)(\(index))"] = Value(text: text, line: lines.number)
                    variable = (array, index + 1)
                }
            }
            guard let next = lines.read() else {
                throw TextProblem(reason: "the namelist &\(name) has no end: a line with / is missing", line: first)
            }
            line = next
        }
    }

    /// "celldm(3)" is the third element of "celldm"; a plain name is the first of its own.
    private static func variable(_ name: String) -> (String, Int) {
        let parts = name.lowercased().split(whereSeparator: { "()".contains($0) })
        let index = parts.count > 1 ? Int(parts[1]) : nil
        return (parts.first.map(String.init) ?? "", index ?? 1)
    }

    /// Splits a line at blanks and commas, but not within quotes or parentheses.
    private static func tokens(of line: Substring) -> [Token] {
        var tokens: [Token] = []
        var word = ""
        var quote: Character?
        var inParentheses = false
        func finish() {
            if word.lowercased() == "&end" { tokens.append(.end) } else if !word.isEmpty { tokens.append(.word(word)) }
            word = ""
        }
        for character in line {
            if let open = quote {
                if character == open { tokens.append(.quoted(word)); word = ""; quote = nil } else { word.append(character) }
                continue
            }
            switch character {
            case "!", "#":
                finish()
                return tokens
            case "'", "\"":
                finish()
                quote = character
            case "=":
                finish()
                tokens.append(.equals)
            case "/":
                finish()
                tokens.append(.end)
            case "(":
                // "celldm (1)" is one name.
                if word.isEmpty, case .word(let name)? = tokens.last { word = name; tokens.removeLast() }
                inParentheses = true
                word.append(character)
            case ")":
                inParentheses = false
                word.append(character)
            case _ where character.isWhitespace:
                if !inParentheses { finish() }
            case "," where !inParentheses:
                finish()
            default:
                word.append(character)
            }
        }
        finish()
        return tokens
    }

    // MARK: Values

    private func value(_ name: String, of group: String) -> Value? {
        groups[group]?[name.hasSuffix(")") ? name : name + "(1)"]
    }

    func text(_ name: String, of group: String) -> String? { value(name, of: group)?.text }

    func number(_ name: String, of group: String) throws -> Double? {
        guard let value = value(name, of: group) else { return nil }
        guard let number = Double(fortran: Substring(value.text)) else {
            throw TextProblem(reason: "\(name) is no number: \(value.text)", line: value.line)
        }
        return number
    }

    func integer(_ name: String, of group: String) throws -> Int? {
        guard let value = value(name, of: group) else { return nil }
        guard let number = Int(value.text) else {
            throw TextProblem(reason: "\(name) is no whole number: \(value.text)", line: value.line)
        }
        return number
    }

    /// ".true.", ".T." and "true" are all true for Fortran.
    func flag(_ name: String, of group: String) throws -> Bool? {
        guard let value = value(name, of: group) else { return nil }
        switch value.text.lowercased().first(where: { $0 != "." }) {
        case "t": return true
        case "f": return false
        default: throw TextProblem(reason: "\(name) is neither true nor false: \(value.text)", line: value.line)
        }
    }
}
