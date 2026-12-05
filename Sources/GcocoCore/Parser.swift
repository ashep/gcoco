import Foundation

/// A G-code program loaded from one file: its source lines plus the geometry
/// derived from them.
public struct Piece: Identifiable, Sendable {
    public let id: UUID
    /// Display name, normally the file's base name.
    public var name: String
    public let lines: [String]
    public let box: BBox
    /// Toolpath in the program's own coordinates, for previews.
    public let segments: [Segment]

    public init(id: UUID = UUID(), name: String, lines: [String], box: BBox, segments: [Segment]) {
        self.id = id
        self.name = name
        self.lines = lines
        self.box = box
        self.segments = segments
    }

    /// A copy of this piece with a new identity, for cutting the same part more than once.
    public func duplicate() -> Piece {
        Piece(name: name, lines: lines, box: box, segments: segments)
    }
}

public enum ParseError: Error, CustomStringConvertible, Equatable {
    case noXYMoves
    case unreadable(String)

    public var description: String {
        switch self {
        case .noXYMoves: return "no XY moves found"
        case .unreadable(let reason): return reason
        }
    }
}

public enum Parser {
    /// Parses G-code text. The bounding box covers every XY position a G0–G3
    /// move visits; arcs are sampled at 36 points.
    public static func parse(text: String, name: String) throws -> Piece {
        let lines = Lexer.lines(of: text)
        var x = 0.0, y = 0.0
        var absolute = true // G90 is the default
        var rapid = true    // motion mode for modal moves, used only for previews
        var box: BBox?
        var segments: [Segment] = []

        func visit(_ px: Double, _ py: Double) {
            guard var b = box else {
                box = BBox(minX: px, minY: py, maxX: px, maxY: py)
                return
            }
            b.minX = min(b.minX, px)
            b.maxX = max(b.maxX, px)
            b.minY = min(b.minY, py)
            b.maxY = max(b.maxY, py)
            box = b
        }

        /// Reads the X/Y target and I/J arc-centre offsets from words.
        func target(_ words: ArraySlice<String>) -> (x: Double, y: Double, i: Double, j: Double, hasXY: Bool) {
            var nx = x, ny = y, i = 0.0, j = 0.0, hasXY = false
            for w in words {
                guard let p = Lexer.param(w) else { continue }
                switch p.letter {
                case "X": nx = absolute ? p.value : x + p.value; hasXY = true
                case "Y": ny = absolute ? p.value : y + p.value; hasXY = true
                case "I": i = p.value
                case "J": j = p.value
                default: break
                }
            }
            return (nx, ny, i, j, hasXY)
        }

        func linearMove(_ words: ArraySlice<String>) {
            let t = target(words)
            if t.hasXY {
                if t.x != x || t.y != y {
                    segments.append(Segment(from: Point(x: x, y: y), to: Point(x: t.x, y: t.y), rapid: rapid))
                }
                x = t.x
                y = t.y
                visit(x, y)
            }
        }

        for raw in lines {
            var line = Lexer.trim(raw)
            guard let first = line.first, first != ";", first != "(" else { continue }
            if let i = line.firstIndex(of: ";") { line = Lexer.trim(line[..<i]) }
            if let i = line.firstIndex(of: "(") { line = Lexer.trim(line[..<i]) }

            let words = Lexer.fields(line.uppercased())
            guard let cmd = words.first else { continue }

            // Mode changes may share a line with other codes, e.g. "G28 G91 Z0".
            for w in words {
                if w == "G90" { absolute = true } else if w == "G91" { absolute = false }
            }

            if Lexer.linearMoves.contains(cmd) {
                rapid = cmd == "G0" || cmd == "G00"
                linearMove(words.dropFirst())
            } else if Lexer.arcMoves.contains(cmd) {
                // Modal arc continuations are not handled (rare in practice).
                let clockwise = cmd == "G2" || cmd == "G02"
                let t = target(words.dropFirst())
                let cx = x + t.i, cy = y + t.j
                let r = hypot(x - cx, y - cy)
                let start = atan2(y - cy, x - cx)
                let end = atan2(t.y - cy, t.x - cx)
                var sweep = end - start
                if clockwise {
                    if sweep > 0 { sweep -= 2 * .pi }
                } else if sweep < 0 {
                    sweep += 2 * .pi
                }
                let steps = 36
                var prev = Point(x: x, y: y)
                for k in 0...steps {
                    let a = start + sweep * Double(k) / Double(steps)
                    let p = Point(x: cx + r * cos(a), y: cy + r * sin(a))
                    visit(p.x, p.y)
                    if k > 0 { segments.append(Segment(from: prev, to: p, rapid: false)) }
                    prev = p
                }
                let endPoint = Point(x: t.x, y: t.y)
                if prev != endPoint { segments.append(Segment(from: prev, to: endPoint, rapid: false)) }
                x = t.x
                y = t.y
                visit(x, y)
                rapid = false
            } else if Lexer.isCoordAxis(cmd) {
                linearMove(words[...])
            }
        }

        guard let box else { throw ParseError.noXYMoves }
        return Piece(name: name, lines: lines, box: box, segments: segments)
    }

    /// Loads and parses a G-code file.
    public static func parse(fileAt url: URL) throws -> Piece {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw ParseError.unreadable(error.localizedDescription)
        }
        // CAM tools sometimes write non-UTF-8 comments; fall back to Latin-1.
        let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
        return try parse(text: text, name: url.lastPathComponent)
    }
}
