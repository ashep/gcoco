# GcoCo — G-code Combiner

<p align="center"><img src="assets/icon.png" alt="GcoCo icon" width="128"></p>

Combines and nests multiple G-code files into a single output file, automatically arranging pieces within your
machine's working area to minimise material waste. Useful when your CAM software (Fusion 360, FreeCAD, etc.)
generates one file per part and you want to cut them all in one job.

Designed for Grbl and LinuxCNC machines. Handles standard G-code from common CAM tools.

**[Download the latest release](https://github.com/ashep/gcoco/releases/latest)**: the macOS app, Apple Silicon and Intel, macOS 14 or later. See [Installation](#installation) for the first launch.

![GcoCo with the five parts of a plywood enclosure on two sheets](assets/screenshot.png)

*Five parts of a plywood enclosure on a 280 × 200 mm work area: the cutting toolpaths of each part, the selected part
highlighted, a second sheet for what doesn't fit, and the machine settings in the sidebar.*

## How it works

Each input file is assumed to have its own origin at (0, 0, 0). gcoco:

1. Parses each file to compute its XY bounding box
2. Arranges all pieces within the specified working area using bin-packing (largest pieces first, minimising wasted
   space)
3. If pieces don't all fit, splits them across multiple output files
4. Writes combined output files with all coordinates translated to their assigned positions

Between pieces the tool lifts to a safe Z height, rapids to the next piece's position, then continues.

## macOS app

GcoCo ships as a macOS app (macOS 14 or later) as well as a command-line tool, `gcoco`:

- Drop G-code files onto the window (or the Dock icon, or use **Add Files…**). Pieces are placed into free space
  automatically and drawn with their cutting toolpaths. Travel moves are not shown: rapids, and feed moves that stay above the
  stock (Z > 0), which is how Fusion for Personal Use writes travel.
- Drag pieces with the mouse (the corner snaps to the **Snap** grid, 5 mm by default; hold ⌥ to move in 0.1 mm steps), nudge them with the arrow keys (1 mm, Shift for 10 mm), or type the X/Y of the
  selected piece's corner in the status bar.
- Turn the selected piece 90° with **⌘R** (clockwise), **⌥⌘R** or **R** (counter-clockwise), the **Rotate** toolbar
  button or the context menu. **⌘D** duplicates it, **Delete** (⌫ or ⌦) removes it.
  With **Rotate pieces when arranging** on, automatic placement also turns pieces when that fits more on a sheet.
- Pieces outside the work area or closer to each other than the spacing are marked in red.
- **Fill sheets: Right / Up** sets which way automatic placement fills a sheet: rows from the bottom left, leaving
  spare stock as a strip along the top, or columns, leaving it on the right.
- **Undo** (⌘Z) and **Redo** (⇧⌘Z) step through layout changes: adding, moving, turning, duplicating and
  removing pieces, Auto Arrange and Clear All. A drag is one step.
- **Auto Arrange** (⇧⌘R) re-packs everything; the context menu in the sidebar duplicates a piece, moves it to another
  sheet or removes it.
- **Export…** writes one `combined_N.gcode` per sheet into the folder you choose.

Work area, spacing, safe Z, snap and fill direction are set in the sidebar and remembered between launches. **Save
Layout** (⌘S) keeps the pieces and their positions until the next launch; quitting or closing the window with
unsaved changes offers to save them.

### Fast travel

Fusion for Personal Use writes travel moves as `G1` at the cutting feed rate. With **Rapid travel above Z**
(on by default, 5 mm) or `--rapid-above 5`, exported files write `G1` moves that stay at or above that height as
`G0`, and split vertical moves that cross it: rapid down to the height, then feed into the stock, and the reverse
on the way up. Cutting moves are never changed. `G0` moves at full speed in a straight line, so raise the height
if clamps stick up above the stock.

## Installation

1. Download `GcoCo-<version>.zip` from [Releases](https://github.com/ashep/gcoco/releases/latest) and unzip it. The app runs on Apple Silicon and Intel Macs, macOS 14 or later.
2. Move `GcoCo.app` to the Applications folder.
3. Open it. The app is not signed with an Apple Developer ID, so the first time macOS says it cannot verify the app. Click **Done**, then open **System Settings → Privacy & Security**, scroll down and click **Open Anyway** next to the GcoCo message. Confirm with your password. After that the app opens normally.

   Or, in the Terminal:

   ```bash
   xattr -dr com.apple.quarantine /Applications/GcoCo.app
   ```

### Building from source

Building needs only the Xcode Command Line Tools (`xcode-select --install`), not the full Xcode. The command-line
tool `gcoco` is built from source only.

```bash
git clone https://github.com/ashep/gcoco
cd gcoco
./scripts/build-app.sh                # builds build/GcoCo.app
swift build -c release --product gcoco  # builds the command-line tool
```

The icon is drawn by `scripts/make-icon.swift` into `Resources/AppIcon.icns`. The app is ad-hoc signed for the Mac it was built on. Copy `build/GcoCo.app` to `/Applications` to install it.

`./scripts/make-release.sh` builds a universal app (Apple Silicon and Intel) and zips it as `build/GcoCo-<version>.zip` for a GitHub release; the version is `VERSION` in `scripts/build-app.sh`.

## Usage

```
gcoco [flags] file1.gcode file2.gcode ...
```

### Flags

| Flag           | Default  | Description                                  |
|----------------|----------|----------------------------------------------|
| `--width`      | required | Working area width in mm                     |
| `--height`     | required | Working area height in mm                    |
| `--safe-z`     | `5`      | Z height for rapid moves between pieces (mm) |
| `--spacing`    | `1`      | Minimum gap between pieces (mm)              |
| `--output-dir` | `.`      | Directory for output files                   |
| `--rotate`     | off      | Allow turning pieces 90° to pack better      |
| `--rapid-above`| off      | Write G1 travel at or above this Z as G0 (mm) |
| `--fill`       | `right`  | Fill rows along X first (`right`) or columns along Y (`up`) |

### Example

```bash
gcoco --width 400 --height 300 --safe-z 5 --spacing 3 --output-dir ./out *.nc
```

Output:

```
Packing 4 piece(s) into 1 batch(es)...
  Batch 1: 4 piece(s)
    Front.nc  -> X=0.00  Y=0.00
    Back.nc   -> X=0.00  Y=76.80
    Left.nc   -> X=141.00 Y=0.00
    Right.nc  -> X=141.00 Y=76.80
Done. Output written to ./out/
```

Output files are named `combined_1.gcode`, `combined_2.gcode`, etc. — one per batch. A piece larger than the working
area (plus spacing) is reported as an error.

## Output file format

Each combined file:

- Sets absolute mode (`G90`) and mm units (`G21`)
- Lifts to safe Z before the first piece and between pieces
- Returns to origin (`G0 X0 Y0`) and ends with `M2` at the end

The following codes are stripped from input files and handled at the combined file level: `G21`, `G90`, `G91`, `G28`,
`M2`, `M30`.

## Limitations

Pieces are only rotated in 90° steps, and only arcs in the XY plane (`G17`) are supported. Rotation never mirrors a
piece, so climb and conventional milling stay as the CAM software generated them.

## Requirements

- Input files must use mm units (`G21`)
- Input files must use absolute coordinates (`G90`) — the tool assumes this by default, matching standard CAM output
- Compatible with Grbl and LinuxCNC flavoured G-code
