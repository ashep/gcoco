import AppKit
import GcocoCore
import Observation
import SwiftUI

/// A piece's position on a sheet. The piece itself lives in `Project.pieces`.
struct SheetItem: Identifiable, Hashable {
    let id: UUID
    var offset: Point
    /// Left out of exported and sent files; still shown, kept in place and packed.
    var disabled = false
}

/// Everything the window shows: loaded pieces, how they are laid out on
/// sheets (one output file each), and the machine settings.
@Observable
@MainActor
final class Project {
    private(set) var pieces: [UUID: Piece] = [:]
    private(set) var sheets: [[SheetItem]] = [] {
        didSet { if sheets != oldValue { markChanged() } }
    }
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
    /// Whether exported files turn slow travel (G1 at or above `rapidHeight`) into G0.
    var rapidTravel: Bool { didSet { UserDefaults.standard.set(rapidTravel, forKey: "rapidTravel") } }
    var rapidHeight: Double { didSet { save("rapidHeight", rapidHeight) } }
    /// Grid that a dragged piece's corner snaps to, in mm; 0 turns snapping off.
    var snap: Double { didSet { save("snap", snap) } }
    static let snapChoices: [Double] = [0, 0.1, 0.5, 1, 2, 5, 10]
    /// Which way automatic placement fills a sheet first.
    var fillDirection: FillDirection { didSet { UserDefaults.standard.set(fillDirection.rawValue, forKey: "fillDirection") } }
    /// Whether automatic placement may turn pieces 90°.
    var allowRotation: Bool { didSet { UserDefaults.standard.set(allowRotation, forKey: "allowRotation") } }

    /// Stable colour slot per piece, in the order pieces were added.
    private(set) var colorSlots: [UUID: Int] = [:]
    @ObservationIgnored private var nextColorSlot = 0
    @ObservationIgnored private var pathCache: [UUID: Toolpath] = [:]
    @ObservationIgnored private var pathsBuilding: Set<UUID> = []
    /// Counts toolpaths built in the background, so the canvas redraws when one is ready.
    private(set) var builtPaths = 0

    init() {
        let d = UserDefaults.standard
        func load(_ key: String, _ fallback: Double) -> Double {
            d.object(forKey: key) == nil ? fallback : d.double(forKey: key)
        }
        width = load("width", 400)
        height = load("height", 300)
        spacing = load("spacing", 1)
        safeZ = load("safeZ", 5)
        allowRotation = d.object(forKey: "allowRotation") == nil ? true : d.bool(forKey: "allowRotation")
        rapidTravel = d.object(forKey: "rapidTravel") == nil ? true : d.bool(forKey: "rapidTravel")
        rapidHeight = load("rapidHeight", 5)
        snap = load("snap", 5)
        fillDirection = d.string(forKey: "fillDirection").flatMap(FillDirection.init(rawValue:)) ?? .right
        restore()
    }

    // MARK: - Saving between launches

    /// Where ⌘S keeps the layout: ~/Library/Application Support/GcoCo/layout.json.
    static let layoutURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("GcoCo", isDirectory: true)
        .appendingPathComponent("layout.json")

    /// Whether the layout changed since it was last saved with ⌘S (or restored).
    private(set) var hasUnsavedChanges = false
    @ObservationIgnored private var restoring = false

    private func markChanged() {
        if !restoring { hasUnsavedChanges = true }
    }

    /// Writes the layout (⌘S); it is restored at the next launch.
    func save() throws {
        let ordered = pieces.values.sorted { colorSlots[$0.id, default: 0] < colorSlots[$1.id, default: 0] }
        let layout = SavedLayout(pieces: ordered,
                                 sheets: sheets.map { $0.map { (id: $0.id, offset: $0.offset) } },
                                 currentSheet: currentSheet,
                                 disabled: Set(sheets.joined().filter(\.disabled).map(\.id)))
        try layout.write(to: Self.layoutURL)
        hasUnsavedChanges = false
    }

    private func restore() {
        guard FileManager.default.fileExists(atPath: Self.layoutURL.path) else { return }
        restoring = true
        defer { restoring = false }
        do {
            let saved = try SavedLayout.read(from: Self.layoutURL)
            let (restored, items) = try saved.restore()
            for p in restored {
                pieces[p.id] = p
                colorSlots[p.id] = nextColorSlot
                nextColorSlot += 1
            }
            let disabled = saved.disabledIDs
            sheets = items.map { $0.map { SheetItem(id: $0.id, offset: $0.offset, disabled: disabled.contains($0.id)) } }
            // Pieces the file listed but placed on no sheet still need one.
            let placed = Set(sheets.joined().map(\.id))
            for p in restored where !placed.contains(p.id) {
                sheets.append([SheetItem(id: p.id, offset: Point(x: -p.box.minX, y: -p.box.minY))])
            }
            currentSheet = min(max(saved.currentSheet, 0), max(sheets.count - 1, 0))
        } catch {
            NSLog("GcoCo: could not restore the saved layout: \(error)")
        }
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

    /// Every piece on a sheet, disabled ones included: what packing sees.
    func batch(_ sheet: Int) -> Batch {
        placements(sheets[sheet])
    }

    /// The pieces of a sheet that are cut: what is exported and checked.
    func enabledBatch(_ sheet: Int) -> Batch {
        placements(sheets[sheet].filter { !$0.disabled })
    }

    private func placements(_ items: [SheetItem]) -> Batch {
        items.compactMap { item in
            pieces[item.id].map { Placement(piece: $0, offset: item.offset) }
        }
    }

    func isDisabled(_ id: UUID) -> Bool { item(id)?.disabled ?? false }

    var disabledCount: Int { sheets.joined().filter(\.disabled).count }

    /// Whether a sheet has anything to cut.
    func hasEnabledPieces(onSheet sheet: Int) -> Bool {
        sheets.indices.contains(sheet) && sheets[sheet].contains { !$0.disabled }
    }

    /// Layout problems per piece on a sheet. Disabled pieces are not cut, so
    /// they are not checked, and pieces near them are not flagged.
    func issues(onSheet sheet: Int) -> [UUID: PlacementIssues] {
        guard sheets.indices.contains(sheet) else { return [:] }
        let enabled = sheets[sheet].filter { !$0.disabled }
        let found = LayoutCheck.issues(in: enabledBatch(sheet), width: width, height: height, spacing: spacing)
        return Dictionary(uniqueKeysWithValues: zip(enabled.map(\.id), found))
    }

    var problemCount: Int {
        sheets.indices.reduce(0) { $0 + problemCount(onSheet: $1) }
    }

    func problemCount(onSheet sheet: Int) -> Int {
        issues(onSheet: sheet).values.filter { !$0.isEmpty }.count
    }

    /// The piece's toolpath for drawing, or nil while it is being built off the
    /// main thread (files with many curves take a while); `builtPaths` changes
    /// when it is ready. Rotation is not built in: the canvas applies it.
    func toolpath(for id: UUID) -> Toolpath? {
        _ = builtPaths
        if let cached = pathCache[id] { return cached }
        guard let piece = pieces[id], !pathsBuilding.contains(id) else { return nil }
        pathsBuilding.insert(id)
        Task {
            let path = await Task.detached(priority: .userInitiated) { Toolpath(piece) }.value
            pathsBuilding.remove(id)
            pathCache[id] = path
            builtPaths += 1
        }
        return nil
    }

    // MARK: - Undo

    /// The undoable part of the state: which pieces exist (with their rotation)
    /// and where they sit. Pieces are values sharing their source lines, so a
    /// snapshot is cheap.
    struct Snapshot: Equatable {
        var pieces: [UUID: Piece]
        var sheets: [[SheetItem]]
        var colorSlots: [UUID: Int]

        static func == (a: Snapshot, b: Snapshot) -> Bool {
            a.sheets == b.sheets && a.colorSlots == b.colorSlots &&
                a.pieces.mapValues(\.rotation) == b.pieces.mapValues(\.rotation)
        }
    }

    private(set) var undoStack: [Snapshot] = []
    private(set) var redoStack: [Snapshot] = []
    private static let undoLimit = 200

    func snapshot() -> Snapshot {
        Snapshot(pieces: pieces, sheets: sheets, colorSlots: colorSlots)
    }

    /// Makes the change since `before` one undo step; nothing if nothing changed
    /// (e.g. a click on a piece without dragging it).
    func recordUndo(_ before: Snapshot) {
        guard before != snapshot() else { return }
        undoStack.append(before)
        if undoStack.count > Self.undoLimit { undoStack.removeFirst() }
        redoStack = []
    }

    func undo() {
        guard let s = undoStack.popLast() else { return }
        redoStack.append(snapshot())
        revert(to: s)
    }

    func redo() {
        guard let s = redoStack.popLast() else { return }
        undoStack.append(snapshot())
        revert(to: s)
    }

    private func revert(to s: Snapshot) {
        pieces = s.pieces
        colorSlots = s.colorSlots
        pathCache = pathCache.filter { s.pieces[$0.key] != nil }
        sheets = s.sheets
        if let id = selection, sheetIndex(of: id) == nil { selection = nil }
        currentSheet = min(currentSheet, max(sheets.count - 1, 0))
        if let id = selection, let sheet = sheetIndex(of: id) { currentSheet = sheet }
    }

    // MARK: - Editing

    /// Parses files off the main thread and adds them to free space on the sheets.
    func add(_ urls: [URL]) async -> [String] {
        isLoading = true
        defer { isLoading = false }
        let results = await Task.detached(priority: .userInitiated) { Self.parse(urls) }.value

        let added = results.compactMap(\.0)
        let errors = results.compactMap(\.1)
        let before = snapshot()
        insert(added)
        recordUndo(before)
        return errors
    }

    /// Parses files in parallel; results keep the order of `urls`.
    nonisolated private static func parse(_ urls: [URL]) -> [(Piece?, String?)] {
        final class Results: @unchecked Sendable {
            var items: [(Piece?, String?)]
            let lock = NSLock()
            init(_ n: Int) { items = Array(repeating: (nil, nil), count: n) }
        }
        let results = Results(urls.count)
        DispatchQueue.concurrentPerform(iterations: urls.count) { i in
            let result: (Piece?, String?)
            do {
                result = (try Parser.parse(fileAt: urls[i]), nil)
            } catch {
                result = (nil, "\(urls[i].lastPathComponent): \(error)")
            }
            results.lock.withLock { results.items[i] = result }
        }
        return results.items
    }

    private func insert(_ new: [Piece]) {
        guard !new.isEmpty else { return }
        for p in new {
            pieces[p.id] = p
            colorSlots[p.id] = nextColorSlot
            nextColorSlot += 1
        }
        let existing = sheets.indices.map(batch)
        let result = Packer.place(new, into: existing, width: width, height: height,
                                  spacing: spacing, rotate: allowRotation, fill: fillDirection)
        apply(result)
        select(new[0].id)
    }

    /// Re-packs every piece from scratch, discarding manual positions.
    func autoArrange() {
        let before = snapshot(); defer { recordUndo(before) }
        let all = pieces.values.sorted { colorSlots[$0.id, default: 0] < colorSlots[$1.id, default: 0] }
        apply(Packer.pack(all, width: width, height: height, spacing: spacing, rotate: allowRotation, fill: fillDirection))
        currentSheet = min(currentSheet, max(sheets.count - 1, 0))
    }

    private func apply(_ result: PackResult) {
        let disabled = Set(sheets.joined().filter(\.disabled).map(\.id))
        for placement in result.batches.joined() { store(placement.piece) }
        sheets = result.batches.map {
            $0.map { SheetItem(id: $0.piece.id, offset: $0.offset, disabled: disabled.contains($0.piece.id)) }
        }
        // Pieces too big for the work area get a sheet of their own and stay flagged.
        for p in result.unplaced {
            sheets.append([SheetItem(id: p.id, offset: Point(x: -p.box.minX, y: -p.box.minY),
                                     disabled: disabled.contains(p.id))])
        }
        sheets.removeAll { $0.isEmpty }
    }

    func select(_ id: UUID?) {
        selection = id
        if let id, let s = sheetIndex(of: id) { currentSheet = s }
    }

    /// Leaves a piece out of exported and sent files, or puts it back.
    func setDisabled(_ id: UUID, _ disabled: Bool) {
        let before = snapshot(); defer { recordUndo(before) }
        guard let s = sheetIndex(of: id), let i = sheets[s].firstIndex(where: { $0.id == id }) else { return }
        sheets[s][i].disabled = disabled
    }

    func toggleDisabled(_ id: UUID) {
        setDisabled(id, !isDisabled(id))
    }

    func setOffset(_ id: UUID, _ offset: Point) {
        guard let s = sheetIndex(of: id), let i = sheets[s].firstIndex(where: { $0.id == id }) else { return }
        sheets[s][i].offset = offset
    }

    /// Moves a piece so its bounding-box corner sits at `corner` in the work area.
    /// Replaces a piece with an updated version of itself (e.g. rotated).
    private func store(_ piece: Piece) {
        pieces[piece.id] = piece
        markChanged()
    }

    /// Turns a piece 90° about the centre of its bounding box.
    func rotate(_ id: UUID, clockwise: Bool = false) {
        let before = snapshot(); defer { recordUndo(before) }
        guard let p = pieces[id], let item = item(id) else { return }
        let turned = p.rotated(by: clockwise ? .ccw270 : .ccw90)
        let old = p.box.offset(by: item.offset), new = turned.box
        // Keep the centre where it was.
        store(turned)
        setOffset(id, Point(x: (old.minX + old.maxX - new.minX - new.maxX) / 2,
                            y: (old.minY + old.maxY - new.minY - new.maxY) / 2))
    }

    func setCorner(_ id: UUID, _ corner: Point) {
        let before = snapshot(); defer { recordUndo(before) }
        guard let p = pieces[id] else { return }
        setOffset(id, Point(x: corner.x - p.box.minX, y: corner.y - p.box.minY))
    }

    func nudge(_ id: UUID, dx: Double, dy: Double) {
        let before = snapshot(); defer { recordUndo(before) }
        guard let item = item(id) else { return }
        setOffset(id, item.offset + Point(x: dx, y: dy))
    }

    func remove(_ id: UUID) {
        let before = snapshot(); defer { recordUndo(before) }
        guard let s = sheetIndex(of: id) else { return }
        sheets[s].removeAll { $0.id == id }
        pieces[id] = nil
        pathCache[id] = nil
        sheets.removeAll { $0.isEmpty }
        currentSheet = min(currentSheet, max(sheets.count - 1, 0))
        if selection == id { selection = nil }
    }

    func removeAll() {
        let before = snapshot(); defer { recordUndo(before) }
        pieces = [:]
        sheets = []
        pathCache = [:]
        selection = nil
        currentSheet = 0
    }

    func duplicate(_ id: UUID) {
        let before = snapshot(); defer { recordUndo(before) }
        guard let p = pieces[id] else { return }
        insert([p.duplicate()])
    }

    /// Moves a piece to another sheet (`sheets.count` means a new one), into
    /// free space there if it fits.
    func move(_ id: UUID, toSheet target: Int) {
        let before = snapshot(); defer { recordUndo(before) }
        guard let from = sheetIndex(of: id), target != from, let p = pieces[id] else { return }
        let disabled = isDisabled(id)
        sheets[from].removeAll { $0.id == id }
        if target >= sheets.count { sheets.append([]) }
        let result = Packer.place([p], into: [batch(target)], width: width, height: height,
                                  spacing: spacing, rotate: allowRotation, fill: fillDirection)
        let offset: Point
        if let placed = result.batches.first?.first(where: { $0.piece.id == id }) {
            store(placed.piece)
            offset = placed.offset
        } else {
            offset = Point(x: -p.box.minX, y: -p.box.minY)
        }
        sheets[target].append(SheetItem(id: id, offset: offset, disabled: disabled))
        sheets.removeAll { $0.isEmpty }
        select(id)
    }

    /// Sheets with something to cut; sheets whose pieces are all disabled get no file.
    var exportedSheets: [Int] { sheets.indices.filter(hasEnabledPieces(onSheet:)) }

    /// Writes `combined_N.gcode` for every sheet with enabled pieces, N being the
    /// sheet's number, so files keep matching the sheets on screen.
    func export(to directory: URL) throws -> [URL] {
        try exportedSheets.map { s in
            let url = directory.appendingPathComponent(Combiner.fileName(forBatch: s + 1))
            try render(sheet: s).write(to: url, atomically: true, encoding: .utf8)
            return url
        }
    }

    /// The combined program for one sheet, as `export` writes it: its enabled pieces only.
    func render(sheet: Int) -> String {
        Combiner.render(enabledBatch(sheet), safeZ: safeZ, rapidAbove: rapidTravel ? rapidHeight : nil,
                        startCode: Self.startCode, endCode: Self.endCode, number: sheet + 1, total: sheets.count)
    }

    /// UserDefaults key of the G-code added at the end of every combined file
    /// (Settings ▸ G-code); read when a file is written.
    static let startCodeKey = "startGCode"
    static var startCode: String { UserDefaults.standard.string(forKey: startCodeKey) ?? "" }
    static let endCodeKey = "endGCode"
    static var endCode: String { UserDefaults.standard.string(forKey: endCodeKey) ?? "" }

    func existingOutputs(in directory: URL) -> [String] {
        exportedSheets.map { Combiner.fileName(forBatch: $0 + 1) }.filter {
            FileManager.default.fileExists(atPath: directory.appendingPathComponent($0).path)
        }
    }
}

/// A piece's cutting moves as a SwiftUI path in the piece's own millimetre
/// coordinates. Rapid (travel) moves are left out of the preview.
struct Toolpath: Sendable {
    /// The cutting moves in the program's own coordinates, before rotation.
    let cut: Path

    /// Points closer than this (mm) to the last drawn point are left out: far
    /// below a screen pixel, and files with many tiny arcs (each sampled at 36
    /// points) shrink several times.
    static let tolerance = 0.05

    init(_ piece: Piece) {
        var cut = Path()
        let tol2 = Self.tolerance * Self.tolerance
        var last = CGPoint.zero
        /// A skipped point, drawn when the path breaks or ends so corners are not cut short.
        var pending: CGPoint?
        var started = false
        for s in piece.sourceSegments where !s.travel {
            let from = CGPoint(x: s.from.x, y: s.from.y), to = CGPoint(x: s.to.x, y: s.to.y)
            if !started || from != (pending ?? last) {
                if let p = pending { cut.addLine(to: p) }
                pending = nil
                cut.move(to: from)
                last = from
                started = true
            }
            let dx = to.x - last.x, dy = to.y - last.y
            if dx * dx + dy * dy < tol2 {
                pending = to
            } else {
                cut.addLine(to: to)
                last = to
                pending = nil
            }
        }
        if let p = pending { cut.addLine(to: p) }
        self.cut = cut
    }
}

extension Rotation {
    /// The same rotation as a transform, for drawing.
    var transform: CGAffineTransform {
        switch self {
        case .none: return .identity
        case .ccw90: return CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 0, ty: 0)
        case .ccw180: return CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: 0, ty: 0)
        case .ccw270: return CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 0)
        }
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
