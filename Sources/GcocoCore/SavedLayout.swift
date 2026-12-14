import Foundation

/// A project as stored on disk: every piece's source G-code, name and rotation,
/// where each piece sits on which sheet, and the stock it was laid out for. Geometry is not stored;
/// it is parsed again on load, so the file stays valid when the parser changes.
public struct SavedLayout: Codable, Equatable, Sendable {
    public struct SavedPiece: Codable, Equatable, Sendable {
        public var id: UUID
        public var name: String
        /// Source lines joined with "\n".
        public var text: String
        /// Counter-clockwise turn in degrees: 0, 90, 180 or 270.
        public var rotation: Int
    }

    public struct SavedItem: Codable, Equatable, Sendable {
        public var id: UUID
        public var x: Double
        public var y: Double
    }

    /// What a layout is made for; machine settings such as safe Z are not here,
    /// so an old project never brings back an outdated clearance height.
    public struct Settings: Codable, Equatable, Sendable {
        public var width: Double
        public var height: Double
        public var spacing: Double
        public var fill: FillDirection
        public var rotate: Bool

        public init(width: Double, height: Double, spacing: Double, fill: FillDirection, rotate: Bool) {
            self.width = width
            self.height = height
            self.spacing = spacing
            self.fill = fill
            self.rotate = rotate
        }
    }

    public static let currentVersion = 1

    public var version = SavedLayout.currentVersion
    /// In the order they were added (keeps colours stable).
    public var pieces: [SavedPiece]
    public var sheets: [[SavedItem]]
    public var currentSheet: Int
    /// Pieces left out of exported files; absent in layouts saved before it existed.
    public var disabled: [UUID]?
    /// The project's name and stock; absent in the single layout kept by versions before projects.
    public var name: String?
    public var settings: Settings?

    /// Ids of the pieces left out of exported files.
    public var disabledIDs: Set<UUID> { Set(disabled ?? []) }

    public init(pieces: [Piece], sheets: [[(id: UUID, offset: Point)]], currentSheet: Int,
                disabled: Set<UUID> = [], name: String? = nil, settings: Settings? = nil) {
        self.name = name
        self.settings = settings
        self.pieces = pieces.map {
            SavedPiece(id: $0.id, name: $0.name, text: $0.lines.joined(separator: "\n"), rotation: $0.rotation.degrees)
        }
        self.sheets = sheets.map { $0.map { SavedItem(id: $0.id, x: $0.offset.x, y: $0.offset.y) } }
        self.currentSheet = currentSheet
        // Sorted, so saving the same layout twice writes the same file.
        self.disabled = disabled.isEmpty ? nil : disabled.sorted { $0.uuidString < $1.uuidString }
    }

    public enum LoadError: Error, Equatable {
        case unsupportedVersion(Int)
    }

    /// Parses every piece again and turns it as it was. Pieces that no longer
    /// parse, and sheet entries without a piece, are dropped.
    public func restore() throws -> (pieces: [Piece], sheets: [[(id: UUID, offset: Point)]]) {
        guard version <= SavedLayout.currentVersion else { throw LoadError.unsupportedVersion(version) }
        var restored: [Piece] = []
        for saved in pieces {
            guard let parsed = try? Parser.parse(text: saved.text, name: saved.name) else { continue }
            let piece = Piece(id: saved.id, name: saved.name, lines: parsed.lines, box: parsed.box, segments: parsed.segments,
                              topZ: parsed.topZ)
            restored.append(piece.rotated(by: Rotation(rawValue: saved.rotation) ?? .none))
        }
        let known = Set(restored.map(\.id))
        let items = sheets
            .map { $0.filter { known.contains($0.id) }.map { (id: $0.id, offset: Point(x: $0.x, y: $0.y)) } }
            .filter { !$0.isEmpty }
        return (restored, items)
    }

    public func write(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }

    public static func read(from url: URL) throws -> SavedLayout {
        try JSONDecoder().decode(SavedLayout.self, from: Data(contentsOf: url))
    }
}
