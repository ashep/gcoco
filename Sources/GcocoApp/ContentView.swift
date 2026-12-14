import AppKit
import GcocoCore
import SwiftUI

struct ContentView: View {
    @Bindable var project: Project
    let exporter: Exporter
    let actions: ProjectActions
    @State private var dropTargeted = false

    var body: some View {
        NavigationSplitView {
            Sidebar(project: project)
                .navigationSplitViewColumnWidth(min: 240, ideal: 280, max: 400)
        } detail: {
            detail
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                HStack(spacing: 8) {
                    Menu {
                        ProjectList(project: project, actions: actions)
                        Divider()
                        Button("New Project…") { actions.new() }
                        ProjectCommands(project: project, actions: actions)
                    } label: {
                        Text(project.name).fontWeight(.semibold).lineLimit(1).truncationMode(.middle).frame(maxWidth: 220)
                    }
                    .help("Switch to another project, or create one")
                    .disabled(project.isLoading)
                    if let error = project.saveError {
                        Label("Not saved", systemImage: "exclamationmark.triangle.fill")
                            .labelStyle(.titleAndIcon)
                            .foregroundStyle(.red)
                            .help("The latest changes could not be saved: \(error)")
                    }
                }
            }
            // Without a visible title nothing else pushes the buttons to the right.
            ToolbarItem { Spacer() }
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
                Menu {
                    Button("Export All Sheets…") { exporter.exportAll() }
                    Button("Export Current Sheet…") { exporter.exportCurrentSheet() }
                } label: {
                    Label("Export", systemImage: "square.and.arrow.up")
                }
                .help("Write combined G-code files (⌘E all sheets, ⌥⌘E the current one)")
                .disabled(!exporter.canExport)
                Button { exporter.sendCurrentSheet() } label: {
                    Label("Send to CNCjs", systemImage: exporter.isSending ? "arrow.up.circle.dotted" : "externaldrive.badge.wifi")
                }
                .help(exporter.cncjs.isConfigured
                      ? "Load the current sheet into CNCjs"
                      : "Send the current sheet to CNCjs. Set it up first in Settings (⌘,).")
                .disabled(!exporter.canSend)
            }
        }
        // Not drawn (AppDelegate hides it): for Mission Control and the Window menu.
        .navigationTitle(project.name)
        .dropDestination(for: URL.self) { urls, _ in
            Task { await add(urls) }
            return true
        } isTargeted: { dropTargeted = $0 }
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
        // Opaque instead of the translucent sidebar material.
        .scrollContentBackground(.hidden)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    @ViewBuilder private func menu(for id: UUID, sheet: Int) -> some View {
        Button("Rotate 90° Left") { project.rotate(id) }
        Button("Rotate 90° Right") { project.rotate(id, clockwise: true) }
        Divider()
        Button(project.isDisabled(id) ? "Enable" : "Disable") { project.toggleDisabled(id) }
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
            let disabled = project.isDisabled(id)
            HStack(spacing: 8) {
                Toggle("Cut", isOn: Binding(get: { !disabled }, set: { project.setDisabled(id, !$0) }))
                    .toggleStyle(.checkbox)
                    .labelsHidden()
                    .help(disabled ? "Disabled: left out of exported files. Click to cut it." : "Uncheck to leave this piece out of exported files")
                Circle()
                    .fill(disabled ? Color.secondary.opacity(0.45) : Palette.color(project.colorSlots[id]))
                    .frame(width: 9, height: 9)
                VStack(alignment: .leading, spacing: 1) {
                    Text(piece.name).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(disabled ? .secondary : .primary)
                    Text("\(format(piece.box.width)) × \(format(piece.box.height)) mm"
                         + (piece.rotation == .none ? "" : " · ↺\(piece.rotation.degrees)°")
                         + (disabled ? " · disabled" : ""))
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
            Toggle("Rapid travel above safe Z", isOn: $project.rapidTravel)
                .help("On export, slow G1 travel that stays at or above Safe Z is written as fast G0. Fusion for Personal Use slows travel down to the cutting feed rate. Raise Safe Z if clamps stick up above the stock.")
                .padding(.horizontal, 12)
            Toggle("Rotate pieces when arranging", isOn: $project.allowRotation)
                .help("Auto Arrange and newly added files may turn pieces 90° to fit more on a sheet")
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
        }
        .background(Color(nsColor: .controlBackgroundColor))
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
                Text("Drag to move (⌥: no snap), arrows nudge (Shift: 10 mm), ⌘R rotates, ⌘D duplicates, ⌫ removes.")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            let problems = project.problemCount
            if problems > 0 {
                Label("\(problems) piece\(problems == 1 ? "" : "s") need\(problems == 1 ? "s" : "") attention", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
            }
            Text(contents).foregroundStyle(.secondary).fixedSize()
        }
        .font(.callout)
        .padding(.horizontal, 12)
        // Fixed height: the coordinate fields are taller than a line of text,
        // and the canvas would shrink whenever a piece is selected.
        .frame(height: 34)
    }

    private var contents: String {
        let pieces = project.pieces.count, sheets = project.sheets.count, disabled = project.disabledCount
        return "\(pieces) piece\(pieces == 1 ? "" : "s") on \(sheets) sheet\(sheets == 1 ? "" : "s")"
            + (disabled > 0 ? ", \(disabled) disabled" : "")
    }

    private func coordinate(_ axis: String, _ value: Double, set: @escaping (Double) -> Void) -> some View {
        HStack(spacing: 4) {
            Text(axis).foregroundStyle(.secondary)
            NumberField(value: Binding(get: { value }, set: set), fractionDigits: 2, allowsNegative: true, alignment: .left)
                .frame(width: 70)
        }
    }
}

