/// A point in the XY plane, in millimetres.
public struct Point: Hashable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public static let zero = Point(x: 0, y: 0)

    public static func + (a: Point, b: Point) -> Point { Point(x: a.x + b.x, y: a.y + b.y) }
    public static func - (a: Point, b: Point) -> Point { Point(x: a.x - b.x, y: a.y - b.y) }
}

/// The 2D bounding box of all XY moves in a G-code program.
public struct BBox: Equatable, Sendable {
    public var minX: Double
    public var minY: Double
    public var maxX: Double
    public var maxY: Double

    public init(minX: Double, minY: Double, maxX: Double, maxY: Double) {
        self.minX = minX
        self.minY = minY
        self.maxX = maxX
        self.maxY = maxY
    }

    public var width: Double { maxX - minX }
    public var height: Double { maxY - minY }
    public var area: Double { width * height }

    /// The box moved by `offset`.
    public func offset(by offset: Point) -> BBox {
        BBox(minX: minX + offset.x, minY: minY + offset.y, maxX: maxX + offset.x, maxY: maxY + offset.y)
    }
}

/// A straight toolpath segment. Arcs are approximated by several segments.
public struct Segment: Sendable {
    public var from: Point
    public var to: Point
    /// True for moves that do not cut: rapids, and feed moves above the stock.
    public var travel: Bool
}

/// A counter-clockwise rotation about the program origin in 90° steps.
/// Rotations never mirror, so climb and conventional milling are preserved.
public enum Rotation: Int, CaseIterable, Sendable {
    case none = 0, ccw90 = 90, ccw180 = 180, ccw270 = 270

    public var degrees: Int { rawValue }

    /// This rotation followed by `other`.
    public func adding(_ other: Rotation) -> Rotation {
        Rotation(rawValue: (rawValue + other.rawValue) % 360)!
    }

    /// Rotates a point or vector; exact, with no floating-point error.
    public func apply(_ p: Point) -> Point {
        switch self {
        case .none: return p
        case .ccw90: return Point(x: -p.y, y: p.x)
        case .ccw180: return Point(x: -p.x, y: -p.y)
        case .ccw270: return Point(x: p.y, y: -p.x)
        }
    }

    /// The box that contains the rotated box (exact for 90° steps).
    public func apply(_ b: BBox) -> BBox {
        let a = apply(Point(x: b.minX, y: b.minY)), c = apply(Point(x: b.maxX, y: b.maxY))
        return BBox(minX: min(a.x, c.x), minY: min(a.y, c.y), maxX: max(a.x, c.x), maxY: max(a.y, c.y))
    }
}
