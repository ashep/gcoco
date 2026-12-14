import Foundation

/// Line-level helpers shared by the parser and the combiner, so both recognise
/// G-code lines the same way.
enum Lexer {
    /// Splits text into lines: a trailing "\r"
    /// is dropped and a final newline does not produce an empty last line.
    static func lines(of text: String) -> [String] {
        // "\r\n" is a single Character in Swift, so it must be matched as a whole.
        var result = text.split(omittingEmptySubsequences: false, whereSeparator: { (c: Character) in
            c == "\n" || c == "\r\n"
        }).map { line -> String in
            line.last == "\r" ? String(line.dropLast()) : String(line)
        }
        if result.last == "" {
            result.removeLast()
        }
        return result
    }

    static func trim<S: StringProtocol>(_ s: S) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func fields<S: StringProtocol>(_ s: S) -> [String] {
        s.split(whereSeparator: { (c: Character) in c.isWhitespace }).map { String($0) }
    }

    /// Whether the word starts with a coordinate/parameter letter, which marks a
    /// modal move such as "X131.9 F200" that has no explicit G command.
    static func isCoordAxis(_ word: String) -> Bool {
        guard let c = word.utf8.first else { return false }
        switch c {
        case UInt8(ascii: "X"), UInt8(ascii: "Y"), UInt8(ascii: "Z"), UInt8(ascii: "F"),
             UInt8(ascii: "I"), UInt8(ascii: "J"), UInt8(ascii: "K"), UInt8(ascii: "R"),
             UInt8(ascii: "A"), UInt8(ascii: "B"), UInt8(ascii: "C"):
            return true
        default:
            return false
        }
    }

    /// Splits a word like "X-1.5" into its letter and numeric value.
    /// Returns nil when the word is shorter than two characters or the value is not a number.
    static func param(_ word: String) -> (letter: Character, value: Double)? {
        guard word.utf8.count >= 2, let letter = word.first,
              let value = Double(word.dropFirst()) else { return nil }
        return (letter, value)
    }

    static let linearMoves: Set<String> = ["G0", "G00", "G1", "G01"]
    static let arcMoves: Set<String> = ["G2", "G02", "G3", "G03"]

    static func format(_ v: Double) -> String {
        String(format: "%.3f", v)
    }
}
