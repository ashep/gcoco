/// A piece with its placement offset: adding the offset to the piece's own
/// coordinates gives working-area coordinates.
public struct Placement: Sendable {
    public var piece: Piece
    public var offset: Point

    public init(piece: Piece, offset: Point) {
        self.piece = piece
        self.offset = offset
    }

    /// The piece's bounding box in working-area coordinates.
    public var placedBox: BBox { piece.box.offset(by: offset) }
}

/// A set of pieces cut together in one working area; written as one output file.
public typealias Batch = [Placement]

public struct PackResult: Sendable {
    public var batches: [Batch]
    /// Pieces larger than the working area, which fit in no batch.
    public var unplaced: [Piece]
}

/// Which way automatic placement fills the working area first.
public enum FillDirection: String, CaseIterable, Codable, Sendable {
    /// Rows along X from the origin, then upwards: the unused stock is left as a strip along the top.
    case right
    /// Columns along Y from the origin, then rightwards: the unused stock is left as a strip on the right.
    case up
}

/// Arranges pieces with the Maximal Rectangles algorithm, largest area first.
/// Each piece goes to the free position that keeps the layout lowest (filling
/// `.right`) or leftmost (filling `.up`), so pieces fill rows or columns from the
/// origin. With `rotate`, each piece may also be turned 90° when that places it
/// better; its current orientation wins ties.
public enum Packer {
    struct Rect: Equatable {
        var x, y, w, h: Double
    }

    /// Packs pieces into as many batches as needed.
    public static func pack(_ pieces: [Piece], width: Double, height: Double, spacing: Double,
                            rotate: Bool = false, fill direction: FillDirection = .right) -> PackResult {
        place(pieces, into: [], width: width, height: height, spacing: spacing, rotate: rotate, fill: direction)
    }

    /// Adds pieces to existing batches, keeping what is already placed where it is:
    /// each batch is filled in order, then new batches are created for the rest.
    public static func place(_ pieces: [Piece], into existing: [Batch],
                             width: Double, height: Double, spacing: Double,
                             rotate: Bool = false, fill direction: FillDirection = .right) -> PackResult {
        // Stable sort keeps input order for equal areas, so results are deterministic.
        var remaining = pieces.enumerated()
            .sorted { $0.element.box.area != $1.element.box.area
                ? $0.element.box.area > $1.element.box.area
                : $0.offset < $1.offset }
            .map(\.element)

        let unplaced = remaining.filter { p in
            let w = p.box.width + spacing, h = p.box.height + spacing
            return (w > width || h > height) && (!rotate || h > width || w > height)
        }
        let unplacedIDs = Set(unplaced.map(\.id))
        remaining.removeAll { unplacedIDs.contains($0.id) }

        var batches = existing
        for i in batches.indices where !remaining.isEmpty {
            let (added, leftover) = fill(remaining, occupied: batches[i], width: width, height: height,
                                       spacing: spacing, rotate: rotate, direction: direction)
            batches[i] += added
            remaining = leftover
        }
        while !remaining.isEmpty {
            let (added, leftover) = fill(remaining, occupied: [], width: width, height: height,
                                       spacing: spacing, rotate: rotate, direction: direction)
            batches.append(added)
            remaining = leftover
        }
        return PackResult(batches: batches, unplaced: unplaced)
    }

    /// Places as many pieces as possible into one working area that already holds `occupied`.
    static func fill(_ pieces: [Piece], occupied: Batch,
                     width: Double, height: Double, spacing: Double, rotate: Bool,
                     direction: FillDirection) -> (Batch, [Piece]) {
        var free = [Rect(x: 0, y: 0, w: width, h: height)]
        for p in occupied {
            let b = p.placedBox
            free = cut(free, by: Rect(x: b.minX, y: b.minY, w: b.width + spacing, h: b.height + spacing))
        }

        var batch: Batch = []
        var leftover: [Piece] = []
        for original in pieces {
            // Orientations are compared by box only: turning the toolpath of a
            // piece with many curves is costly, so only the winner is turned.
            let turns: [Rotation] = rotate && original.box.width != original.box.height ? [.none, .ccw90] : [.none]
            var best: (turn: Rotation, index: Int, score: Score)?
            for turn in turns {
                let box = turn.apply(original.box)
                if let fit = bestFit(free, box.width + spacing, box.height + spacing, direction),
                   best.map({ fit.score < $0.score }) ?? true {
                    best = (turn, fit.index, fit.score)
                }
            }
            guard let (turn, idx, _) = best else {
                leftover.append(original)
                continue
            }
            let p = original.rotated(by: turn)
            let f = free[idx]
            batch.append(Placement(piece: p, offset: Point(x: f.x - p.box.minX, y: f.y - p.box.minY)))
            free = cut(free, by: Rect(x: f.x, y: f.y, w: p.box.width + spacing, h: p.box.height + spacing))
        }
        return (batch, leftover)
    }

    /// Splits every free rectangle around `placed`, then drops rectangles
    /// contained in another one.
    static func cut(_ free: [Rect], by placed: Rect) -> [Rect] {
        removeContained(free.flatMap { splitAround($0, placed) })
    }

    /// Splits fr around placed, returning up to 4 maximal rectangles.
    /// If placed doesn't intersect fr, fr is returned unchanged.
    static func splitAround(_ fr: Rect, _ placed: Rect) -> [Rect] {
        if placed.x >= fr.x + fr.w || placed.x + placed.w <= fr.x ||
            placed.y >= fr.y + fr.h || placed.y + placed.h <= fr.y {
            return [fr]
        }
        var out: [Rect] = []
        if placed.x > fr.x {
            out.append(Rect(x: fr.x, y: fr.y, w: placed.x - fr.x, h: fr.h))
        }
        if placed.x + placed.w < fr.x + fr.w {
            out.append(Rect(x: placed.x + placed.w, y: fr.y, w: fr.x + fr.w - placed.x - placed.w, h: fr.h))
        }
        if placed.y > fr.y {
            out.append(Rect(x: fr.x, y: fr.y, w: fr.w, h: placed.y - fr.y))
        }
        if placed.y + placed.h < fr.y + fr.h {
            out.append(Rect(x: fr.x, y: placed.y + placed.h, w: fr.w, h: fr.y + fr.h - placed.y - placed.h))
        }
        return out
    }

    static func removeContained(_ rects: [Rect]) -> [Rect] {
        rects.enumerated().filter { i, r in
            !rects.enumerated().contains { j, other in
                // Of two identical rectangles keep the first one.
                i != j && contains(other, r) && (other != r || j < i)
            }
        }.map(\.element)
    }

    static func contains(_ outer: Rect, _ inner: Rect) -> Bool {
        outer.x <= inner.x && outer.y <= inner.y &&
            outer.x + outer.w >= inner.x + inner.w &&
            outer.y + outer.h >= inner.y + inner.h
    }

    /// Lower is better: compared as a tuple, the far edge across the fill
    /// direction, then the position along it, then the leftover short side.
    typealias Score = (Double, Double, Double)

    /// The free rectangle whose bottom-left corner places a pw × ph piece best
    /// for `direction` (bottom-left rule), or nil if none fits.
    static func bestFit(_ free: [Rect], _ pw: Double, _ ph: Double,
                        _ direction: FillDirection) -> (index: Int, score: Score)? {
        var best: (index: Int, score: Score)?
        for (i, f) in free.enumerated() where pw <= f.w && ph <= f.h {
            let shortSide = min(f.w - pw, f.h - ph)
            let score: Score = direction == .right
                ? (f.y + ph, f.x, shortSide)
                : (f.x + pw, f.y, shortSide)
            if best.map({ score < $0.score }) ?? true {
                best = (i, score)
            }
        }
        return best
    }
}
