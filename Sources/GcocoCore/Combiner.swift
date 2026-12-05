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
    @discardableResult
    public static func write(_ batches: [Batch], safeZ: Double, to directory: URL, date: Date = Date()) throws -> [URL] {
        try batches.enumerated().map { i, batch in
            let url = directory.appendingPathComponent(fileName(forBatch: i + 1))
            let text = render(batch, safeZ: safeZ, number: i + 1, total: batches.count, date: date)
            try text.write(to: url, atomically: true, encoding: .utf8)
            return url
        }
    }

    /// The combined G-code for one batch.
    public static func render(_ batch: Batch, safeZ: Double, number: Int, total: Int, date: Date = Date()) -> String {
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
            for line in p.piece.lines {
                if let t = transform(line, by: p.offset) { emit(t) }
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

    /// Offsets X/Y in a move line. Returns nil when the line must be dropped.
    /// Non-move lines and comments are returned unchanged.
    static func transform(_ line: String, by offset: Point) -> String? {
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

        // Explicit moves keep their command word; in modal moves every word is a parameter.
        var result: [String] = isModal ? [] : [cmd]
        for w in Lexer.fields(trimmed).dropFirst(isModal ? 0 : 1) {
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
