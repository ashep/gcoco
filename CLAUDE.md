# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project

gcoco combines multiple per-part G-code files (mm, absolute coordinates, Grbl/LinuxCNC flavour) into one or more output files, nesting the parts inside a machine working area. It is a Swift package with a macOS SwiftUI app and a command-line tool sharing one core library. See README.md for user-facing behaviour.

gcoco started as a Go CLI; it was ported to Swift with byte-identical output and the Go code removed. The Go version is in git history (last at commit `7a0afa9`) if a reference is needed.

## Toolchain constraint

The development Mac has only the Xcode Command Line Tools (Intel, no room for Xcode). Consequences:
- No `xcodebuild`, no `.xcodeproj`; everything builds with SwiftPM.
- XCTest and Swift Testing are unavailable, so `swift test` does not work. Tests are a plain executable target, `gcoco-selftest`, with its own `test`/`check` helpers.
- The `.app` bundle is assembled by hand in `scripts/build-app.sh` (Info.plist, ad-hoc `codesign`), host architecture only.

## Commands

```bash
swift build                                  # debug build of everything
swift run gcoco-selftest                     # all tests
swift run gcoco-selftest Packer/             # tests whose name contains the filter
swift run gcoco --width 400 --height 300 --output-dir ./tmp a.nc b.nc   # CLI (tmp/ is gitignored)
swift run GcocoApp                           # run the app without bundling
./scripts/build-app.sh                       # release build → build/gcoco.app
```

To check that a core change does not alter output, run the CLI before and after on the same files and diff the `combined_N.gcode` files, ignoring the `; generated:` line.

## Architecture

`Sources/GcocoCore` holds all G-code logic; `gcoco` (CLI) and `GcocoApp` are thin front ends.

- **Lexer** — line splitting and tokenising shared by parser and combiner, so both recognise lines identically: comments, modal moves (lines starting with an axis letter like `X10 F200`), `G0`/`G00` aliases. Note `"\r\n"` is one `Character` in Swift.
- **Parser** — one pass over a file producing a `Piece`: source lines, XY bounding box, and toolpath `segments` for previews. Tracks G90/G91; G2/G3 arcs are sampled at 36 points from I/J centre offsets. The bbox drives packing and output; segments are preview-only.
- **Packer** — MAXRECTS, best short side fit, largest area first, no rotation. `place(_:into:)` adds pieces into free space of existing batches without moving what is there (the app uses this when files are added); `pack` is `place` into nothing. Pieces that fit no empty sheet come back in `unplaced`. `offset = freeRect.origin − box.min`, so a placed piece's coordinates are `own + offset`.
- **Combiner** — renders a batch from `Piece.lines` (files are not re-read): header (G21, G90, safe Z), per piece a rapid to its bbox corner then every line with X/Y offset and numbers reformatted to `%.3f`, footer (`G0 X0 Y0`, `M2`). Lines whose first word is in `skipCommands` are dropped. I/J are deliberately not shifted.
- **LayoutCheck** — flags pieces outside the work area or closer than `spacing` to another; used by the app for red highlighting and the export warning. Packer output must never trip it (selftest checks this).

The combiner offsets coordinates as if absolute and strips G91, so relative-mode input is measured correctly by the parser but not translated correctly in output.

### App (`Sources/GcocoApp`)

- `Project` (`@Observable`, owned by `AppDelegate` so Dock-icon drops work) is the single source of truth: `pieces` by id, `sheets: [[SheetItem]]` holding only id + offset, current sheet, selection, and machine settings persisted in `UserDefaults`. Every piece is on exactly one sheet; empty sheets are removed.
- `SheetCanvas` draws with SwiftUI `Canvas` through a `Viewport` that maps millimetres (Y up) to view points (Y down). Toolpaths are cached per piece as `Path`s in piece coordinates and transformed per frame. Drag and arrow-key moves write the offset straight into `Project`.
- Dialogs use `NSOpenPanel`/`NSAlert` directly rather than SwiftUI file importers.
