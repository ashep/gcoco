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

func near(_ a: Double, _ b: Double, _ tol: Double = 1e-3) -> Bool { abs(a - b) <= tol }
func near(_ a: BBox, _ b: BBox) -> Bool {
    near(a.minX, b.minX) && near(a.minY, b.minY) && near(a.maxX, b.maxX) && near(a.maxY, b.maxY)
}
func near(_ a: Point, _ b: Point) -> Bool { near(a.x, b.x) && near(a.y, b.y) }

// MARK: - Parser

test("Parser/SimpleMoves") {
    let p = try Parser.parse(text: "\nG21\nG90\nG0 X10 Y5\nG1 X30 Y20 F500\nG0 X0 Y0\n", name: "a")
    check(p.box == BBox(minX: 0, minY: 0, maxX: 30, maxY: 20), "got \(p.box)")
    check(p.segments.count == 3, "segments: \(p.segments.count)")
    check(p.segments[0].travel && !p.segments[1].travel, "travel flags wrong")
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
    check(p.segments.filter { !$0.travel }.count >= 36, "arc not sampled into segments")
}

test("Parser/ModalMovesAndComments") {
    let text = "(header)\n; note\nG1 X1 Y1 ; inline\nX5 F200 (move)\nY7\n"
    let p = try Parser.parse(text: text, name: "a")
    check(p.box == BBox(minX: 1, minY: 1, maxX: 5, maxY: 7), "got \(p.box)")
}

test("Parser/FeedMovesAboveStockAreTravel") {
    // Fusion for Personal Use writes travel as G1 at a safe height.
    let text = "G0 X0 Y0\nZ15\nG1 Z5 F200\nZ-1\nX10\nZ5\nY10\nZ0.2\nZ-1\nX0\nG0 Z15\nX5 Y5\n"
    let p = try Parser.parse(text: text, name: "f")
    let kinds = p.segments.map { "\($0.to.x),\($0.to.y) \($0.travel ? "travel" : "cut")" }
    check(kinds == ["10.0,0.0 cut", "10.0,10.0 travel", "0.0,10.0 cut", "5.0,5.0 travel"], "\(kinds)")
}

test("Parser/NoZMeansCut") {
    let p = try Parser.parse(text: "G1 X10 Y0\nX10 Y10\n", name: "a")
    check(p.segments.allSatisfy { !$0.travel }, "moves without a known Z must count as cuts")
}

test("Parser/ModalArcContinuation") {
    // The second half circle has no G3 word; it continues the arc mode.
    let p = try Parser.parse(text: "G0 X1 Y0\nG1 Z-1 F100\nG3 X-1 Y0 I-1 J0\nX1 Y0 I1 J0\nG1 Z5\n", name: "h")
    check(near(p.box, BBox(minX: -1, minY: -1, maxX: 1, maxY: 1)), "box \(p.box)")
    check(p.segments.dropFirst().allSatisfy { !$0.travel }, "arc counted as travel")
}

test("Parser/FullCircle") {
    let p = try Parser.parse(text: "G0 X1 Y0\nG2 X1 Y0 I-1 J0\n", name: "c")
    check(near(p.box, BBox(minX: -1, minY: -1, maxX: 1, maxY: 1)), "box \(p.box)")
}

test("Parser/RadiusArcs") {
    // The same arcs written with R and with I/J must measure and draw the same.
    let pairs = [
        ("G3 X0 Y40 R20", "G3 X0 Y40 I0 J20"),          // semicircle
        ("G2 X0 Y40 R20", "G2 X0 Y40 I0 J20"),
        ("G3 X10 Y10 R10", "G3 X10 Y10 I0 J10"),        // quarter
        ("G2 X10 Y10 R10", "G2 X10 Y10 I10 J0"),
        ("G3 X10 Y10 R-10", "G3 X10 Y10 I10 J0"),       // the longer way round
        ("G2 X10 Y10 R-10", "G2 X10 Y10 I0 J10"),
        ("G3 X0 Y40 R19.9999", "G3 X0 Y40 I0 J20"),     // radius rounded too short
        ("G3\nR10 X10 Y10", "G3\nI0 J10 X10 Y10"),      // modal, R first
    ]
    for (radius, centre) in pairs {
        let a = try Parser.parse(text: "G1 X0 Y0 Z-1\n" + radius, name: "r")
        let b = try Parser.parse(text: "G1 X0 Y0 Z-1\n" + centre, name: "ij")
        check(near(a.box, b.box), "\(radius): box \(a.box), want \(b.box)")
        check(a.segments.count == b.segments.count, "\(radius): \(a.segments.count) segments, want \(b.segments.count)")
        check(zip(a.segments, b.segments).allSatisfy { near($0.to, $1.to) }, "\(radius): other path")
    }
    let same = try Parser.parse(text: "G1 X5 Y5\nG2 X5 Y5 R10", name: "s")
    check(near(same.box, BBox(minX: 5, minY: 5, maxX: 5, maxY: 5)), "no circle: \(same.box)")
}

test("Parser/ArcExtentsAreExact") {
    // A large arc whose top falls between two samples.
    let a = 0.3, r = 500.0
    let p = try Parser.parse(text: "G0 X\(r * cos(a)) Y\(r * sin(a))\nG3 X\(-r) Y0 I\(-r * cos(a)) J\(-r * sin(a))", name: "a")
    check(near(p.box, BBox(minX: -r, minY: 0, maxX: r * cos(a), maxY: r)), "box \(p.box)")
    let circle = try Parser.parse(text: "G0 X3 Y4\nG2 I-3 J-4", name: "c")
    check(near(circle.box, BBox(minX: -5, minY: -5, maxX: 5, maxY: 5)), "circle \(circle.box)")
}

test("Combiner/RotatedRadiusArc") {
    let base = try Parser.parse(text: "G0 X5 Y0\nG1 Z-1\nG3 Y40 R20\nG2 X30 Y60 R-25", name: "r")
    for rotation in Rotation.allCases {
        let p = base.rotated(by: rotation)
        var state = Combiner.ToolState()
        let out = p.lines.compactMap { Combiner.transform($0, by: Point(x: 100, y: 100), rotation: rotation, state: &state) }
        let written = try Parser.parse(text: out.joined(separator: "\n"), name: "w")
        check(zip(written.segments, p.segments).dropFirst().allSatisfy {
            hypot($0.to.x - $1.to.x - 100, $0.to.y - $1.to.y - 100) < 0.01
        }, "\(rotation): \(out)")
    }
}

test("Parser/NoMoves") {
    do {
        _ = try Parser.parse(text: "G21\nM3\n", name: "a")
        check(false, "expected an error")
    } catch let e as ParseError {
        check(e == .noXYMoves, "wrong error \(e)")
    }
}

test("Parser/RejectsBinaryFiles") {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".3mf")
    defer { try? FileManager.default.removeItem(at: url) }
    // A zip header followed by bytes that read as axis words in Latin-1.
    try Data([0x50, 0x4B, 0x03, 0x04, 0x14, 0x00, 0x00, 0x00] + Array("\nX10 Y20\nX30 Y5\n".utf8)).write(to: url)
    do {
        _ = try Parser.parse(fileAt: url)
        check(false, "binary file was accepted")
    } catch let e as ParseError {
        check(e == .notText, "wrong error \(e)")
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

test("Packer/FillRightMakesRows") {
    // Four 40×30 pieces on a 100×100 sheet: two per row, rows stacked upwards.
    let ps = (0..<4).map { piece("p\($0)", 0, 0, 40, 30) }
    let r = Packer.pack(ps, width: 100, height: 100, spacing: 0, fill: .right)
    let corners = Set(r.batches[0].map { $0.offset })
    let want: Set = [Point(x: 0, y: 0), Point(x: 40, y: 0), Point(x: 0, y: 30), Point(x: 40, y: 30)]
    check(corners == want, "corners \(corners)")
}

test("Packer/FillUpMakesColumns") {
    // Four 40×30 pieces on a 100×100 sheet: three per column, then the next column.
    let ps = (0..<4).map { piece("p\($0)", 0, 0, 40, 30) }
    let r = Packer.pack(ps, width: 100, height: 100, spacing: 0, fill: .up)
    let corners = Set(r.batches[0].map { $0.offset })
    let want: Set = [Point(x: 0, y: 0), Point(x: 0, y: 30), Point(x: 0, y: 60), Point(x: 40, y: 0)]
    check(corners == want, "corners \(corners)")
}

test("Packer/ManyPiecesNeverConflict") {
    var rng = SystemRandomNumberGenerator()
    var pieces: [Piece] = []
    for i in 0..<60 {
        let w = Double.random(in: 5...60, using: &rng), h = Double.random(in: 5...60, using: &rng)
        let x = Double.random(in: -20...20, using: &rng), y = Double.random(in: -20...20, using: &rng)
        pieces.append(piece("p\(i)", x, y, x + w, y + h))
    }
    for fill in FillDirection.allCases {
        let r = Packer.pack(pieces, width: 200, height: 150, spacing: 3, fill: fill)
        check(r.batches.reduce(0) { $0 + $1.count } == 60, "lost pieces (\(fill))")
        for b in r.batches {
            let issues = LayoutCheck.issues(in: b, width: 200, height: 150, spacing: 3)
            check(issues.allSatisfy(\.isEmpty), "conflicts (\(fill)): \(issues)")
        }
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
    // The program never sets Z, so travel is at safe Z, before the first XY move.
    check(out.contains("G90\nG0 Z3.000\n"), "no lift to safe Z first:\n\(out)")
    check(out.hasSuffix("G0 Z3.000\nG0 X0 Y0\nM2\n"), "wrong footer:\n\(out)")
    check(!out.contains("G53"), "machine coordinates used:\n\(out)")
}

test("Combiner/ClearanceBetweenPieces") {
    // XY travel between pieces happens at the highest Z any program uses
    // (here b's Z20), never lower than safe Z, and never in machine coordinates:
    // machine Z0 is not the top on a machine without homing.
    let a = try placed("G0 X0 Y0 Z15\nG1 Z-1 F300\nG1 X10 Y10\nG0 Z15\n", "a", 0, 0)
    let b = try placed("G0 X0 Y0 Z20\nG1 Z-1 F300\nG1 X10 Y10\nG0 Z15\n", "b", 20, 0)
    let out = Combiner.render([a, b], safeZ: 3, number: 1, total: 1)
        .split(separator: "\n").map(String.init).filter { !$0.isEmpty && !$0.hasPrefix(";") }
    let want = [
        "G21", "G90", "G0 Z20.000",
        "G0 X0.000 Y0.000",
        "G0 X0.000 Y0.000 Z15.000", "G1 Z-1.000 F300.000", "G1 X10.000 Y10.000", "G0 Z15.000",
        "G0 Z20.000",
        "G0 X20.000 Y0.000",
        "G0 X20.000 Y0.000 Z20.000", "G1 Z-1.000 F300.000", "G1 X30.000 Y10.000", "G0 Z15.000",
        "G0 Z20.000", "G0 X0 Y0", "M2",
    ]
    check(out == want, "got:\n\(out.joined(separator: "\n"))")
    // A high safe Z wins over lower programs.
    check(Combiner.render([a], safeZ: 30, number: 1, total: 1).contains("G90\nG0 Z30.000\n"), "safe Z not used")
}

test("Combiner/EndCode") {
    let p = try placed("G0 X0 Y0\nG1 X10 Y10 F500\n", "a", 0, 0)
    let out = Combiner.render([p], safeZ: 3, endCode: "\nM5\r\nG53 G0 X-5 Y-5\n\n", number: 1, total: 1)
    check(out.hasSuffix("G0 Z3.000\nG0 X0 Y0\n; end G-code\nM5\nG53 G0 X-5 Y-5\nM2\n"), "end code:\n\(out)")
    check(!Combiner.render([p], safeZ: 3, endCode: " \n", number: 1, total: 1).contains("; end G-code"), "empty end code written")
}

test("Combiner/StartCode") {
    // Start code goes after G21/G90 and before the lift to the clearance height.
    let p = try placed("G0 X0 Y0\nG1 X10 Y10 F500\n", "a", 0, 0)
    let out = Combiner.render([p], safeZ: 3, startCode: "\nG53 G0 Z0\r\n\n", number: 1, total: 1)
    // It moves Z itself, so the tool is not lowered to the clearance height after it.
    check(out.contains("G21\nG90\n; start G-code\nG53 G0 Z0\n\n; === piece"), "start code:\n\(out)")
    // One that does not touch Z is followed by the lift as usual; a Z in a comment does not count.
    let spindle = Combiner.render([p], safeZ: 3, startCode: "M3 S1000 ; Z up later", number: 1, total: 1)
    check(spindle.contains("; start G-code\nM3 S1000 ; Z up later\nG0 Z3.000\n"), "lift missing:\n\(spindle)")
    check(!Combiner.render([p], safeZ: 3, startCode: " \n", number: 1, total: 1).contains("; start G-code"), "empty start code written")
}

test("Combiner/SpindleKeepsRunning") {
    // The M5 that ends a program is left out when the next piece uses the same
    // tool; the last piece's M5, and one before a different tool, stay.
    let program = { (t: Int) in "T\(t)\nS10000 M3\nG0 X0 Y0 Z15\nG1 Z-1 F300\nG1 X10 Y10\nG0 Z15\nM5\n" }
    let a = try placed(program(1), "a", 0, 0)
    let b = try placed(program(1), "b", 20, 0)
    let c = try placed(program(2), "c", 40, 0)
    let out = Combiner.render([a, b, c], safeZ: 3, number: 1, total: 1)
    let stops = out.split(separator: "\n").filter { $0 == "M5" }.count
    check(stops == 2, "expected M5 only before the tool change and at the end:\n\(out)")
    check(out.contains("; M5 left out: the spindle keeps running into the next piece\n"), "no note:\n\(out)")
    check(out.hasSuffix("G0 Z15.000\nM5\n\nG0 Z15.000\nG0 X0 Y0\nM2\n"), "last M5 missing:\n\(out)")
    // An M5 followed by M3 later in the program is not its final stop; M5 with other words is kept.
    let stop = { (text: String) in Combiner.finalSpindleStop(try Parser.parse(text: text, name: "x")) }
    let restarted = try stop("G1 X1\nM3\nM5\nM3\nG1 X1\n"), combined = try stop("G1 X1\nM3\nM5 M9\n")
    let commented = try stop("M3\nm05 (stop)\nG0 X1 Z5\n")
    check(restarted == nil, "restarted spindle")
    check(combined == nil, "M5 with other words")
    check(commented == 1, "lower case with comment")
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

// MARK: - Rotation

let sampleProgram = """
    G21
    G90
    G0 Z5
    G0 X5 Y2
    G1 Z-1 F100
    G1 X45 Y2 F800
    Y22
    X5 ; modal
    G01 Y2
    G0 X20 Y12
    G3 X30 Y12 I5 J0
    G02 X20 Y12 I-5 J0
    G0 Z5
    M30

    """


test("Rotation/FullTurnIsIdentity") {
    let p = try Parser.parse(text: sampleProgram, name: "s")
    var r = p
    for _ in 0..<4 { r = r.rotated(by: .ccw90) }
    check(r.rotation == .none && r.id == p.id, "rotation \(r.rotation)")
    check(r.box == p.box, "box \(r.box) != \(p.box)")
    let q = p.rotated(by: .ccw90)
    check(q.box == BBox(minX: -22, minY: 5, maxX: -2, maxY: 45), "90° box \(q.box)")
    check(p.rotated(by: .ccw180).rotated(by: .ccw270).rotation == .ccw90, "rotation does not add up")
}

test("Combiner/RotatedLines") {
    // (x, y) -> (-y, x), then offset (5, 0).
    let p = try Parser.parse(text: "G0 X0 Y0\nG1 X10 Y0 F300\nG1 Y5\nX0\nG0 Z5\n", name: "r").rotated(by: .ccw90)
    check(p.box == BBox(minX: -5, minY: 0, maxX: 0, maxY: 10), "box \(p.box)")
    let out = Combiner.render([Placement(piece: p, offset: Point(x: 5, y: 0))], safeZ: 3, number: 1, total: 1)
    for expected in ["G0 X5.000 Y0.000", "G1 X5.000 Y10.000 F300.000", "G1 X0.000 Y10.000", "\nX0.000 Y0.000\n", "G0 Z5.000"] {
        check(out.contains(expected), "missing \(expected.debugDescription):\n\(out)")
    }
    var state = Combiner.ToolState(position: Point(x: 10, y: 0))
    let arc = Combiner.transform("G3 X0 Y10 I-10 J0", by: .zero, rotation: .ccw90, state: &state)
    check(arc == "G3 X-10.000 Y0.000 I0.000 J-10.000", "arc: \(arc ?? "nil")")
}

test("Piece/RotationKeepsSourceSegments") {
    // Turning keeps the toolpath as read (the app rotates it when drawing);
    // `segments` applies the rotation.
    let base = try Parser.parse(text: sampleProgram, name: "s")
    let turned = base.rotated(by: .ccw90).rotated(by: .ccw180)
    check(turned.rotation == .ccw270, "rotation \(turned.rotation)")
    check(turned.sourceSegments.map(\.to) == base.sourceSegments.map(\.to), "source segments changed")
    check(turned.segments.map(\.to) == base.segments.map { Rotation.ccw270.apply($0.to) }, "segments not rotated")
}

test("Combiner/RotatedOutputMatchesPreview") {
    // Whatever the rotation, the toolpath written to the file must be exactly the
    // one the app previews and the packer measured.
    let base = try Parser.parse(text: sampleProgram, name: "s")
    for rotation in Rotation.allCases {
        let p = base.rotated(by: rotation)
        let offset = Point(x: 20 - p.box.minX, y: 30 - p.box.minY)
        let out = Combiner.render([Placement(piece: p, offset: offset)], safeZ: 3, number: 1, total: 1)
        let lines = Lexer.lines(of: out)
        let start = lines.firstIndex { $0.hasPrefix("; === piece") }! + 2
        let end = lines.lastIndex(of: "")!
        let written = try Parser.parse(text: lines[start..<end].joined(separator: "\n"), name: "w")

        // Both toolpaths start with a move from their own origin; compare from the first target on.
        let got = written.segments.dropFirst(), want = p.segments.dropFirst()
        let ends = got.flatMap { [$0.from, $0.to] }
        let box = BBox(minX: ends.map(\.x).min()!, minY: ends.map(\.y).min()!,
                       maxX: ends.map(\.x).max()!, maxY: ends.map(\.y).max()!)
        check(near(box, p.box.offset(by: offset)), "\(rotation): box \(box) != \(p.box.offset(by: offset))")
        check(got.count == want.count, "\(rotation): \(got.count) segments, want \(want.count)")
        for (w, e) in zip(got, want) where !(near(w.from, e.from + offset) && near(w.to, e.to + offset)) {
            check(false, "\(rotation): segment \(w) != \(e) + offset")
            break
        }
    }
}

test("Combiner/UnrotatedUnchanged") {
    let p = try Parser.parse(text: sampleProgram, name: "s")
    for line in p.lines {
        var state = Combiner.ToolState()
        check(Combiner.transform(line, by: Point(x: 3, y: 4)) ==
              Combiner.transform(line, by: Point(x: 3, y: 4), rotation: .none, state: &state), "differs: \(line)")
    }
}

test("Packer/RotatesWhenNeeded") {
    let long = piece("long", 0, 0, 100, 20)
    check(Packer.pack([long], width: 30, height: 120, spacing: 1).unplaced.count == 1, "fits without rotation?")
    let r = Packer.pack([long], width: 30, height: 120, spacing: 1, rotate: true)
    check(r.unplaced.isEmpty && r.batches.count == 1, "not placed: \(r.unplaced.map(\.name))")
    let placed = r.batches[0][0]
    check(placed.piece.rotation == .ccw90, "rotation \(placed.piece.rotation)")
    check(LayoutCheck.issues(in: r.batches[0], width: 30, height: 120, spacing: 1) == [[]], "conflicts")
}

test("Packer/RotationNeverConflicts") {
    var rng = SystemRandomNumberGenerator()
    var pieces: [Piece] = []
    for i in 0..<80 {
        let w = Double.random(in: 5...120, using: &rng), h = Double.random(in: 5...30, using: &rng)
        pieces.append(piece("p\(i)", 0, 0, w, h))
    }
    let plain = Packer.pack(pieces, width: 200, height: 150, spacing: 3)
    let turned = Packer.pack(pieces, width: 200, height: 150, spacing: 3, rotate: true)
    check(turned.batches.reduce(0) { $0 + $1.count } == 80, "lost pieces")
    for b in turned.batches {
        check(LayoutCheck.issues(in: b, width: 200, height: 150, spacing: 3).allSatisfy(\.isEmpty), "conflicts")
    }
    print("       sheets without rotation: \(plain.batches.count), with: \(turned.batches.count)")
}

test("Packer/SquareNotRotated") {
    let r = Packer.pack([piece("sq", 0, 0, 10, 10)], width: 100, height: 100, spacing: 0, rotate: true)
    check(r.batches[0][0].piece.rotation == .none, "square piece was rotated")
}

// MARK: - Rapid travel

/// Lines of the piece section of a rendered batch.
func pieceLines(_ out: String) -> [String] {
    let lines = Lexer.lines(of: out)
    let start = lines.firstIndex { $0.hasPrefix("; === piece") }! + 2
    return Array(lines[start..<lines.lastIndex(of: "")!])
}

let fusionTravel = """
    G0 X10 Y10
    Z15
    G1 Z15 F200
    Z5
    Z0.2
    Z-1.05
    G3 X9 Y10 I-0.5 J0
    X10 Y10 I0.5 J0
    G1 Z5
    Y50
    Z0.2
    Z-1.05
    X20
    G1 Z15
    X0 Y0
    Z2

    """

test("Rapid/HighFeedTravelBecomesG0") {
    let p = Placement(piece: try Parser.parse(text: fusionTravel, name: "f"), offset: .zero)
    let out = pieceLines(Combiner.render([p], safeZ: 3, rapidAbove: 5, number: 1, total: 1))
    let want = [
        "G0 X10.000 Y10.000",
        "Z15.000",
        "G0 Z15.000 F200.000", // 15 -> 15: rapid; F still sets the feed rate
        "Z5.000",              // 15 -> 5: rapid, machine already in G0
        "G1 Z0.200",           // 5 -> 0.2 ends below 5 mm: back to G1
        "Z-1.050",
        "G3 X9.000 Y10.000 I-0.500 J0.000",
        "X10.000 Y10.000 I0.500 J0.000",
        "G1 Z5.000",           // retract out of the material stays at feed
        "G0 Y50.000",          // travel at Z5
        "G1 Z0.200",
        "Z-1.050",
        "X20.000",
        "G1 Z5.000",           // -1.05 -> 15 is split: feed out of the stock...
        "G0 Z15.000",          // ...then rapid up
        "X0.000 Y0.000",       // travel at Z15, machine already in G0
        "Z5.000",              // 15 -> 2 is split: rapid down to 5 mm...
        "G1 Z2.000",           // ...then feed
    ]
    check(out == want, "got:\n\(out.joined(separator: "\n"))")
}

test("Rapid/OffKeepsLines") {
    let p = Placement(piece: try Parser.parse(text: fusionTravel, name: "f"), offset: .zero)
    check(Combiner.render([p], safeZ: 3, number: 1, total: 1, date: .distantPast) ==
          Combiner.render([p], safeZ: 3, rapidAbove: nil, number: 1, total: 1, date: .distantPast), "differs")
    check(!pieceLines(Combiner.render([p], safeZ: 3, number: 1, total: 1)).contains("G0 Y50.000"), "converted while off")
}

test("Rapid/CutPathUnchanged") {
    // Rewriting travel must not change a single cutting move, for every rotation.
    let base = try Parser.parse(text: sampleProgram + fusionTravel, name: "s")
    for rotation in Rotation.allCases {
        let p = Placement(piece: base.rotated(by: rotation), offset: Point(x: 7, y: 9))
        let slow = try Parser.parse(text: pieceLines(Combiner.render([p], safeZ: 3, number: 1, total: 1)).joined(separator: "\n"), name: "a")
        let fast = try Parser.parse(text: pieceLines(Combiner.render([p], safeZ: 3, rapidAbove: 5, number: 1, total: 1)).joined(separator: "\n"), name: "b")
        let cuts = { (q: Piece) in q.segments.filter { !$0.travel }.map { [$0.from.x, $0.from.y, $0.to.x, $0.to.y] } }
        check(cuts(slow) == cuts(fast), "\(rotation): cutting moves differ")
        check(slow.box == fast.box, "\(rotation): box differs")
    }
}

// MARK: - SavedLayout

test("SavedLayout/RoundTrip") {
    // Save, encode, decode and restore: same ids, names, lines, rotation,
    // geometry and positions, and nothing for pieces that no longer exist.
    let a = try Parser.parse(text: sampleProgram, name: "a.nc").rotated(by: .ccw90)
    let b = try Parser.parse(text: "G0 X0 Y0\nG1 Z-1\nG1 X30 Y10\n", name: "b.nc")
    let ghost = UUID()
    let layout = SavedLayout(pieces: [a, b],
                             sheets: [[(id: a.id, offset: Point(x: 12.5, y: 7)), (id: ghost, offset: .zero)],
                                      [(id: b.id, offset: Point(x: 1, y: 2))]],
                             currentSheet: 1)
    let decoded = try JSONDecoder().decode(SavedLayout.self, from: JSONEncoder().encode(layout))
    check(decoded == layout, "JSON round trip changed the layout")
    let (pieces, sheets) = try decoded.restore()
    check(pieces.map(\.id) == [a.id, b.id], "ids \(pieces.map(\.id))")
    check(pieces.map(\.name) == ["a.nc", "b.nc"], "names \(pieces.map(\.name))")
    check(pieces.map(\.topZ) == [a.topZ, b.topZ] && b.topZ == -1, "clearance heights \(pieces.map(\.topZ))")
    check(pieces[0].lines == a.lines && pieces[1].lines == b.lines, "lines changed")
    check(pieces[0].rotation == .ccw90 && pieces[1].rotation == .none, "rotation \(pieces.map(\.rotation))")
    check(near(pieces[0].box, a.box), "box \(pieces[0].box) vs \(a.box)")
    check(pieces[0].segments.count == a.segments.count, "segments \(pieces[0].segments.count) vs \(a.segments.count)")
    check(sheets.map { $0.map(\.id) } == [[a.id], [b.id]], "sheets \(sheets.map { $0.map(\.id) })")
    check(sheets[0][0].offset == Point(x: 12.5, y: 7), "offset \(sheets[0][0].offset)")
}

test("SavedLayout/DisabledPieces") {
    // Disabled pieces survive a round trip; a layout without the key (saved by
    // an older version) restores with every piece enabled, and none are written
    // when nothing is disabled.
    let a = try Parser.parse(text: sampleProgram, name: "a.nc")
    let b = try Parser.parse(text: "G0 X0 Y0\nG1 Z-1\nG1 X30 Y10\n", name: "b.nc")
    let sheets = [[(id: a.id, offset: Point.zero), (id: b.id, offset: Point(x: 50, y: 0))]]
    let layout = SavedLayout(pieces: [a, b], sheets: sheets, currentSheet: 0, disabled: [b.id])
    let decoded = try JSONDecoder().decode(SavedLayout.self, from: JSONEncoder().encode(layout))
    check(decoded.disabledIDs == [b.id], "disabled \(decoded.disabledIDs)")

    let plain = SavedLayout(pieces: [a, b], sheets: sheets, currentSheet: 0)
    let json = String(decoding: try JSONEncoder().encode(plain), as: UTF8.self)
    check(!json.contains("disabled"), "nothing disabled, yet written: \(json)")
    let old = try JSONDecoder().decode(SavedLayout.self, from: Data(json.utf8))
    check(old.disabledIDs.isEmpty, "old layout has disabled pieces")
}

test("SavedLayout/NewerVersionRefused") {
    var layout = SavedLayout(pieces: [], sheets: [], currentSheet: 0)
    layout.version = SavedLayout.currentVersion + 1
    do {
        _ = try layout.restore()
        check(false, "expected an error")
    } catch let e as SavedLayout.LoadError {
        check(e == .unsupportedVersion(SavedLayout.currentVersion + 1), "wrong error \(e)")
    }
}

test("SavedLayout/ProjectSettings") {
    // Name and stock survive a round trip; the layout file of a version before
    // projects, which has neither, still opens.
    let settings = SavedLayout.Settings(width: 280, height: 200, spacing: 2.5, fill: .up, rotate: false)
    let layout = SavedLayout(pieces: [], sheets: [], currentSheet: 0, name: "Box", settings: settings)
    let decoded = try JSONDecoder().decode(SavedLayout.self, from: JSONEncoder().encode(layout))
    check(decoded.name == "Box" && decoded.settings == settings, "got \(decoded)")
    let old = try JSONDecoder().decode(SavedLayout.self, from: Data(#"{"version":1,"pieces":[],"sheets":[],"currentSheet":0}"#.utf8))
    check(old.name == nil && old.settings == nil, "old layout: \(old)")
}

// MARK: - ProjectStore

func withTemporaryFolder(_ body: (URL) throws -> Void) throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gcoco-selftest-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    try body(dir)
}

func saveEmptyProject(_ store: ProjectStore, _ id: UUID) throws {
    try SavedLayout(pieces: [], sheets: [], currentSheet: 0, name: store.name(of: id)).write(to: store.url(for: id))
}

test("ProjectStore/ListsMostRecentFirst") {
    try withTemporaryFolder { dir in
        var store = ProjectStore(directory: dir)
        check(store.isNew && store.projects.isEmpty, "a missing folder should be new and empty")
        let a = store.add(name: "A", at: Date(timeIntervalSince1970: 1))
        let b = store.add(name: "B", at: Date(timeIntervalSince1970: 2))
        for id in [a, b] { try saveEmptyProject(store, id) }
        store.markOpened(a, at: Date(timeIntervalSince1970: 3))
        store.rename(b, to: "Box")
        try store.writeIndex()
        let again = ProjectStore(directory: dir)
        check(!again.isNew && again.projects == store.projects, "read back \(again.projects)")
        check(again.projects.map(\.name) == ["A", "Box"], "order \(again.projects.map(\.name))")
    }
}

test("ProjectStore/UniqueNames") {
    var store = ProjectStore(directory: URL(fileURLWithPath: "/nonexistent"))
    let a = store.add(name: " Box ")
    let b = store.add(name: "box")
    check(store.name(of: a) == "Box" && store.name(of: b) == "box 2", "names \(store.projects.map(\.name))")
    check(store.uniqueName("BOX") == "BOX 3" && store.uniqueName("  ") == "Untitled", "unique names")
    store.rename(a, to: "Box") // its own name is not taken
    check(store.name(of: a) == "Box", "renamed to \(store.name(of: a) ?? "-")")
}

test("ProjectStore/IndexFollowsFiles") {
    // A lost or damaged index hides no project, a vanished file leaves no
    // entry, and other files are not listed.
    try withTemporaryFolder { dir in
        var store = ProjectStore(directory: dir)
        let a = store.add(name: "A"), b = store.add(name: "B")
        for id in [a, b] { try saveEmptyProject(store, id) }
        try store.writeIndex()
        try FileManager.default.removeItem(at: store.url(for: b))
        check(ProjectStore(directory: dir).projects.map(\.id) == [a], "a vanished file is still listed")
        try Data("junk".utf8).write(to: dir.appendingPathComponent("index.json"))
        try Data("junk".utf8).write(to: dir.appendingPathComponent("\(UUID().uuidString).json"))
        let rebuilt = ProjectStore(directory: dir)
        check(rebuilt.projects.map(\.id) == [a] && rebuilt.name(of: a) == "A", "rebuilt \(rebuilt.projects)")
    }
}

test("ProjectStore/DeleteKeepsProjectIfTrashFails") {
    try withTemporaryFolder { dir in
        var store = ProjectStore(directory: dir)
        let a = store.add(name: "A")
        try saveEmptyProject(store, a)
        struct NoTrash: Error {}
        do {
            try store.delete(a) { _ in throw NoTrash() }
            check(false, "expected an error")
        } catch is NoTrash {}
        check(store.projects.map(\.id) == [a], "project lost")
        var trashed: URL?
        try store.delete(a) { trashed = $0 }
        check(trashed == store.url(for: a) && store.projects.isEmpty, "not deleted")
    }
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

// MARK: - CNCjs

/// Answers requests in place of a CNCjs server and records them.
final class FakeCNCjs: URLProtocol {
    nonisolated(unsafe) static var handler: (URLRequest) -> (Int, String) = { _ in (404, "") }
    nonisolated(unsafe) static var requests: [URLRequest] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var r = request
        // URLSession hands the body over as a stream.
        if r.httpBody == nil, let stream = r.httpBodyStream {
            stream.open()
            var data = Data()
            var buf = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&buf, maxLength: buf.count)
                if n <= 0 { break }
                data.append(buf, count: n)
            }
            stream.close()
            r.httpBody = data
        }
        Self.requests.append(r)
        let (status, body) = Self.handler(r)
        let response = HTTPURLResponse(url: r.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}

    static func client(_ handler: @escaping (URLRequest) -> (Int, String)) throws -> CNCjsClient {
        self.handler = handler
        requests = []
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FakeCNCjs.self]
        return try CNCjsClient(address: "cnc.local", session: URLSession(configuration: config))
    }
}

/// Runs async code from the synchronous test runner.
@discardableResult
func wait<T>(_ body: @escaping @Sendable () async throws -> T) throws -> T {
    let done = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var result: Result<T, Error>?
    Task {
        do { result = .success(try await body()) } catch { result = .failure(error) }
        done.signal()
    }
    done.wait()
    return try result!.get()
}

func json(_ r: URLRequest) -> [String: String] {
    (try? JSONSerialization.jsonObject(with: r.httpBody ?? Data()) as? [String: String]) ?? [:]
}

test("CNCjs/Address") {
    let cases: [(String, String?)] = [
        ("192.168.1.10", "http://192.168.1.10:8000"),
        (" cnc.local:8080 ", "http://cnc.local:8080"),
        ("https://cnc.example.com", "https://cnc.example.com"),
        ("http://pi:8000/cncjs/", "http://pi:8000/cncjs/"),
        ("", nil),
        ("ftp://cnc", nil),
    ]
    for (input, expected) in cases {
        check(CNCjsClient.baseURL(from: input)?.absoluteString == expected,
              "\(input) → \(String(describing: CNCjsClient.baseURL(from: input)))")
    }
}

test("CNCjs/UploadSignsInThenLoads") {
    let client = try FakeCNCjs.client { r in
        switch r.url!.path {
        case "/api/signin": return (200, #"{"enabled":false,"token":"T0K","name":""}"#)
        case "/api/controllers": return (200, #"[{"port":"/dev/ttyUSB0","workflow":{"state":"idle"}}]"#)
        case "/api/gcode": return (200, #"{"name":"combined_1.gcode"}"#)
        default: return (404, "")
        }
    }
    try wait { try await client.upload(gcode: "G0 X1\n", name: "combined_1.gcode", port: "/dev/ttyUSB0", user: "", password: "") }
    let reqs = FakeCNCjs.requests
    check(reqs.map { $0.url!.path } == ["/api/signin", "/api/controllers", "/api/gcode"], "urls \(reqs.map(\.url))")
    check(reqs.map(\.httpMethod) == ["POST", "GET", "POST"], "methods")
    check(reqs[0].value(forHTTPHeaderField: "Authorization") == nil, "signin sent a token")
    check(reqs[1].value(forHTTPHeaderField: "Authorization") == "Bearer T0K", "token not sent")
    check(reqs[2].value(forHTTPHeaderField: "Authorization") == "Bearer T0K", "token not sent")
    check(json(reqs[2]) == ["port": "/dev/ttyUSB0", "name": "combined_1.gcode", "gcode": "G0 X1\n"], "body \(json(reqs[1]))")
}

test("CNCjs/EmptyPortUsesOnlyMachine") {
    func run(_ controllers: String) throws -> Result<String, CNCjsError> {
        let client = try FakeCNCjs.client { r in
            switch r.url!.path {
            case "/api/signin": return (200, #"{"token":"t"}"#)
            case "/api/controllers": return (200, controllers)
            default: return (200, "{}")
            }
        }
        do {
            return .success(try wait { try await client.upload(gcode: "G0", name: "a", port: "", user: "", password: "") })
        } catch let e as CNCjsError { return .failure(e) }
    }
    let one = try run(#"[{"port":"/dev/ttyUSB0","workflow":{"state":"idle"}}]"#)
    check(one == .success("/dev/ttyUSB0"), "\(one)")
    check(FakeCNCjs.requests.last.map(json) == ["port": "/dev/ttyUSB0", "name": "a", "gcode": "G0"], "loaded into the wrong port")
    let none = try run("[]")
    check(none == .failure(.noMachineConnected), "\(none)")
    let two = try run(#"[{"port":"/dev/ttyUSB0"},{"port":"/dev/ttyACM0"}]"#)
    check(two == .failure(.severalMachines(open: ["/dev/ttyUSB0", "/dev/ttyACM0"])), "\(two)")
    check(!FakeCNCjs.requests.contains { $0.url!.path == "/api/gcode" }, "loaded with several machines")
}

test("CNCjs/Controllers") {
    let client = try FakeCNCjs.client { _ in
        (200, #"[{"port":"/dev/ttyUSB0","baudrate":115200,"ready":true,"controller":{"type":"Grbl","settings":{},"state":{}},"workflow":{"state":"running"}},{"ready":false}]"#)
    }
    let list = try wait { try await client.controllers(token: "t") }
    check(list == [CNCjsController(port: "/dev/ttyUSB0", type: "Grbl", workflow: "running")], "\(list)")
    check(list.first?.isBusy == true, "running is busy")
    check(CNCjsController(port: "a", workflow: "idle").isBusy == false, "idle is not busy")
    check(FakeCNCjs.requests.first?.httpMethod == "GET", "method")
}

test("CNCjs/Errors") {
    func failure(_ handler: @escaping (URLRequest) -> (Int, String)) throws -> CNCjsError? {
        let client = try FakeCNCjs.client(handler)
        do {
            try wait { try await client.upload(gcode: "G0", name: "a", port: "/dev/ttyACM0", user: "u", password: "p") }
            return nil
        } catch let e as CNCjsError { return e }
    }
    let denied = try failure { _ in (401, #"{"msg":"Authentication failed"}"#) }
    check(denied == .authenticationFailed, "401: \(String(describing: denied))")
    let forbidden = try failure { _ in (403, "Forbidden Access") }
    check(forbidden == .forbidden, "403: \(String(describing: forbidden))")
    let notOpen = try failure { r in
        switch r.url!.path {
        case "/api/signin": return (200, #"{"token":"t"}"#)
        case "/api/gcode": return (400, #"{"msg":"Controller not found"}"#)
        default: return (200, #"[{"port":"/dev/ttyUSB0","controller":{"type":"Grbl"}}]"#)
        }
    }
    check(notOpen == .portNotOpen(port: "/dev/ttyACM0", open: ["/dev/ttyUSB0"]), "\(String(describing: notOpen))")
    for (state, paused) in [("running", false), ("paused", true)] {
        let busy = try failure { r in
            switch r.url!.path {
            case "/api/signin": return (200, #"{"token":"t"}"#)
            case "/api/controllers": return (200, #"[{"port":"/dev/ttyACM0","workflow":{"state":"\#(state)"}}]"#)
            default: return (200, "{}")
            }
        }
        check(busy == .jobInProgress(port: "/dev/ttyACM0", paused: paused), "\(state): \(String(describing: busy))")
        check(!FakeCNCjs.requests.contains { $0.url!.path == "/api/gcode" }, "\(state): program sent anyway")
    }
    let server = try failure { r in
        switch r.url!.path {
        case "/api/signin": return (200, #"{"token":"t"}"#)
        case "/api/controllers": return (200, #"[{"port":"/dev/ttyACM0","workflow":{"state":"idle"}}]"#)
        default: return (500, #"{"msg":"Failed to load G-code: boom"}"#)
        }
    }
    check(server == .server(status: 500, message: "Failed to load G-code: boom"), "\(String(describing: server))")
    let client = try CNCjsClient(address: "127.0.0.1:1")
    do {
        _ = try wait { try await client.signIn(user: "", password: "") }
        check(false, "expected unreachable")
    } catch let e as CNCjsError {
        if case .unreachable(let r) = e { check(r.contains("Nothing answers at 127.0.0.1:1"), r) } else { check(false, "\(e)") }
    }
    let lan = try CNCjsClient(address: "opiz.local")
    let offline = lan.reason(for: URLError(.notConnectedToInternet))
    check(offline.contains("opiz.local:8000") && offline.contains("Local Network") && !offline.contains("Internet"), offline)
    check(lan.reason(for: URLError(.cannotFindHost)).contains("no computer named opiz.local"), "cannotFindHost")
}

print(failures == 0 ? "\nPASS (\(ran) tests)" : "\nFAILED: \(failures) failure(s) in \(ran) tests")
exit(failures == 0 ? 0 : 1)
