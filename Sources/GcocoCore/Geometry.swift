/// A point in the XY plane, in millimetres.
public struct Point: Hashable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public static let zero = Point(x: 0, y: 0)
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
    /// True for G0 rapid moves, false for cutting moves.
    public var rapid: Bool
}
