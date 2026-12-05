# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project

gcoco combines multiple per-part G-code files (mm, absolute coordinates, Grbl/LinuxCNC flavour) into one or more output files, nesting the parts inside a machine working area. It is a Swift package with a macOS SwiftUI app and a command-line tool sharing one core library. See README.md for user-facing behaviour.

gcoco started as a Go CLI; it was ported to Swift with byte-identical output and the Go code removed. The Go version is in git history (last at commit `7a0afa9`) if a reference is needed.

## Keeping docs current

Keep README.md and this file up to date: update them in the same change as the code, whenever a change affects user-facing behaviour (README) or architecture, commands, gotchas or the release process (CLAUDE.md).

## Toolchain constraint

The development Mac has only the Xcode Command Line Tools (Intel, no room for Xcode). Consequences:
- No `xcodebuild`, no `.xcodeproj`; everything builds with SwiftPM.
- XCTest and Swift Testing are unavailable, so `swift test` does not work. Tests are a plain executable target, `gcoco-selftest`, with its own `test`/`check` helpers.
- The `.app` bundle is assembled by hand in `scripts/build-app.sh` (Info.plist, ad-hoc `codesign`), host architecture only. The app is named GcoCo; the CLI, package and bundle id stay `gcoco` (the bundle id keeps saved settings).

## Commands

```bash
swift build                                  # debug build of everything
swift run gcoco-selftest                     # all tests
swift run gcoco-selftest Packer/             # tests whose name contains the filter
swift run gcoco --width 400 --height 300 --output-dir ./tmp a.nc b.nc   # CLI (tmp/ is gitignored)
swift run GcocoApp                           # run the app without bundling
./scripts/build-app.sh                       # release build → build/GcoCo.app, host arch only
./scripts/make-release.sh                    # universal (arm64 + x86_64) build → build/GcoCo-<version>.zip
swift scripts/make-icon.swift                # redraw Resources/AppIcon.icns (committed)
```

`build-app.sh` builds only the release `build/GcoCo.app`; `swift run GcocoApp` uses the separate debug build, so when the user reports a fix "didn't change anything", first check which one they launched. Quit a running app before rebuilding: `osascript -e 'quit app "GcoCo"'`.

To check that a core change does not alter output, run the CLI before and after on the same files and diff the `combined_N.gcode` files, ignoring the `; generated:` line.

## Architecture

`Sources/GcocoCore` holds all G-code logic; `gcoco` (CLI) and `GcocoApp` are thin front ends.

- **Lexer** — line splitting and tokenising shared by parser and combiner, so both recognise lines identically: comments, modal moves (lines starting with an axis letter like `X10 F200`), `G0`/`G00` aliases. Note `"\r\n"` is one `Character` in Swift.
- **Parser** — one pass over a file producing a `Piece`: source lines, XY bounding box, and toolpath `segments` for previews. Tracks G90/G91, the motion mode (lines starting with an axis word continue G0–G3, so Fusion's modal arc continuations like `X104.4 Y66.95 I0.5 J0` are arcs) and Z. G2/G3 arcs are sampled at 36 points from I/J centre offsets; equal start and end is a full circle. A segment is `travel` if it is G0 or stays above the stock (Z > 0 at both ends) — Fusion for Personal Use writes travel as G1 at safe height; with Z never set, G1 counts as a cut. The bbox drives packing and output and includes travel; `travel` only affects the preview.
- **Packer** — MAXRECTS, largest area first, bottom-left rule by `FillDirection`: `.right` scores a free position by (top edge, x, leftover short side), `.up` by (right edge, y, leftover short side), so sheets fill in rows or columns and spare stock stays in one strip. This replaced best short side fit; over random sets it uses about as many sheets (within ~1%). With `rotate: true` each piece is also tried turned 90° and the better fit wins; its current orientation wins ties. `place(_:into:)` adds pieces into free space of existing batches without moving what is there (the app uses this when files are added); `pack` is `place` into nothing. Pieces that fit no empty sheet come back in `unplaced`. `offset = freeRect.origin − box.min`, so a placed piece's coordinates are `own + offset`.
- **Rotation** — `Piece.rotation` (90° steps about the program origin). `Piece.rotated(by:)` keeps the id and rotates `box` and `segments` exactly; `lines` stay as read and are rotated only when written.
- **Combiner** — renders a batch from `Piece.lines` (files are not re-read): header (G21, G90, safe Z), per piece a rapid to its bbox corner then every line with X/Y offset and numbers reformatted to `%.3f`, footer (`G0 X0 Y0`, `M2`). Lines whose first word is in `skipCommands` are dropped. I/J are deliberately not shifted. For rotated pieces it tracks the tool position, because an X-only move can become a Y move: it writes both X and Y whenever either is given and rotates I/J (G2/G3 keep their direction). Unrotated pieces take the old per-word path, so their output is byte-identical to before rotation existed; keep it that way. The selftest `Combiner/RotatedOutputMatchesPreview` re-parses written output and compares it with the previewed toolpath for every rotation.
- **LayoutCheck** — flags pieces outside the work area or closer than `spacing` to another; used by the app for red highlighting and the export warning. Packer output must never trip it (selftest checks this).
- **Rapid travel** — optional (`rapidAbove`). `Combiner.ToolState` tracks Z, the program's motion mode and the mode the written file leaves the machine in (`outMode`). A G1 with both ends at or above the height becomes G0; a Z-only G1 crossing it is split in two at the height. Because G0 is modal, the next cutting line gets its G word back when `outMode` differs. With `rapidAbove == nil` output is byte-identical to before; `Rapid/CutPathUnchanged` checks that cutting moves never change.

The combiner offsets coordinates as if absolute and strips G91, so relative-mode input is measured correctly by the parser but not translated correctly in output.

### App (`Sources/GcocoApp`)

- `Project` (`@Observable`, owned by `AppDelegate` so Dock-icon drops work) is the single source of truth: `pieces` by id, `sheets: [[SheetItem]]` holding only id + offset, current sheet, selection, and machine settings persisted in `UserDefaults`. Every piece is on exactly one sheet; empty sheets are removed.
- `SheetCanvas` draws with SwiftUI `Canvas` through a `Viewport` that maps millimetres (Y up) to view points (Y down). Toolpaths are cached per piece as `Path`s in piece coordinates and transformed per frame. Drag and arrow-key moves write the offset straight into `Project`. Dragging snaps the piece's bbox corner to multiples of `Project.snap` (a persisted setting, default 5 mm; 0 or ⌥ held: free 0.1 mm steps) but leaves the offset untouched until the pointer moves 2 pt, so a click never shifts a packed piece.
- When the packer turns a piece, `Project.apply` stores the rotated `Piece` (and drops its cached path); sheets themselves only hold ids and offsets.
- The sidebar iterates `sheets.enumerated()` by value, not `sheets.indices`: when a sheet empties and is removed SwiftUI can still evaluate old rows, and `project.sheets[s]` there crashed.
- Keyboard shortcuts on the canvas match characters, not physical keys, so letter shortcuts must also list the Russian-layout character (R is "к").
- SwiftUI menu shortcuts (`.keyboardShortcut`) also match characters and never fire on a Cyrillic layout. The Piece menu's ⌘ shortcuts are therefore handled first by a local `NSEvent` monitor in `AppDelegate.handleShortcut`, by key code; the menu items keep their shortcuts only for display. Plain Delete/Backspace is handled there too, whenever the first responder is not a text field's editor (SwiftUI focus on the canvas proved unreliable after a number field had been edited), and never by the menu (it would fire while typing in a field). A click on the canvas calls `makeFirstResponder(nil)` to end field editing first.
- Saving: ⌘S writes `SavedLayout` (GcocoCore: each piece's source text, name, rotation, sheet offsets; geometry is re-parsed on load) to `~/Library/Application Support/GcoCo/layout.json`; `Project.init` restores it. `Project.hasUnsavedChanges` is set when `sheets` or a piece changes (not when switching sheets) and cleared by save. Quitting with unsaved changes asks Save / Cancel / Don't Save: the window's close button is re-targeted to `AppDelegate.closeClicked`, which asks while the window is still up (File ▸ Close and ⌘W press it too; ⌘W and ⌘S are also caught by key code for Cyrillic layouts); closing the main window quits via a `willClose` observer (which only quits if no window is still visible: SwiftUI also posts `willClose` for the window when files are opened into the running app, without closing it), not `applicationShouldTerminateAfterLastWindowClosed`, which also fires when the alert closes and would ask twice; `applicationShouldTerminate` asks for ⌘Q. Do not replace the window's `delegate` to intercept closing: SwiftUI then drops the window.
- Undo: `Project` keeps its own snapshot stacks (`Snapshot` = pieces, sheets, colour slots; cheap because pieces are values sharing their lines). Each public edit records `before` and calls `recordUndo`, which skips no-op steps; a canvas drag records once on drag end. Edit ▸ Undo/Redo replace the standard group and go to the field editor's own undo manager while a number field is being edited; ⌘Z/⇧⌘Z are also caught by key code. Machine settings are not undoable.
- README images live in `assets/` (`docs/` is gitignored): `assets/icon.png` is a 256 px render from `scripts/make-icon.swift`, `assets/screenshot.png` a window capture.
- GcoCo ▸ About GcoCo shows the standard About panel with credits (author, repository link): `AboutPanel`. It passes an empty `.version`, since the build number equals the version and the panel would show "1.0.0 (1.0.0)".
- The status bar has a fixed height: the X/Y fields shown for a selected piece are taller than the hint text, and a growing bar shrank the canvas.
- Dialogs use `NSOpenPanel`/`NSAlert` directly rather than SwiftUI file importers.
- Number inputs use `NumberField` (an `NSTextField` wrapper), not SwiftUI `TextField`: it selects all on the click that focuses it and refuses non-numeric typing. The window makes a field first responder *before* its `mouseDown`, so "focused by this click" is detected in `becomeFirstResponder` from `NSApp.currentEvent`; selecting asynchronously instead gets undone by the click.

## Releases

- The app is distributed as a zip on GitHub Releases, ad-hoc signed (no Developer ID, not notarized): users allow it once in Privacy & Security → Open Anyway (README "Installation"). The CLI is not released as a binary.
- arm64 is cross-compiled on this Intel Mac with `swift build --triple arm64-apple-macosx14.0` and merged with `lipo`; the arm64 slice cannot be run here. Builds with `--triple` check actor isolation more strictly than host builds (`AppDelegate` had to be `@MainActor`), so run `make-release.sh` before tagging.
- To release: bump `VERSION` in `scripts/build-app.sh`, commit, run `./scripts/make-release.sh`, then `gh release create v<version> build/GcoCo-<version>.zip` with notes. Ask the user before publishing.
- Release notes follow the rig2mac releases: a **Changes** list (or **Features** for a first release), **Install** (which zip, replace the old app, Apple Silicon and Intel, macOS 14+, settings and saved layout are kept), then the Open Anyway / `xattr -dr com.apple.quarantine /Applications/GcoCo.app` paragraph.
- Keep the bundle id `com.github.ashep.gcoco`: changing it would lose users' settings.
