import AppKit
import GcocoCore
import SwiftUI

struct ContentView: View {
    @Bindable var project: Project
    @State private var dropTargeted = false

    var body: some View {
        NavigationSplitView {
            Sidebar(project: project)
                .navigationSplitViewColumnWidth(min: 240, ideal: 280, max: 400)
        } detail: {
            detail
        }
        .toolbar {
            ToolbarItemGroup {
                Button { addFiles() } label: { Label("Add Files…", systemImage: "plus") }
                    .keyboardShortcut("o")
                    .help("Add G-code files (⌘O)")
                Button {
                    if let id = project.selection { project.rotate(id) }
                } label: { Label("Rotate", systemImage: "rotate.left") }
                    .help("Turn the selected piece 90° counter-clockwise (⌥⌘R; ⌘R turns it clockwise)")
                    .disabled(project.selection == nil)
                Button { project.autoArrange() } label: { Label("Auto Arrange", systemImage: "square.grid.3x3") }
                    .help("Re-pack every piece automatically (⇧⌘R)")
                    .disabled(project.isEmpty)
                Button { export() } label: { Label("Export…", systemImage: "square.and.arrow.up") }
                    .keyboardShortcut("e")
                    .help("Write one combined G-code file per sheet (⌘E)")
                    .disabled(project.isEmpty)
            }
        }
        .navigationTitle("GcoCo")
        .navigationSubtitle(subtitle)
        .dropDestination(for: URL.self) { urls, _ in
            Task { await add(urls) }
            return true
        } isTargeted: { dropTargeted = $0 }
    }

    private var subtitle: String {
        let edited = project.hasUnsavedChanges ? "Edited" : ""
        if project.isEmpty { return edited }
        let sheets = project.sheets.count
        let count = "\(project.pieces.count) piece\(project.pieces.count == 1 ? "" : "s") on \(sheets) sheet\(sheets == 1 ? "" : "s")"
        return edited.isEmpty ? count : "\(count) — \(edited)"
    }

    @ViewBuilder private var detail: some View {
        ZStack {
            if project.isEmpty {
                ContentUnavailableView {
                    Label("Drop G-code Files Here", systemImage: "square.and.arrow.down.on.square")
                } description: {
                    Text("Pieces are arranged inside the \(format(project.width)) × \(format(project.height)) mm work area automatically. Drag them to adjust.")
                } actions: {
                    Button("Add Files…") { addFiles() }
                }
            } else {
                VStack(spacing: 0) {
                    if project.sheets.count > 1 {
                        Picker("Sheet", selection: $project.currentSheet) {
                            ForEach(project.sheets.indices, id: \.self) { i in
                                Text("Sheet \(i + 1)").tag(i)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .fixedSize()
                        .padding(.top, 10)
                    }
                    SheetCanvas(project: project)
                    Divider()
                    StatusBar(project: project)
                }
            }
            if project.isLoading {
                ProgressView().controlSize(.large)
            }
            if dropTargeted {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8, 5]))
                    .background(Color.accentColor.opacity(0.06))
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
    }

    // MARK: - Actions

    private func addFiles() {
        let panel = NSOpenPanel()
        panel.title = "Add G-code Files"
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK else { return }
        Task { await add(panel.urls) }
    }

    func add(_ urls: [URL]) async {
        let errors = await project.add(urls)
        if !errors.isEmpty {
            let alert = NSAlert()
            alert.messageText = errors.count == 1 ? "A file could not be loaded" : "\(errors.count) files could not be loaded"
            alert.informativeText = errors.joined(separator: "\n")
            alert.runModal()
        }
    }

    private func export() {
        let problems = project.problemCount
        if problems > 0 {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "\(problems) piece\(problems == 1 ? " is" : "s are") outside the work area or too close to another piece"
            alert.informativeText = "They are marked in red. Cutting this layout may damage the parts or the machine."
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Export Anyway")
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }

        let panel = NSOpenPanel()
        panel.title = "Export Combined G-code"
        panel.message = "Choose a folder. One file is written per sheet: combined_1.gcode, combined_2.gcode, …"
        panel.prompt = "Export"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let dir = panel.url else { return }

        let existing = project.existingOutputs(in: dir)
        if !existing.isEmpty {
            let alert = NSAlert()
            alert.messageText = "Replace existing files?"
            alert.informativeText = existing.joined(separator: ", ") + " already exist in this folder."
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Replace")
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }

        do {
            let urls = try project.export(to: dir)
            NSWorkspace.shared.activateFileViewerSelecting(urls)
        } catch {
            NSAlert(error: error).runModal()
        }
    }
}

// MARK: - Sidebar

struct Sidebar: View {
    @Bindable var project: Project

    var body: some View {
        List(selection: Binding(get: { project.selection }, set: { project.select($0) })) {
            // Iterate over the sheets' contents, not their indices: when a sheet
            // empties and is removed, SwiftUI may still evaluate the old rows once,
            // and indexing `project.sheets` from them then crashes.
            ForEach(Array(project.sheets.enumerated()), id: \.offset) { s, items in
                let issues = project.issues(onSheet: s)
                Section("Sheet \(s + 1)") {
                    ForEach(items) { item in
                        PieceRow(project: project, id: item.id, issues: issues[item.id] ?? [])
                            .tag(item.id)
                            .contextMenu { menu(for: item.id, sheet: s) }
                    }
                }
            }
        }
        .onDeleteCommand {
            if let id = project.selection { project.remove(id) }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            SettingsPanel(project: project)
        }
    }

    @ViewBuilder private func menu(for id: UUID, sheet: Int) -> some View {
        Button("Rotate 90° Left") { project.rotate(id) }
        Button("Rotate 90° Right") { project.rotate(id, clockwise: true) }
        Divider()
        Button("Duplicate") { project.duplicate(id) }
        Menu("Move to Sheet") {
            ForEach(project.sheets.indices, id: \.self) { s in
                Button("Sheet \(s + 1)") { project.move(id, toSheet: s) }.disabled(s == sheet)
            }
            Divider()
            Button("New Sheet") { project.move(id, toSheet: project.sheets.count) }
        }
        Divider()
        Button("Remove") { project.remove(id) }
    }
}

struct PieceRow: View {
    let project: Project
    let id: UUID
    let issues: PlacementIssues

    var body: some View {
        if let piece = project.piece(id) {
            HStack(spacing: 8) {
                Circle()
                    .fill(Palette.color(project.colorSlots[id]))
                    .frame(width: 9, height: 9)
                VStack(alignment: .leading, spacing: 1) {
                    Text(piece.name).lineLimit(1).truncationMode(.middle)
                    Text("\(format(piece.box.width)) × \(format(piece.box.height)) mm"
                         + (piece.rotation == .none ? "" : " · ↺\(piece.rotation.degrees)°"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Spacer(minLength: 0)
                if !issues.isEmpty {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .help(issues.contains(.outOfBounds) ? "Outside the work area" : "Too close to another piece")
                }
            }
            .padding(.vertical, 2)
        }
    }
}

struct SettingsPanel: View {
    @Bindable var project: Project

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            Text("Machine").font(.headline).padding(.horizontal, 12)
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                field("Width", $project.width)
                field("Height", $project.height)
                field("Spacing", $project.spacing)
                field("Safe Z", $project.safeZ)
                GridRow {
                    Text("Snap").foregroundStyle(.secondary)
                    Picker("Snap", selection: $project.snap) {
                        ForEach(Project.snapChoices, id: \.self) { v in
                            Text(v == 0 ? "Off" : "\(format(v)) mm").tag(v)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .gridCellColumns(2)
                    .help("Dragged pieces snap their corner to this grid. Hold ⌥ while dragging to move freely.")
                }
            }
            .padding(.horizontal, 12)
            HStack(spacing: 6) {
                Toggle("Rapid travel above Z", isOn: $project.rapidTravel)
                NumberField(value: $project.rapidHeight, fractionDigits: 2)
                    .frame(width: 44)
                    .disabled(!project.rapidTravel)
                Text("mm").foregroundStyle(.secondary)
            }
            .help("On export, slow G1 travel that stays at or above this height is written as fast G0. Fusion for Personal Use slows travel down to the cutting feed rate. Raise it if clamps stick up above the stock.")
            .padding(.horizontal, 12)
            HStack(spacing: 6) {
                Text("Fill sheets").foregroundStyle(.secondary)
                Picker("Fill sheets", selection: $project.fillDirection) {
                    Label("Right", systemImage: "arrow.right").tag(FillDirection.right)
                    Label("Up", systemImage: "arrow.up").tag(FillDirection.up)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            .help("Right: Auto Arrange and new files fill rows from the bottom left, leaving spare stock along the top. Up: they fill columns, leaving spare stock on the right.")
            .padding(.horizontal, 12)
            Toggle("Rotate pieces when arranging", isOn: $project.allowRotation)
                .help("Auto Arrange and newly added files may turn pieces 90° to fit more on a sheet")
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
        }
        .background(.bar)
    }

    private func field(_ title: String, _ value: Binding<Double>) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            NumberField(value: value)
                .frame(width: 80)
            Text("mm").foregroundStyle(.secondary)
        }
    }
}

// MARK: - Status bar

struct StatusBar: View {
    @Bindable var project: Project

    var body: some View {
        HStack(spacing: 12) {
            if let id = project.selection, let piece = project.piece(id), let item = project.item(id) {
                Text(piece.name).fontWeight(.medium).lineLimit(1)
                coordinate("X", item.offset.x + piece.box.minX) { project.setCorner(id, Point(x: $0, y: item.offset.y + piece.box.minY)) }
                coordinate("Y", item.offset.y + piece.box.minY) { project.setCorner(id, Point(x: item.offset.x + piece.box.minX, y: $0)) }
                Text("mm").foregroundStyle(.secondary)
                if piece.rotation != .none {
                    Text("↺ \(piece.rotation.degrees)°").foregroundStyle(.secondary)
                }
            } else {
                Text("Drag pieces to move them (⌥: no snap); arrows nudge (Shift: 10 mm); ⌘R rotates, ⌘D duplicates, ⌫ removes.")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            let problems = project.problemCount
            if problems > 0 {
                Label("\(problems) piece\(problems == 1 ? "" : "s") need\(problems == 1 ? "s" : "") attention", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
            }
        }
        .font(.callout)
        .padding(.horizontal, 12)
        // Fixed height: the coordinate fields are taller than a line of text,
        // and the canvas would shrink whenever a piece is selected.
        .frame(height: 34)
    }

    private func coordinate(_ axis: String, _ value: Double, set: @escaping (Double) -> Void) -> some View {
        HStack(spacing: 4) {
            Text(axis).foregroundStyle(.secondary)
            NumberField(value: Binding(get: { value }, set: set), fractionDigits: 2, allowsNegative: true, alignment: .left)
                .frame(width: 70)
        }
    }
}

