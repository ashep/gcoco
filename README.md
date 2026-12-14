# GcoCo — G-code Combiner

<p align="center"><img src="assets/icon.png" alt="GcoCo icon" width="128"></p>

Combines and nests multiple G-code files into a single output file, automatically arranging pieces within your
machine's working area to minimise material waste. Useful when your CAM software (Fusion 360, FreeCAD, etc.)
generates one file per part and you want to cut them all in one job.

Designed for Grbl and LinuxCNC machines. Handles standard G-code from common CAM tools.

**[Download the latest release](https://github.com/ashep/gcoco/releases/latest)**: the macOS app, Apple Silicon and Intel, macOS 14 or later. See [Installation](#installation) for the first launch.

![GcoCo with the twelve parts of two plywood enclosures nested on two sheets](assets/screenshot.png)

*The parts of two plywood enclosures on a 280 × 200 mm work area: the cutting toolpaths of each part, the selected
part highlighted, a second sheet for what doesn't fit, the project menu at the top, and the machine settings in the
sidebar.*

## How it works

Each input file is assumed to have its own origin at (0, 0, 0). gcoco:

1. Parses each file to compute its XY bounding box
2. Arranges all pieces within the specified working area using bin-packing (largest pieces first, minimising wasted
   space)
3. If pieces don't all fit, splits them across multiple output files
4. Writes combined output files with all coordinates translated to their assigned positions

The tool moves across the work area only at the clearance height: the safe Z height, or the highest Z any of the
sheet's programs goes to if that is higher (the clearance height set in the CAM, such as Z15 from Fusion). It goes
there at the start of the file, between pieces and before returning to X0 Y0 at the end, then each piece's own
program takes it down. All heights are in work coordinates: machine coordinates (`G53`) are not used, since machine
Z0 is the top of travel only on a homed machine.

The spindle keeps running from one piece to the next. CAM programs usually stop it at their end (`M5`) and the
next one starts it again with no pause to spin up before cutting, so the `M5` that ends a piece is left out (a
comment marks where) when the next piece uses the same tool (`T` number). The last piece's `M5` stays, and so
does one before a different tool, so the spindle is stopped for a manual tool change.

## macOS app

GcoCo ships as a macOS app (macOS 14 or later) as well as a command-line tool, `gcoco`:

- Drop G-code files onto the window (or the Dock icon, or use **Add Files…**). Pieces are placed into free space
  automatically and drawn with their cutting toolpaths. Travel moves are not shown: rapids, and feed moves that stay above the
  stock (Z > 0), which is how Fusion for Personal Use writes travel. Files that are not G-code text, such as 3MF or
  STL models, are refused.
- Drag pieces with the mouse (the corner snaps to the **Snap** grid, 5 mm by default; hold ⌥ to move in 0.1 mm steps), nudge them with the arrow keys (1 mm, Shift for 10 mm), or type the X/Y of the
  selected piece's corner in the status bar.
- Turn the selected piece 90° with **⌘R** (clockwise), **⌥⌘R** or **R** (counter-clockwise), the **Rotate** toolbar
  button or the context menu. **⌘D** duplicates it, **Delete** (⌫ or ⌦) removes it.
  With **Rotate pieces when arranging** on, automatic placement also turns pieces when that fits more on a sheet.
- Pieces outside the work area or closer to each other than the spacing are marked in red.
- Uncheck a piece in the sidebar (or choose **Disable** in its context menu or the Piece menu) to leave it out of
  exported and sent files, for example to recut one part of a sheet. A disabled piece stays where it is, drawn in
  grey, and is not checked for overlaps. A sheet whose pieces are all disabled gets no file; the other files keep
  their sheet numbers.
- **Fill sheets: Right / Up** sets which way automatic placement fills a sheet: rows from the bottom left, leaving
  spare stock as a strip along the top, or columns, leaving it on the right.
- **Undo** (⌘Z) and **Redo** (⇧⌘Z) step through layout changes: adding, moving, turning, duplicating and
  removing pieces, Auto Arrange and Clear All. A drag is one step.
- **Auto Arrange** (⇧⌘R) re-packs everything; the context menu in the sidebar duplicates a piece, moves it to another
  sheet or removes it.
- **Export** (⌘E) opens a menu: **Export All Sheets…** writes one `combined_N.gcode` per sheet into the folder you
  choose, and **Export Current Sheet…** (⌥⌘E) saves just the sheet on screen. The **Send to CNCjs** button next to it
  loads the current sheet straight into [CNCjs](#sending-to-cncjs) on another computer. The same commands are in the
  File menu.

Safe Z, rapid travel and snap are set in the sidebar and shared by all projects; the other sidebar settings belong to
the open [project](#projects).
**GcoCo ▸ Settings… ▸ G-code** (⌘,) holds G-code added to every exported or sent file: at the start, before the
first move (for example `G53 G0 Z0`, which raises the tool to the top of travel on a homed machine; when it moves
Z, the tool stays there and travels to the first piece at that height), and at the
end, before the final `M2` (for example `M5` to stop the spindle, or a move that parks the machine).

### Projects

Each job can be a project of its own. The menu at the left of the toolbar shows the open project and switches to
another, most recently used first; the same menu and the **Project** menu create (**⌘N**), rename, duplicate and
delete projects. GcoCo opens the last used project at launch.

- A project keeps its pieces with their G-code, positions, turns and disabled marks, and its work area, spacing, fill
  direction and **Rotate pieces when arranging**. The G-code is a copy: moving or deleting the original files changes
  nothing, and after exporting a part again from your CAM software you need to add the new file. Safe Z, rapid travel,
  snap, start and end G-code and the CNCjs connection are shared by all projects. A new project starts with the open
  one's work area.
- Changes are saved by themselves, so there is nothing to save when switching or quitting. If saving fails, a red
  **Not saved** appears next to the project menu. Undo works until you switch
  to another project. To try something without risk, duplicate the project first.
- Deleting a project moves it to the Trash.

Projects are stored in `~/Library/Application Support/GcoCo/Projects`. The layout saved by GcoCo 1.1 or earlier becomes
the first project, "Untitled".

### Sending to CNCjs

GcoCo can load the current sheet into [CNCjs](https://github.com/cncjs/cncjs) running on another computer, such as a
Raspberry Pi next to the machine, over its HTTP API. Set it up in **GcoCo ▸ Settings… ▸ CNCjs** (⌘,):

- **Address**: where the CNCjs page is, for example `192.168.1.10:8000` (port 8000 is assumed if you leave it out).
- **Machine port**: leave it empty to send to the machine connected in CNCjs. Set it only if CNCjs has several
  machines connected: the serial port as CNCjs shows it, for example `/dev/ttyUSB0`. **Test** lists the connected
  machines under **Found**.
- **User** and **Password**: only if CNCjs has user accounts. The password is kept in the Keychain.

**Test** checks the connection; **Save** stores the settings and enables the **Send to CNCjs** button. Sending names
the machine and asks first, then the program shows up in CNCjs as `combined_N.gcode`, replacing the one loaded there;
check it and start the job in CNCjs. GcoCo never starts the machine. The machine must be connected (port open) in
CNCjs, and GcoCo refuses to send while a job is running or paused there, since CNCjs would replace it. CNCjs only
accepts computers on the local network unless `allowRemoteAccess` is on in its `~/.cncrc`.

On the first connection macOS asks whether GcoCo may find devices on your local network: allow it. If you declined,
turn GcoCo on in System Settings ▸ Privacy & Security ▸ Local Network. After updating GcoCo macOS may block it again
while the switch still shows it allowed: turn the switch off and on.

### Fast travel

Fusion for Personal Use writes travel moves as `G1` at the cutting feed rate. With **Rapid travel above safe Z**
(on by default; it uses the **Safe Z** setting) or `--rapid-above 5`, exported files write `G1` moves that stay at
or above that height as
`G0`, and split vertical moves that cross it: rapid down to the height, then feed into the stock, and the reverse
on the way up. Cutting moves are never changed. `G0` moves at full speed in a straight line, so raise safe Z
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
| `--safe-z`     | `15`     | Lowest Z for travel between pieces (mm); higher if a program goes higher |
| `--spacing`    | `1`      | Minimum gap between pieces (mm)              |
| `--output-dir` | `.`      | Directory for output files                   |
| `--rotate`     | off      | Allow turning pieces 90° to pack better      |
| `--rapid-above`| off      | Write G1 travel at or above this Z as G0 (mm) |
| `--fill`       | `right`  | Fill rows along X first (`right`) or columns along Y (`up`) |
| `--start-gcode`| none     | File with G-code added to the start of every output file, before the first move |
| `--end-gcode`  | none     | File with G-code added to the end of every output file, before `M2` |

### Example

```bash
gcoco --width 400 --height 300 --safe-z 15 --spacing 3 --output-dir ./out *.nc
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
- Then your start G-code if set (Settings ▸ G-code or `--start-gcode`)
- Moves the tool to the clearance height (at the start only if your start G-code does not move Z itself) (safe Z or the programs' highest Z) at the start, between pieces and at
  the end
- Leaves out the `M5` at the end of a piece when the next piece uses the same tool
- Returns to origin (`G0 X0 Y0`), then your end G-code if set (Settings ▸ G-code or `--end-gcode`), and ends
  with `M2`

The following codes are stripped from input files and handled at the combined file level: `G21`, `G90`, `G91`, `G28`,
`M2`, `M30`.

## Limitations

Pieces are only rotated in 90° steps, and only arcs in the XY plane (`G17`) are supported, written
with either `I`/`J` or `R`. Rotation never mirrors a
piece, so climb and conventional milling stay as the CAM software generated them.

## Requirements

- Input files must use mm units (`G21`)
- Input files must use absolute coordinates (`G90`) — the tool assumes this by default, matching standard CAM output
- Compatible with Grbl and LinuxCNC flavoured G-code
