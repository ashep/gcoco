import Foundation

public enum Combiner {
    /// Codes stripped from input programs; the combined file sets units and
    /// mode itself and ends with its own M2.
    static let skipCommands: Set<String> = [
        "G20", "G21",
        "G90", "G91",
        "G28", // homing uses machine coordinates, not the work coordinate system
        "M2", "M02",
        "M30",
    ]

    /// File name for a batch, numbered from 1.
    public static func fileName(forBatch number: Int) -> String {
        "combined_\(number).gcode"
    }

    /// Writes one combined file per batch into `directory` and returns their URLs.
    /// See `render` for `rapidAbove`.
    @discardableResult
    public static func write(_ batches: [Batch], safeZ: Double, rapidAbove: Double? = nil,
                             to directory: URL, date: Date = Date()) throws -> [URL] {
        try batches.enumerated().map { i, batch in
            let url = directory.appendingPathComponent(fileName(forBatch: i + 1))
            let text = render(batch, safeZ: safeZ, rapidAbove: rapidAbove, number: i + 1, total: batches.count, date: date)
            try text.write(to: url, atomically: true, encoding: .utf8)
            return url
        }
    }

    /// The combined G-code for one batch.
    ///
    /// With `rapidAbove` set, G1 moves that start and end at or above that Z are
    /// written as G0. CAM tools like Fusion for Personal Use slow travel down to
    /// the cutting feed rate this way. Without it, input lines are kept as they are.
    public static func render(_ batch: Batch, safeZ: Double, rapidAbove: Double? = nil,
                              number: Int, total: Int, date: Date = Date()) -> String {
        let stamp = ISO8601DateFormatter.string(from: date, timeZone: .current, formatOptions: .withInternetDateTime)
        var out = ""
        func emit(_ s: String) {
            out += s
            out += "\n"
        }

        emit("; gcoco combined file \(number) of \(total)")
        emit("; generated: \(stamp)")
        emit("G21")
        emit("G90")
        emit("G0 Z\(Lexer.format(safeZ))")

        for (j, p) in batch.enumerated() {
            emit("")
            emit("; === piece: \(p.piece.name) at X=\(Lexer.format(p.offset.x)) Y=\(Lexer.format(p.offset.y)) ===")
            // Rapid to the piece's bounding-box corner in the working area.
            emit("G0 X\(Lexer.format(p.offset.x + p.piece.box.minX)) Y\(Lexer.format(p.offset.y + p.piece.box.minY))")
            var state = ToolState()
            for line in p.piece.lines {
                if let t = transform(line, by: p.offset, rotation: p.piece.rotation, rapidAbove: rapidAbove, state: &state) {
                    emit(t)
                }
            }
            if j < batch.count - 1 {
                emit("G0 Z\(Lexer.format(safeZ))")
            }
        }

        emit("")
        emit("G0 Z\(Lexer.format(safeZ))")
        emit("G0 X0 Y0")
        emit("M2")
        return out
    }

    /// What the combiner knows about the machine while it copies one program.
    struct ToolState {
        /// Tool position in the program's own coordinates (needed for rotation).
        var position = Point.zero
        /// Tool height; unknown until the program sets it.
        var z: Double?
        /// Motion mode (G0–G3) the program is in.
        var mode = "G0"
        /// Motion mode the written file leaves the machine in. It differs from
        /// `mode` only after a G1 was rewritten as G0.
        var outMode = "G0"
    }

    /// Transforms an unrotated line with no rapid conversion.
    static func transform(_ line: String, by offset: Point) -> String? {
        var state = ToolState()
        return transform(line, by: offset, state: &state)
    }

    static let canonicalMode = ["G0": "G0", "G00": "G0", "G1": "G1", "G01": "G1",
                                "G2": "G2", "G02": "G2", "G3": "G3", "G03": "G3"]

    /// Rotates and offsets X/Y in a move line. Returns nil when the line must be dropped.
    /// Non-move lines and comments are returned unchanged.
    ///
    /// Without rotation each axis is shifted on its own. With rotation an X-only
    /// move can become a Y move, so `state.position` tracks the tool position in
    /// the program's own coordinates and both X and Y are written whenever either
    /// is given; I/J arc-centre offsets are rotated too (G2/G3 keep their direction).
    ///
    /// With `rapidAbove`, a G1 that starts and ends at or above that height is
    /// written as G0, and the next move that cuts gets its G word back.
    static func transform(_ line: String, by offset: Point, rotation: Rotation = .none,
                          rapidAbove: Double? = nil, state: inout ToolState) -> String? {
        var trimmed = Lexer.trim(line)
        guard let first = trimmed.first, first != ";", first != "(" else { return line }

        var comment = ""
        if let i = trimmed.firstIndex(of: ";") {
            comment = " " + trimmed[i...]
            trimmed = Lexer.trim(trimmed[..<i])
        }

        let words = Lexer.fields(trimmed.uppercased())
        guard let cmd = words.first else { return line }
        if skipCommands.contains(cmd) { return nil }

        let isModal = Lexer.isCoordAxis(cmd)
        if !isModal && !Lexer.linearMoves.contains(cmd) && !Lexer.arcMoves.contains(cmd) {
            return line
        }

        let params = Lexer.fields(trimmed).dropFirst(isModal ? 0 : 1)

        // Motion mode and height after this line, and whether it may go at rapid speed.
        let mode = isModal ? state.mode : canonicalMode[cmd]!
        var toZ = state.z
        for w in params {
            if let p = Lexer.param(w), p.letter.uppercased() == "Z" { toZ = p.value }
        }
        var rapid = false
        if let h = rapidAbove, mode == "G1", let from = state.z, let to = toZ {
            rapid = from >= h && to >= h
            // A purely vertical G1 that crosses the height is split there: the part
            // above goes at rapid, the part below keeps the feed rate.
            let vertical = params.allSatisfy { w in
                guard let p = Lexer.param(w) else { return true }
                return !["X", "Y", "I", "J"].contains(p.letter.uppercased())
            }
            if vertical && ((from > h && to < h) || (from < h && to > h)) {
                let others = params.compactMap { w -> String? in
                    guard let p = Lexer.param(w) else { return w }
                    let axis = p.letter.uppercased()
                    return axis == "Z" ? nil : axis + Lexer.format(p.value)
                }
                let feedPart = (["G1", "Z" + Lexer.format(to < h ? to : h)] + others).joined(separator: " ")
                let lines: [String]
                if to < h {
                    // Down: rapid to the height, then feed into the stock.
                    let g0 = !isModal || state.outMode != "G0" ? "G0 " : ""
                    lines = [g0 + "Z" + Lexer.format(h), feedPart]
                } else {
                    // Up: feed out of the stock to the height, then rapid.
                    lines = [feedPart, "G0 Z" + Lexer.format(to)]
                }
                state.mode = mode
                state.outMode = to < h ? "G1" : "G0"
                state.z = to
                return lines.joined(separator: "\n") + comment
            }
        }
        let written = rapid ? "G0" : mode

        // Explicit moves keep their command word as spelled unless it becomes G0; in
        // modal moves every word is a parameter, and a G word is added only when the
        // machine would otherwise be left in the wrong mode.
        var result: [String]
        if !isModal {
            result = [rapid ? "G0" : cmd]
        } else {
            result = written == state.outMode ? [] : [written]
        }
        state.mode = mode
        state.outMode = written
        state.z = toZ

        if rotation == .none {
            for w in params {
                guard let p = Lexer.param(w) else {
                    result.append(w)
                    continue
                }
                let axis = p.letter.uppercased()
                switch axis {
                case "X": result.append("X" + Lexer.format(p.value + offset.x))
                case "Y": result.append("Y" + Lexer.format(p.value + offset.y))
                default: result.append(axis + Lexer.format(p.value))
                }
            }
            return result.joined(separator: " ") + comment
        }

        var x: Double?, y: Double?, i: Double?, j: Double?
        for w in params {
            guard let p = Lexer.param(w) else { continue }
            switch p.letter.uppercased() {
            case "X": x = p.value
            case "Y": y = p.value
            case "I": i = p.value
            case "J": j = p.value
            default: break
            }
        }
        let target = Point(x: x ?? state.position.x, y: y ?? state.position.y)
        let placed = rotation.apply(target) + offset
        // Adding zero turns the -0.0 that rotation can produce into 0.0, so "-0.000" is never written.
        let centre = rotation.apply(Point(x: i ?? 0, y: j ?? 0)) + .zero

        var wroteXY = false, wroteIJ = false
        for w in params {
            guard let p = Lexer.param(w) else {
                result.append(w)
                continue
            }
            let axis = p.letter.uppercased()
            switch axis {
            case "X", "Y":
                if !wroteXY {
                    result.append("X" + Lexer.format(placed.x))
                    result.append("Y" + Lexer.format(placed.y))
                    wroteXY = true
                }
            case "I", "J":
                if !wroteIJ {
                    result.append("I" + Lexer.format(centre.x))
                    result.append("J" + Lexer.format(centre.y))
                    wroteIJ = true
                }
            default:
                result.append(axis + Lexer.format(p.value))
            }
        }
        if wroteXY { state.position = target }
        return result.joined(separator: " ") + comment
    }
}

/// Problems found in a hand-edited layout.
public struct PlacementIssues: OptionSet, Sendable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    /// The piece's bounding box leaves the working area.
    public static let outOfBounds = PlacementIssues(rawValue: 1 << 0)
    /// The piece is closer to another piece than the spacing allows.
    public static let tooClose = PlacementIssues(rawValue: 1 << 1)
}

public enum LayoutCheck {
    static let epsilon = 1e-6

    /// Issues for each placement in a batch, in batch order.
    public static func issues(in batch: Batch, width: Double, height: Double, spacing: Double) -> [PlacementIssues] {
        let boxes = batch.map(\.placedBox)
        var result = [PlacementIssues](repeating: [], count: batch.count)
        for (i, b) in boxes.enumerated() {
            if b.minX < -epsilon || b.minY < -epsilon || b.maxX > width + epsilon || b.maxY > height + epsilon {
                result[i].insert(.outOfBounds)
            }
            for j in boxes.indices where j > i && tooClose(b, boxes[j], spacing: spacing) {
                result[i].insert(.tooClose)
                result[j].insert(.tooClose)
            }
        }
        return result
    }

    /// Whether the gap between two boxes is smaller than `spacing` on both axes.
    static func tooClose(_ a: BBox, _ b: BBox, spacing: Double) -> Bool {
        let gap = spacing - epsilon
        return a.minX < b.maxX + gap && b.minX < a.maxX + gap &&
            a.minY < b.maxY + gap && b.minY < a.maxY + gap
    }
}
