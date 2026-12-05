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
                Button { project.autoArrange() } label: { Label("Auto Arrange", systemImage: "square.grid.3x3") }
                    .keyboardShortcut("r")
                    .help("Re-pack every piece automatically (⌘R)")
                    .disabled(project.isEmpty)
                Button { export() } label: { Label("Export…", systemImage: "square.and.arrow.up") }
                    .keyboardShortcut("e")
                    .help("Write one combined G-code file per sheet (⌘E)")
                    .disabled(project.isEmpty)
            }
        }
        .navigationTitle("gcoco")
        .navigationSubtitle(subtitle)
        .dropDestination(for: URL.self) { urls, _ in
            Task { await add(urls) }
            return true
        } isTargeted: { dropTargeted = $0 }
    }

    private var subtitle: String {
        if project.isEmpty { return "" }
        let sheets = project.sheets.count
        return "\(project.pieces.count) piece\(project.pieces.count == 1 ? "" : "s") on \(sheets) sheet\(sheets == 1 ? "" : "s")"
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
            ForEach(project.sheets.indices, id: \.self) { s in
                let issues = project.issues(onSheet: s)
                Section("Sheet \(s + 1)") {
                    ForEach(project.sheets[s]) { item in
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
                    Text("\(format(piece.box.width)) × \(format(piece.box.height)) mm")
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
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
        }
        .background(.bar)
    }

    private func field(_ title: String, _ value: Binding<Double>) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            TextField(title, value: value, format: .number.precision(.fractionLength(0...3)))
                .labelsHidden()
                .multilineTextAlignment(.trailing)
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
            } else {
                Text("Drag pieces to move them; arrow keys nudge by 1 mm, Shift+arrow by 10 mm.")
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
        .padding(.vertical, 7)
    }

    private func coordinate(_ axis: String, _ value: Double, set: @escaping (Double) -> Void) -> some View {
        HStack(spacing: 4) {
            Text(axis).foregroundStyle(.secondary)
            TextField(axis, value: Binding(get: { value }, set: set), format: .number.precision(.fractionLength(0...2)))
                .labelsHidden()
                .frame(width: 70)
                .monospacedDigit()
        }
    }
}
