import Foundation

/// A G-code program loaded from one file: its source lines plus the geometry
/// derived from them, possibly rotated.
public struct Piece: Identifiable, Sendable {
    public let id: UUID
    /// Display name, normally the file's base name.
    public var name: String
    /// Source lines as read; rotation is applied when the combined file is written.
    public let lines: [String]
    /// How the program is rotated about its origin. `box` and `segments` include it.
    public let rotation: Rotation
    public let box: BBox
    /// Toolpath in the program's own coordinates, before rotation. Kept as read,
    /// so turning a piece with many curves costs nothing.
    public let sourceSegments: [Segment]
    /// The highest Z the program moves to (its own clearance height), or nil
    /// if it never sets Z. The combiner travels between pieces at least this high.
    public let topZ: Double?

    /// Toolpath in the rotated program's own coordinates, for previews and
    /// tests. Computed on each access.
    public var segments: [Segment] {
        guard rotation != .none else { return sourceSegments }
        return sourceSegments.map { Segment(from: rotation.apply($0.from), to: rotation.apply($0.to), travel: $0.travel) }
    }

    /// `box` includes `rotation`; `segments` does not (they are as read).
    public init(id: UUID = UUID(), name: String, lines: [String], rotation: Rotation = .none,
                box: BBox, segments: [Segment], topZ: Double? = nil) {
        self.id = id
        self.topZ = topZ
        self.name = name
        self.lines = lines
        self.rotation = rotation
        self.box = box
        self.sourceSegments = segments
    }

    /// A copy of this piece with a new identity, for cutting the same part more than once.
    public func duplicate() -> Piece {
        Piece(name: name, lines: lines, rotation: rotation, box: box, segments: sourceSegments, topZ: topZ)
    }

    /// The same piece (same identity) turned a further `step` counter-clockwise.
    public func rotated(by step: Rotation) -> Piece {
        guard step != .none else { return self }
        return Piece(id: id, name: name, lines: lines, rotation: rotation.adding(step),
                     box: step.apply(box), segments: sourceSegments, topZ: topZ)
    }
}

public enum ParseError: Error, CustomStringConvertible, Equatable {
    case noXYMoves
    case unreadable(String)
    /// The file holds binary data (a 3MF or STL model, an archive, an image), not G-code text.
    case notText

    public var description: String {
        switch self {
        case .noXYMoves: return "no XY moves found"
        case .unreadable(let reason): return reason
        case .notText: return "not a G-code file (it holds binary data, not text)"
        }
    }
}

public enum Parser {
    /// Parses G-code text. The bounding box covers every XY position a G0–G3
    /// move visits. Arcs, given by I/J or R, are drawn as 36 chords but measured exactly.
    public static func parse(text: String, name: String) throws -> Piece {
        let lines = Lexer.lines(of: text)
        var x = 0.0, y = 0.0
        var absolute = true // G90 is the default
        /// Current motion mode (G0–G3); lines that start with an axis word continue it.
        var mode = "G0"
        /// Tool height, unknown until the program sets it.
        var z: Double?
        var topZ: Double?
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

        struct Target {
            var x, y: Double
            var z: Double?
            var i = 0.0, j = 0.0
            /// Arc radius; negative means the longer way round (more than 180°).
            var r: Double?
            var hasXY = false, hasIJ = false
        }

        /// Reads the X/Y/Z target and the arc's I/J centre offsets or R radius from words.
        func target(_ words: ArraySlice<String>) -> Target {
            var t = Target(x: x, y: y, z: z)
            for w in words {
                guard let p = Lexer.param(w) else { continue }
                switch p.letter {
                case "X": t.x = absolute ? p.value : x + p.value; t.hasXY = true
                case "Y": t.y = absolute ? p.value : y + p.value; t.hasXY = true
                case "Z": t.z = absolute ? p.value : (z ?? 0) + p.value
                case "I": t.i = p.value; t.hasIJ = true
                case "J": t.j = p.value; t.hasIJ = true
                case "R": t.r = p.value
                default: break
                }
            }
            return t
        }

        /// Rapids are travel; so are feed moves that stay above the stock (Z > 0
        /// at both ends), which is how some CAM tools (e.g. Fusion for Personal
        /// Use) write travel moves.
        func isTravel(_ t: Target) -> Bool {
            if mode == "G0" { return true }
            guard let from = z, let to = t.z else { return false }
            return from > 0 && to > 0
        }

        func linearMove(_ t: Target) {
            if t.hasXY {
                if t.x != x || t.y != y {
                    segments.append(Segment(from: Point(x: x, y: y), to: Point(x: t.x, y: t.y), travel: isTravel(t)))
                }
                x = t.x
                y = t.y
                visit(x, y)
            }
            z = t.z
        }

        /// Centre of an arc given by its radius. A radius too short to reach the
        /// target (by rounding in semicircles) gives a semicircle.
        func centre(to t: Target, radius: Double, clockwise: Bool) -> Point {
            let dx = t.x - x, dy = t.y - y
            let chord = hypot(dx, dy)
            let height = max(0, radius * radius - chord * chord / 4).squareRoot()
            // The shorter arc has its centre to the left of the chord going
            // counter-clockwise, to the right going clockwise; the longer one opposite.
            let side = clockwise == (radius < 0) ? height : -height
            return Point(x: x + dx / 2 - dy / chord * side, y: y + dy / 2 + dx / chord * side)
        }

        func arcMove(_ t: Target, clockwise: Bool) {
            // A line with neither XY nor IJ in arc mode (e.g. "Z-2") only changes height.
            guard t.hasXY || t.hasIJ else {
                z = t.z
                return
            }
            let travel = isTravel(t)
            var cx = x + t.i, cy = y + t.j
            if let radius = t.r, t.hasXY {
                // With equal start and end a radius does not define a circle.
                guard t.x != x || t.y != y else {
                    z = t.z
                    return
                }
                let c = centre(to: t, radius: radius, clockwise: clockwise)
                cx = c.x
                cy = c.y
            }
            let r = hypot(x - cx, y - cy)
            let start = atan2(y - cy, x - cx)
            let end = atan2(t.y - cy, t.x - cx)
            var sweep = end - start
            if clockwise {
                if sweep >= 0 { sweep -= 2 * .pi }
            } else if sweep <= 0 {
                sweep += 2 * .pi
            }
            // Same start and end point is a full circle.
            if t.x == x && t.y == y { sweep = clockwise ? -2 * .pi : 2 * .pi }
            // The outermost points of the arc usually fall between the samples below.
            let low = min(start, start + sweep), high = max(start, start + sweep)
            for (quarter, dx, dy) in [(0.0, r, 0.0), (1, 0, r), (2, -r, 0), (3, 0, -r)] {
                let angle = quarter * .pi / 2
                let turns = ((low - angle) / (2 * .pi)).rounded(.up)
                if angle + turns * 2 * .pi <= high { visit(cx + dx, cy + dy) }
            }
            let steps = 36
            var prev = Point(x: x, y: y)
            for k in 0...steps {
                let a = start + sweep * Double(k) / Double(steps)
                let p = Point(x: cx + r * cos(a), y: cy + r * sin(a))
                visit(p.x, p.y)
                if k > 0 { segments.append(Segment(from: prev, to: p, travel: travel)) }
                prev = p
            }
            let endPoint = Point(x: t.x, y: t.y)
            // The last sample equals the end point up to rounding; only close a real gap.
            if hypot(prev.x - endPoint.x, prev.y - endPoint.y) > 1e-9 {
                segments.append(Segment(from: prev, to: endPoint, travel: travel))
            }
            x = t.x
            y = t.y
            z = t.z
            visit(x, y)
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

            let params: ArraySlice<String>
            if Lexer.linearMoves.contains(cmd) || Lexer.arcMoves.contains(cmd) {
                mode = ["G00": "G0", "G01": "G1", "G02": "G2", "G03": "G3"][cmd] ?? cmd
                params = words.dropFirst()
            } else if Lexer.isCoordAxis(cmd) {
                params = words[...]
            } else {
                continue
            }

            switch mode {
            case "G2", "G3": arcMove(target(params), clockwise: mode == "G2")
            default: linearMove(target(params))
            }
            if let z { topZ = max(topZ ?? z, z) }
        }

        guard let box else { throw ParseError.noXYMoves }
        return Piece(name: name, lines: lines, box: box, segments: segments, topZ: topZ)
    }

    /// Loads and parses a G-code file.
    public static func parse(fileAt url: URL) throws -> Piece {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw ParseError.unreadable(error.localizedDescription)
        }
        // G-code is text and never holds NUL bytes; binary files do, and read as
        // Latin-1 their junk can look like axis words.
        if data.contains(0) { throw ParseError.notText }
        // CAM tools sometimes write non-UTF-8 comments; fall back to Latin-1.
        let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
        return try parse(text: text, name: url.lastPathComponent)
    }
}
