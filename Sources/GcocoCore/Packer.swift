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

/// Arranges pieces with the Maximal Rectangles algorithm (best short side fit),
/// largest area first, without rotation.
public enum Packer {
    struct Rect: Equatable {
        var x, y, w, h: Double
    }

    /// Packs pieces into as many batches as needed.
    public static func pack(_ pieces: [Piece], width: Double, height: Double, spacing: Double) -> PackResult {
        place(pieces, into: [], width: width, height: height, spacing: spacing)
    }

    /// Adds pieces to existing batches, keeping what is already placed where it is:
    /// each batch is filled in order, then new batches are created for the rest.
    public static func place(_ pieces: [Piece], into existing: [Batch],
                             width: Double, height: Double, spacing: Double) -> PackResult {
        // Stable sort keeps input order for equal areas, so results are deterministic.
        var remaining = pieces.enumerated()
            .sorted { $0.element.box.area != $1.element.box.area
                ? $0.element.box.area > $1.element.box.area
                : $0.offset < $1.offset }
            .map(\.element)

        let unplaced = remaining.filter { $0.box.width + spacing > width || $0.box.height + spacing > height }
        let unplacedIDs = Set(unplaced.map(\.id))
        remaining.removeAll { unplacedIDs.contains($0.id) }

        var batches = existing
        for i in batches.indices where !remaining.isEmpty {
            let (added, leftover) = fill(remaining, occupied: batches[i], width: width, height: height, spacing: spacing)
            batches[i] += added
            remaining = leftover
        }
        while !remaining.isEmpty {
            let (added, leftover) = fill(remaining, occupied: [], width: width, height: height, spacing: spacing)
            batches.append(added)
            remaining = leftover
        }
        return PackResult(batches: batches, unplaced: unplaced)
    }

    /// Places as many pieces as possible into one working area that already holds `occupied`.
    static func fill(_ pieces: [Piece], occupied: Batch,
                     width: Double, height: Double, spacing: Double) -> (Batch, [Piece]) {
        var free = [Rect(x: 0, y: 0, w: width, h: height)]
        for p in occupied {
            let b = p.placedBox
            free = cut(free, by: Rect(x: b.minX, y: b.minY, w: b.width + spacing, h: b.height + spacing))
        }

        var batch: Batch = []
        var leftover: [Piece] = []
        for p in pieces {
            let pw = p.box.width + spacing
            let ph = p.box.height + spacing
            guard let idx = bestFit(free, pw, ph) else {
                leftover.append(p)
                continue
            }
            let f = free[idx]
            batch.append(Placement(piece: p, offset: Point(x: f.x - p.box.minX, y: f.y - p.box.minY)))
            free = cut(free, by: Rect(x: f.x, y: f.y, w: pw, h: ph))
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

    /// The free rectangle with the smallest leftover short side, or nil if none fits.
    static func bestFit(_ free: [Rect], _ pw: Double, _ ph: Double) -> Int? {
        var best: Int?
        var bestScore = Double.infinity
        for (i, f) in free.enumerated() where pw <= f.w && ph <= f.h {
            let score = min(f.w - pw, f.h - ph)
            if score < bestScore {
                bestScore = score
                best = i
            }
        }
        return best
    }
}
