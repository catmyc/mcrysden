import Foundation

/// The names and values of a CIF, without their meaning (CIF 1.1 syntax). Names are in small
/// letters, and the dots of the macromolecular dictionary count as underscores.
///
/// Values stay in the text until they are asked for: a protein has millions of them, and few
/// matter here.
struct CIFDocument {
    /// A value: some bytes of the text.
    struct Value {
        fileprivate var start: UInt32
        fileprivate var end: UInt32
        fileprivate var isQuoted: Bool
    }

    struct Loop {
        var names: [String] = []
        /// Row after row.
        var values: [Value] = []
        var rowCount: Int { names.isEmpty ? 0 : values.count / names.count }

        /// The column with the first of these names that the loop has.
        func column(_ candidates: String...) -> Int? {
            candidates.lazy.compactMap(names.firstIndex(of:)).first
        }

        func value(_ row: Int, _ column: Int) -> Value { values[row * names.count + column] }
    }

    struct Block {
        var name: String
        var items: [String: Value] = [:]
        var loops: [Loop] = []
    }

    /// The first block holds what comes before the first "data_" line: nothing in a correct file.
    private(set) var blocks = [Block(name: "")]
    private let bytes: [UInt8]

    /// - Parameter isWanted: Tells by a name whether its loop is worth keeping.
    init(_ text: String, isWanted: (String) -> Bool) {
        bytes = Array(text.utf8)
        var scanner = CIFScanner(bytes: bytes)
        var name: String?
        var loop: Loop?
        var keepsValues = false

        func finishLoop(in blocks: inout [Block]) {
            if let finished = loop, keepsValues { blocks[blocks.count - 1].loops.append(finished) }
            loop = nil
        }
        while let value = scanner.next() {
            switch value.isQuoted ? nil : scanner.keyword(at: value) {
            case .block(let blockName):
                finishLoop(in: &blocks)
                name = nil
                blocks.append(Block(name: blockName))
            case .loop:
                finishLoop(in: &blocks)
                name = nil
                loop = Loop()
                keepsValues = false
            case .other:
                finishLoop(in: &blocks)
                name = nil
            case .name(let found):
                if loop?.values.isEmpty == true, name == nil {
                    loop?.names.append(found)
                    keepsValues = keepsValues || isWanted(found)
                } else {
                    finishLoop(in: &blocks)
                    name = found
                }
            case nil:
                if loop != nil {
                    // Values of an unwanted loop only mark that its names have ended.
                    if keepsValues || loop?.values.isEmpty == true { loop?.values.append(value) }
                } else if let item = name {
                    blocks[blocks.count - 1].items[item] = value
                    name = nil
                }
            }
        }
        finishLoop(in: &blocks)
    }

    // MARK: Values

    /// nil for the placeholders "." and "?".
    func text(_ value: Value?) -> String? {
        guard let value else { return nil }
        let range = Int(value.start)..<Int(value.end)
        if !value.isQuoted, range.count == 1, bytes[range.lowerBound] == UInt8(ascii: ".")
            || bytes[range.lowerBound] == UInt8(ascii: "?") { return nil }
        return String(decoding: bytes[range], as: UTF8.self)
    }

    /// A number without its standard uncertainty: "5.4307(2)" is 5.4307.
    func number(_ value: Value?) -> Double? {
        guard let text = text(value) else { return nil }
        guard let number = Double(text.prefix { $0 != "(" }.trimmingCharacters(in: .whitespaces)),
              number.isFinite else { return nil }
        return number
    }

    /// The line of the text that a value is on, counted from 1.
    func line(of value: Value) -> Int {
        1 + bytes[..<Int(value.start)].reduce(0) { $0 + ($1 == UInt8(ascii: "\n") ? 1 : 0) }
    }
}

/// Splits the text of a CIF into words.
private struct CIFScanner {
    enum Keyword { case block(String), loop, other, name(String) }

    let bytes: [UInt8]
    private var position = 0

    init(bytes: [UInt8]) { self.bytes = bytes }

    mutating func next() -> CIFDocument.Value? {
        skipBlanksAndComments()
        guard position < bytes.count else { return nil }
        switch bytes[position] {
        case UInt8(ascii: ";") where position == 0 || bytes[position - 1] == UInt8(ascii: "\n"):
            return textField()
        case UInt8(ascii: "'"), UInt8(ascii: "\""):
            return quoted(by: bytes[position])
        default:
            let start = position
            while position < bytes.count, !isBlank(position) { position += 1 }
            return value(start, position, isQuoted: false)
        }
    }

    /// The meaning of a word that is not a value.
    func keyword(at value: CIFDocument.Value) -> Keyword? {
        let word = bytes[Int(value.start)..<Int(value.end)]
        guard let first = word.first else { return nil }
        if first == UInt8(ascii: "_") {
            return .name(String(decoding: word, as: UTF8.self).lowercased().replacingOccurrences(of: ".", with: "_"))
        }
        // All keywords have an underscore after four to six letters.
        guard word.count >= 5, word.prefix(7).contains(UInt8(ascii: "_")) else { return nil }
        let text = String(decoding: word, as: UTF8.self)
        let small = text.lowercased()
        if small.hasPrefix("data_") { return .block(String(text.dropFirst(5))) }
        if small == "loop_" { return .loop }
        return small.hasPrefix("save_") || small == "global_" || small == "stop_" ? .other : nil
    }

    private mutating func skipBlanksAndComments() {
        while position < bytes.count {
            if isBlank(position) {
                position += 1
            } else if bytes[position] == UInt8(ascii: "#") {
                while position < bytes.count, bytes[position] != UInt8(ascii: "\n") { position += 1 }
            } else {
                return
            }
        }
    }

    /// Text over several lines, between semicolons at the start of a line.
    private mutating func textField() -> CIFDocument.Value {
        let start = position + 1
        position = start
        while position < bytes.count {
            if bytes[position] == UInt8(ascii: ";"), bytes[position - 1] == UInt8(ascii: "\n") {
                position += 1
                return value(start, position - 2, isQuoted: true)
            }
            position += 1
        }
        return value(start, position, isQuoted: true)
    }

    /// A quotation mark ends the text only in front of a blank: 'the unit's cell' is one value.
    private mutating func quoted(by mark: UInt8) -> CIFDocument.Value {
        let start = position + 1
        position = start
        while position < bytes.count, bytes[position] != UInt8(ascii: "\n") {
            if bytes[position] == mark, position + 1 == bytes.count || isBlank(position + 1) {
                position += 1
                return value(start, position - 1, isQuoted: true)
            }
            position += 1
        }
        return value(start, position, isQuoted: true)
    }

    private func isBlank(_ index: Int) -> Bool {
        let byte = bytes[index]
        return byte == UInt8(ascii: " ") || byte == UInt8(ascii: "\n") || byte == UInt8(ascii: "\t")
    }

    private func value(_ start: Int, _ end: Int, isQuoted: Bool) -> CIFDocument.Value {
        CIFDocument.Value(start: UInt32(start), end: UInt32(max(start, end)), isQuoted: isQuoted)
    }
}
