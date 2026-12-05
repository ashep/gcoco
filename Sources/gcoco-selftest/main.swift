// Test runner for GcocoCore. XCTest and Swift Testing need a full Xcode
// install, so these are plain checks: `swift run gcoco-selftest [filter]`.
import Foundation
@testable import GcocoCore

var failures = 0
var ran = 0
var currentTest = ""
let filter = CommandLine.arguments.dropFirst().first

func check(_ condition: @autoclosure () -> Bool, _ message: @autoclosure () -> String,
           file: StaticString = #fileID, line: UInt = #line) {
    if !condition() {
        failures += 1
        print("  FAIL \(currentTest) (\(file):\(line)): \(message())")
    }
}

func test(_ name: String, _ body: () throws -> Void) {
    if let filter, !name.contains(filter) { return }
    currentTest = name
    ran += 1
    let before = failures
    do { try body() } catch {
        failures += 1
        print("  FAIL \(name): unexpected error: \(error)")
    }
    print(failures == before ? "ok   \(name)" : "FAIL \(name)")
}

func piece(_ name: String, _ minX: Double, _ minY: Double, _ maxX: Double, _ maxY: Double) -> Piece {
    Piece(name: name, lines: [], box: BBox(minX: minX, minY: minY, maxX: maxX, maxY: maxY), segments: [])
}

// MARK: - Parser

test("Parser/SimpleMoves") {
    let p = try Parser.parse(text: "\nG21\nG90\nG0 X10 Y5\nG1 X30 Y20 F500\nG0 X0 Y0\n", name: "a")
    check(p.box == BBox(minX: 0, minY: 0, maxX: 30, maxY: 20), "got \(p.box)")
    check(p.segments.count == 3, "segments: \(p.segments.count)")
    check(p.segments[0].rapid && !p.segments[1].rapid, "rapid flags wrong")
}

test("Parser/RelativeMode") {
    let p = try Parser.parse(text: "G90\nG0 X10 Y10\nG91\nG1 X5 Y5\nG1 X-3 Y2\n", name: "a")
    // positions visited: (10,10), (15,15), (12,17)
    check(p.box == BBox(minX: 10, minY: 10, maxX: 15, maxY: 17), "got \(p.box)")
}

test("Parser/IgnoresZAndOtherCodes") {
    let p = try Parser.parse(text: "G90\nG0 X5 Y5 Z-1\nM3 S1000\nG1 X10 Y10 Z-2 F300\nM5\nM2\n", name: "a")
    check(p.box == BBox(minX: 5, minY: 5, maxX: 10, maxY: 10), "got \(p.box)")
}

test("Parser/Arc") {
    // Counter-clockwise quarter circle from (10,0) to (0,10) around (0,0).
    let p = try Parser.parse(text: "G90\nG0 X10 Y0\nG3 X0 Y10 I-10 J0\n", name: "a")
    check(p.box.maxX >= 9.9 && p.box.maxY >= 9.9, "arc bounding box too small: \(p.box)")
    check(p.box.minX >= -0.1 && p.box.minY >= -0.1, "arc bounding box too large: \(p.box)")
    check(p.segments.filter { !$0.rapid }.count >= 36, "arc not sampled into segments")
}

test("Parser/ModalMovesAndComments") {
    let text = "(header)\n; note\nG1 X1 Y1 ; inline\nX5 F200 (move)\nY7\n"
    let p = try Parser.parse(text: text, name: "a")
    check(p.box == BBox(minX: 1, minY: 1, maxX: 5, maxY: 7), "got \(p.box)")
}

test("Parser/NoMoves") {
    do {
        _ = try Parser.parse(text: "G21\nM3\n", name: "a")
        check(false, "expected an error")
    } catch let e as ParseError {
        check(e == .noXYMoves, "wrong error \(e)")
    }
}

test("Parser/Files") {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let f = dir.appendingPathComponent("a.gcode")
    try "G90\r\nG0 X20 Y15\r\nG1 X40 Y30\r\n".write(to: f, atomically: true, encoding: .utf8)
    let p = try Parser.parse(fileAt: f)
    check(p.name == "a.gcode", "name \(p.name)")
    check(p.box == BBox(minX: 20, minY: 15, maxX: 40, maxY: 30), "got \(p.box)")
    check(p.lines == ["G90", "G0 X20 Y15", "G1 X40 Y30"], "CRLF not stripped: \(p.lines)")
}

// MARK: - Packer

test("Packer/SinglePiece") {
    let r = Packer.pack([piece("a", 0, 0, 50, 30)], width: 100, height: 100, spacing: 0)
    check(r.batches.count == 1 && r.batches[0].count == 1, "batches \(r.batches.map(\.count))")
    check(r.batches[0][0].offset == .zero, "offset \(r.batches[0][0].offset)")
}

test("Packer/TwoPiecesSideBySide") {
    let r = Packer.pack([piece("a", 0, 0, 40, 30), piece("b", 0, 0, 40, 30)], width: 100, height: 50, spacing: 0)
    check(r.batches.map(\.count) == [2], "batches \(r.batches.map(\.count))")
}

test("Packer/OverflowCreatesBatch") {
    let r = Packer.pack([piece("a", 0, 0, 60, 60), piece("b", 0, 0, 60, 60)], width: 70, height: 70, spacing: 0)
    check(r.batches.count == 2, "batches \(r.batches.count)")
}

test("Packer/SpacingApplied") {
    // 50 + 5 + 50 = 105 <= 110
    let r = Packer.pack([piece("a", 0, 0, 50, 50), piece("b", 0, 0, 50, 50)], width: 110, height: 60, spacing: 5)
    check(r.batches.count == 1, "batches \(r.batches.count)")
    let issues = LayoutCheck.issues(in: r.batches[0], width: 110, height: 60, spacing: 5)
    check(issues.allSatisfy(\.isEmpty), "packer produced a conflicting layout: \(issues)")
}

test("Packer/NonZeroMinPlacedAtCorner") {
    let r = Packer.pack([piece("a", 0.5, 0.5, 10.5, 10.5)], width: 100, height: 100, spacing: 0)
    check(r.batches[0][0].offset == Point(x: -0.5, y: -0.5), "offset \(r.batches[0][0].offset)")
}

test("Packer/OversizedPieceIsUnplaced") {
    // A piece that fits no batch must be reported, not retried forever.
    let r = Packer.pack([piece("big", 0, 0, 200, 10), piece("ok", 0, 0, 10, 10)], width: 100, height: 100, spacing: 0)
    check(r.unplaced.map(\.name) == ["big"], "unplaced \(r.unplaced.map(\.name))")
    check(r.batches.map(\.count) == [1], "batches \(r.batches.map(\.count))")
}

test("Packer/PlaceKeepsExistingPieces") {
    let existing: [Batch] = [[Placement(piece: piece("a", 0, 0, 50, 50), offset: Point(x: 0, y: 0))]]
    let r = Packer.place([piece("b", 0, 0, 40, 40)], into: existing, width: 100, height: 100, spacing: 2)
    check(r.batches.count == 1 && r.batches[0].count == 2, "batches \(r.batches.map(\.count))")
    check(r.batches[0][0].offset == .zero, "existing piece moved")
    let issues = LayoutCheck.issues(in: r.batches[0], width: 100, height: 100, spacing: 2)
    check(issues.allSatisfy(\.isEmpty), "new piece conflicts: \(issues) at \(r.batches[0][1].offset)")
}

test("Packer/ManyPiecesNeverConflict") {
    var rng = SystemRandomNumberGenerator()
    var pieces: [Piece] = []
    for i in 0..<60 {
        let w = Double.random(in: 5...60, using: &rng), h = Double.random(in: 5...60, using: &rng)
        let x = Double.random(in: -20...20, using: &rng), y = Double.random(in: -20...20, using: &rng)
        pieces.append(piece("p\(i)", x, y, x + w, y + h))
    }
    let r = Packer.pack(pieces, width: 200, height: 150, spacing: 3)
    check(r.batches.reduce(0) { $0 + $1.count } == 60, "lost pieces")
    for b in r.batches {
        let issues = LayoutCheck.issues(in: b, width: 200, height: 150, spacing: 3)
        check(issues.allSatisfy(\.isEmpty), "conflicts: \(issues)")
    }
}

// MARK: - Combiner

func placed(_ text: String, _ name: String, _ ox: Double, _ oy: Double) throws -> Placement {
    Placement(piece: try Parser.parse(text: text, name: name), offset: Point(x: ox, y: oy))
}

test("Combiner/NonZeroMinXY") {
    let p = try placed("G21\nG90\nG0 X0.5 Y0.5\nG1 X10.5 Y10.5 F300\nM2\n", "b.gcode", -0.5, -0.5)
    let out = Combiner.render([p], safeZ: 3, number: 1, total: 1)
    check(out.contains("G0 X0.000 Y0.000"), "rapid should go to (0,0):\n\(out)")
    check(out.contains("G1 X10.000 Y10.000"), "G1 not offset:\n\(out)")
    check(!out.contains("X-") && !out.contains("Y-"), "negative coordinates:\n\(out)")
}

test("Combiner/SinglePiece") {
    let p = try placed("G21\nG90\nG0 X0 Y0\nG1 X10 Y10 F500\nM2\n", "a.gcode", 5, 8)
    let out = Combiner.render([p], safeZ: 3, number: 1, total: 1)
    check(out.contains("G0 X5.000 Y8.000"), "origin move not offset:\n\(out)")
    check(out.contains("G1 X15.000 Y18.000 F500.000"), "G1 not offset:\n\(out)")
    check(out.components(separatedBy: "M2").count - 1 == 1, "M2 should appear once:\n\(out)")
    check(out.contains("G0 Z3.000"), "no safe-Z lift:\n\(out)")
    check(out.hasSuffix("G0 Z3.000\nG0 X0 Y0\nM2\n"), "wrong footer:\n\(out)")
}

test("Combiner/TransformLine") {
    let o = Point(x: 10, y: 20)
    check(Combiner.transform("g1 x1 y2 z-1 ; cut", by: o) == "G1 X11.000 Y22.000 Z-1.000 ; cut", "explicit move")
    check(Combiner.transform("X1 F200", by: o) == "X11.000 F200.000", "modal move")
    check(Combiner.transform("G2 X1 Y1 I5 J0", by: o) == "G2 X11.000 Y21.000 I5.000 J0.000", "arc: I/J not shifted")
    check(Combiner.transform("  M3 S1000", by: o) == "  M3 S1000", "non-move line changed")
    check(Combiner.transform("(comment X1)", by: o) == "(comment X1)", "comment changed")
    check(Combiner.transform("G21", by: o) == nil && Combiner.transform("m30", by: o) == nil, "preamble not stripped")
    check(Combiner.transform("", by: o) == "", "empty line")
}

test("Combiner/WriteFiles") {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let a = try placed("G0 X0 Y0\nG1 X1 Y1\n", "a", 0, 0)
    let urls = try Combiner.write([[a], [a]], safeZ: 5, to: dir)
    check(urls.map(\.lastPathComponent) == ["combined_1.gcode", "combined_2.gcode"], "names \(urls)")
    let second = try String(contentsOf: urls[1], encoding: .utf8)
    check(second.hasPrefix("; gcoco combined file 2 of 2\n"), "header:\n\(second)")
}

// MARK: - LayoutCheck

test("LayoutCheck/Issues") {
    let a = Placement(piece: piece("a", 0, 0, 10, 10), offset: Point(x: 0, y: 0))
    let b = Placement(piece: piece("b", 0, 0, 10, 10), offset: Point(x: 11, y: 0))
    let c = Placement(piece: piece("c", 0, 0, 10, 10), offset: Point(x: 95, y: 50))
    let issues = LayoutCheck.issues(in: [a, b, c], width: 100, height: 100, spacing: 2)
    check(issues[0] == .tooClose && issues[1] == .tooClose, "gap 1 < spacing 2 not flagged: \(issues)")
    check(issues[2] == .outOfBounds, "out of bounds not flagged: \(issues)")
    let ok = LayoutCheck.issues(in: [a, b], width: 100, height: 100, spacing: 1)
    check(ok.allSatisfy(\.isEmpty), "gap equal to spacing flagged: \(ok)")
}

print(failures == 0 ? "\nPASS (\(ran) tests)" : "\nFAILED: \(failures) failure(s) in \(ran) tests")
exit(failures == 0 ? 0 : 1)
