import Foundation
import GcocoCore

let usage = """
    Usage: gcoco [flags] file1.gcode file2.gcode ...

      --width N        Working area width in mm (required)
      --height N       Working area height in mm (required)
      --safe-z N       Lowest Z for travel between pieces (default 15); higher if
                       a program goes higher
      --spacing N      Minimum spacing between pieces in mm (default 1)
      --output-dir D   Directory for output files (default .)
      --rotate         Allow turning pieces 90° when that packs better
      --fill D         Fill the working area "right" (rows along X, default)
                       or "up" (columns along Y) first
      --rapid-above N  Write G1 moves at or above Z=N as G0 (speeds up CAM
                       output with slowed-down travel, e.g. Fusion for Personal Use)
      --start-gcode F  Add the G-code in file F to the start of every output
                       file, before the first move (e.g. G53 G0 Z0)
      --end-gcode F    Add the G-code in file F to the end of every output file,
                       before the final M2
    """

func fail(_ message: String, showUsage: Bool = false) -> Never {
    FileHandle.standardError.write(Data("error: \(message)\n".utf8))
    if showUsage { FileHandle.standardError.write(Data((usage + "\n").utf8)) }
    exit(1)
}

// Flags accept "-name value", "--name value" and "--name=value"; flag parsing
// stops at the first non-flag argument or "--".
var numbers: [String: Double] = ["width": 0, "height": 0, "safe-z": 15, "spacing": 1]
var outDir = "."
var startCodeFile: String?
var endCodeFile: String?
var rotate = false
var rapidAbove: Double?
var fill = FillDirection.right
var files: [String] = []

var args = Array(CommandLine.arguments.dropFirst())[...]
while let arg = args.first, arg.hasPrefix("-"), arg != "-" {
    args = args.dropFirst()
    if arg == "--" { break }
    if arg == "-h" || arg == "--help" || arg == "-help" {
        print(usage)
        exit(0)
    }
    var name = String(arg.drop(while: { $0 == "-" }))
    var value: String?
    if let eq = name.firstIndex(of: "=") {
        value = String(name[name.index(after: eq)...])
        name = String(name[..<eq])
    }
    if name == "rotate" {
        switch value {
        case nil, "true", "1": rotate = true
        case "false", "0": rotate = false
        default: fail("invalid value \"\(value!)\" for flag -rotate", showUsage: true)
        }
        continue
    }
    guard ["output-dir", "rapid-above", "fill", "start-gcode", "end-gcode"].contains(name) || numbers[name] != nil else { fail("unknown flag: -\(name)", showUsage: true) }
    if value == nil {
        guard let next = args.first else { fail("flag needs an argument: -\(name)", showUsage: true) }
        value = next
        args = args.dropFirst()
    }
    if name == "output-dir" {
        outDir = value!
    } else if name == "start-gcode" {
        startCodeFile = value!
    } else if name == "end-gcode" {
        endCodeFile = value!
    } else if name == "fill" {
        guard let d = FillDirection(rawValue: value!) else { fail("invalid value \"\(value!)\" for flag -fill (right or up)", showUsage: true) }
        fill = d
    } else if name == "rapid-above" {
        guard let v = Double(value!) else { fail("invalid value \"\(value!)\" for flag -rapid-above", showUsage: true) }
        rapidAbove = v
    } else {
        guard let v = Double(value!) else { fail("invalid value \"\(value!)\" for flag -\(name)", showUsage: true) }
        numbers[name] = v
    }
}
files = Array(args)

let width = numbers["width"]!, height = numbers["height"]!
let safeZ = numbers["safe-z"]!, spacing = numbers["spacing"]!

if width <= 0 || height <= 0 {
    fail("--width and --height are required and must be > 0", showUsage: true)
}
if files.isEmpty {
    fail("at least one G-code file is required", showUsage: true)
}

func readCode(_ path: String?) -> String {
    guard let path else { return "" }
    do {
        return try String(contentsOfFile: path, encoding: .utf8)
    } catch {
        fail("read \(path): \(error.localizedDescription)")
    }
}
let startCode = readCode(startCodeFile)
let endCode = readCode(endCodeFile)

var pieces: [Piece] = []
for file in files {
    do {
        var piece = try Parser.parse(fileAt: URL(fileURLWithPath: file))
        piece.name = file
        pieces.append(piece)
    } catch {
        fail("parse \(file): \(error)")
    }
}

let result = Packer.pack(pieces, width: width, height: height, spacing: spacing, rotate: rotate, fill: fill)
if !result.unplaced.isEmpty {
    let names = result.unplaced.map { "\($0.name) (\(String(format: "%.2f × %.2f", $0.box.width, $0.box.height)) mm)" }
    fail("piece(s) larger than the working area: \(names.joined(separator: ", "))")
}

print("Packing \(pieces.count) piece(s) into \(result.batches.count) batch(es)...")
for (i, batch) in result.batches.enumerated() {
    print("  Batch \(i + 1): \(batch.count) piece(s)")
    for p in batch {
        let turn = p.piece.rotation == .none ? "" : " rotated \(p.piece.rotation.degrees)°"
        print("    \(p.piece.name) -> X=\(String(format: "%.2f", p.offset.x)) Y=\(String(format: "%.2f", p.offset.y))\(turn)")
    }
}

// Output files name each piece by its base name.
let batches = result.batches.map { batch in
    batch.map { p -> Placement in
        var p = p
        p.piece.name = URL(fileURLWithPath: p.piece.name).lastPathComponent
        return p
    }
}
do {
    try Combiner.write(batches, safeZ: safeZ, rapidAbove: rapidAbove, startCode: startCode, endCode: endCode, to: URL(fileURLWithPath: outDir))
} catch {
    fail("write: \(error.localizedDescription)")
}
print("Done. Output written to \(outDir)/")
