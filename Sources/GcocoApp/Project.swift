import AppKit
import GcocoCore
import Observation
import SwiftUI

/// A piece's position on a sheet. The piece itself lives in `Project.pieces`.
struct SheetItem: Identifiable, Hashable {
    let id: UUID
    var offset: Point
}

extension Point {
    static func + (a: Point, b: Point) -> Point { Point(x: a.x + b.x, y: a.y + b.y) }
    static func - (a: Point, b: Point) -> Point { Point(x: a.x - b.x, y: a.y - b.y) }
}

/// Everything the window shows: loaded pieces, how they are laid out on
/// sheets (one output file each), and the machine settings.
@Observable
@MainActor
final class Project {
    private(set) var pieces: [UUID: Piece] = [:]
    private(set) var sheets: [[SheetItem]] = []
    var currentSheet = 0 {
        didSet {
            // Keep the selection on the visible sheet.
            if let s = selection, sheetIndex(of: s) != currentSheet { selection = nil }
        }
    }
    var selection: UUID?
    var isLoading = false

    var width: Double { didSet { save("width", width) } }
    var height: Double { didSet { save("height", height) } }
    var spacing: Double { didSet { save("spacing", spacing) } }
    var safeZ: Double { didSet { save("safeZ", safeZ) } }

    /// Stable colour slot per piece, in the order pieces were added.
    private(set) var colorSlots: [UUID: Int] = [:]
    @ObservationIgnored private var nextColorSlot = 0
    @ObservationIgnored private var pathCache: [UUID: Toolpath] = [:]

    init() {
        let d = UserDefaults.standard
        func load(_ key: String, _ fallback: Double) -> Double {
            d.object(forKey: key) == nil ? fallback : d.double(forKey: key)
        }
        width = load("width", 400)
        height = load("height", 300)
        spacing = load("spacing", 1)
        safeZ = load("safeZ", 5)
    }

    private func save(_ key: String, _ value: Double) {
        UserDefaults.standard.set(value, forKey: key)
    }

    // MARK: - Queries

    var isEmpty: Bool { pieces.isEmpty }

    var currentItems: [SheetItem] {
        sheets.indices.contains(currentSheet) ? sheets[currentSheet] : []
    }

    func sheetIndex(of id: UUID) -> Int? {
        sheets.firstIndex { $0.contains { $0.id == id } }
    }

    func item(_ id: UUID) -> SheetItem? {
        sheetIndex(of: id).flatMap { s in sheets[s].first { $0.id == id } }
    }

    func piece(_ id: UUID) -> Piece? { pieces[id] }

    func batch(_ sheet: Int) -> Batch {
        sheets[sheet].compactMap { item in
            pieces[item.id].map { Placement(piece: $0, offset: item.offset) }
        }
    }

    /// Layout problems per piece on a sheet.
    func issues(onSheet sheet: Int) -> [UUID: PlacementIssues] {
        guard sheets.indices.contains(sheet) else { return [:] }
        let found = LayoutCheck.issues(in: batch(sheet), width: width, height: height, spacing: spacing)
        return Dictionary(uniqueKeysWithValues: zip(sheets[sheet].map(\.id), found))
    }

    var problemCount: Int {
        sheets.indices.reduce(0) { $0 + issues(onSheet: $1).values.filter { !$0.isEmpty }.count }
    }

    func toolpath(for id: UUID) -> Toolpath? {
        if let cached = pathCache[id] { return cached }
        guard let piece = pieces[id] else { return nil }
        let t = Toolpath(piece)
        pathCache[id] = t
        return t
    }

    // MARK: - Editing

    /// Parses files off the main thread and adds them to free space on the sheets.
    func add(_ urls: [URL]) async -> [String] {
        isLoading = true
        defer { isLoading = false }
        let results = await Task.detached(priority: .userInitiated) {
            urls.map { url -> (Piece?, String?) in
                do {
                    return (try Parser.parse(fileAt: url), nil)
                } catch {
                    return (nil, "\(url.lastPathComponent): \(error)")
                }
            }
        }.value

        let added = results.compactMap(\.0)
        let errors = results.compactMap(\.1)
        insert(added)
        return errors
    }

    private func insert(_ new: [Piece]) {
        guard !new.isEmpty else { return }
        for p in new {
            pieces[p.id] = p
            colorSlots[p.id] = nextColorSlot
            nextColorSlot += 1
        }
        let existing = sheets.indices.map(batch)
        let result = Packer.place(new, into: existing, width: width, height: height, spacing: spacing)
        apply(result)
        select(new[0].id)
    }

    /// Re-packs every piece from scratch, discarding manual positions.
    func autoArrange() {
        let all = pieces.values.sorted { colorSlots[$0.id, default: 0] < colorSlots[$1.id, default: 0] }
        apply(Packer.pack(all, width: width, height: height, spacing: spacing))
        currentSheet = min(currentSheet, max(sheets.count - 1, 0))
    }

    private func apply(_ result: PackResult) {
        sheets = result.batches.map { $0.map { SheetItem(id: $0.piece.id, offset: $0.offset) } }
        // Pieces too big for the work area get a sheet of their own and stay flagged.
        for p in result.unplaced {
            sheets.append([SheetItem(id: p.id, offset: Point(x: -p.box.minX, y: -p.box.minY))])
        }
        sheets.removeAll { $0.isEmpty }
    }

    func select(_ id: UUID?) {
        selection = id
        if let id, let s = sheetIndex(of: id) { currentSheet = s }
    }

    func setOffset(_ id: UUID, _ offset: Point) {
        guard let s = sheetIndex(of: id), let i = sheets[s].firstIndex(where: { $0.id == id }) else { return }
        sheets[s][i].offset = offset
    }

    /// Moves a piece so its bounding-box corner sits at `corner` in the work area.
    func setCorner(_ id: UUID, _ corner: Point) {
        guard let p = pieces[id] else { return }
        setOffset(id, Point(x: corner.x - p.box.minX, y: corner.y - p.box.minY))
    }

    func nudge(_ id: UUID, dx: Double, dy: Double) {
        guard let item = item(id) else { return }
        setOffset(id, item.offset + Point(x: dx, y: dy))
    }

    func remove(_ id: UUID) {
        guard let s = sheetIndex(of: id) else { return }
        sheets[s].removeAll { $0.id == id }
        pieces[id] = nil
        pathCache[id] = nil
        sheets.removeAll { $0.isEmpty }
        currentSheet = min(currentSheet, max(sheets.count - 1, 0))
        if selection == id { selection = nil }
    }

    func removeAll() {
        pieces = [:]
        sheets = []
        pathCache = [:]
        selection = nil
        currentSheet = 0
    }

    func duplicate(_ id: UUID) {
        guard let p = pieces[id] else { return }
        insert([p.duplicate()])
    }

    /// Moves a piece to another sheet (`sheets.count` means a new one), into
    /// free space there if it fits.
    func move(_ id: UUID, toSheet target: Int) {
        guard let from = sheetIndex(of: id), target != from, let p = pieces[id] else { return }
        sheets[from].removeAll { $0.id == id }
        if target >= sheets.count { sheets.append([]) }
        let result = Packer.place([p], into: [batch(target)], width: width, height: height, spacing: spacing)
        let offset = result.batches.first?.first { $0.piece.id == id }?.offset
            ?? Point(x: -p.box.minX, y: -p.box.minY)
        sheets[target].append(SheetItem(id: id, offset: offset))
        sheets.removeAll { $0.isEmpty }
        select(id)
    }

    func export(to directory: URL) throws -> [URL] {
        try Combiner.write(sheets.indices.map(batch), safeZ: safeZ, to: directory)
    }

    func existingOutputs(in directory: URL) -> [String] {
        sheets.indices.map { Combiner.fileName(forBatch: $0 + 1) }.filter {
            FileManager.default.fileExists(atPath: directory.appendingPathComponent($0).path)
        }
    }
}

/// A piece's toolpath as SwiftUI paths in the piece's own millimetre coordinates.
struct Toolpath {
    let cut: Path
    let rapid: Path

    init(_ piece: Piece) {
        var cut = Path(), rapid = Path()
        for s in piece.segments {
            let from = CGPoint(x: s.from.x, y: s.from.y), to = CGPoint(x: s.to.x, y: s.to.y)
            if s.rapid {
                rapid.move(to: from)
                rapid.addLine(to: to)
            } else {
                if cut.currentPoint != from { cut.move(to: from) }
                cut.addLine(to: to)
            }
        }
        self.cut = cut
        self.rapid = rapid
    }
}

enum Palette {
    static let colors: [Color] = [
        Color(red: 0.16, green: 0.47, blue: 0.85),
        Color(red: 0.90, green: 0.49, blue: 0.13),
        Color(red: 0.20, green: 0.63, blue: 0.36),
        Color(red: 0.58, green: 0.36, blue: 0.80),
        Color(red: 0.08, green: 0.62, blue: 0.68),
        Color(red: 0.85, green: 0.33, blue: 0.55),
        Color(red: 0.55, green: 0.50, blue: 0.20),
        Color(red: 0.35, green: 0.42, blue: 0.55),
    ]

    static func color(_ slot: Int?) -> Color {
        colors[(slot ?? 0) % colors.count]
    }
}
