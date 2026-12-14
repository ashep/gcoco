import AppKit
import GcocoCore
import Observation

/// Export and Send to CNCjs, shared by the toolbar's Export menu and the File menu.
@MainActor @Observable
final class Exporter {
    let project: Project
    let cncjs: CNCjsSettings
    private(set) var isSending = false

    init(project: Project, cncjs: CNCjsSettings) {
        self.project = project
        self.cncjs = cncjs
    }

    /// Something to write: at least one piece not disabled.
    var canExport: Bool { !project.exportedSheets.isEmpty }
    var canSend: Bool { canExport && cncjs.isConfigured && !isSending }

    /// Writes one `combined_N.gcode` per sheet into a chosen folder.
    func exportAll() {
        guard canExport, confirm(problems: project.problemCount, action: "Export Anyway") else { return }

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

    /// Writes the current sheet to a file of the user's choice.
    func exportCurrentSheet() {
        let sheet = project.currentSheet
        guard canExport, hasPieces(sheet),
              confirm(problems: project.problemCount(onSheet: sheet), action: "Export Anyway") else { return }

        let panel = NSSavePanel()
        panel.title = "Export Sheet \(sheet + 1)"
        panel.nameFieldStringValue = Combiner.fileName(forBatch: sheet + 1)
        panel.prompt = "Export"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            try project.render(sheet: sheet).write(to: url, atomically: true, encoding: .utf8)
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    /// Loads the current sheet into CNCjs. The job is started there, not here.
    func sendCurrentSheet() {
        let sheet = project.currentSheet
        guard canSend, hasPieces(sheet),
              confirm(problems: project.problemCount(onSheet: sheet), action: "Send Anyway") else { return }

        let name = Combiner.fileName(forBatch: sheet + 1)
        // Rendered now: another project may be opened while CNCjs answers.
        let gcode = project.render(sheet: sheet)
        var values = cncjs.values()
        isSending = true
        Task {
            defer { isSending = false }
            do {
                // Find the machine first, so the question names it and a busy or
                // missing machine is reported before asking.
                let machine = try await values.machine()
                let ask = NSAlert()
                ask.messageText = "Send sheet \(sheet + 1) to CNCjs?"
                ask.informativeText = "\(name) replaces the program loaded on \(machine.port) in CNCjs. The job is not started."
                ask.addButton(withTitle: "Send")
                ask.addButton(withTitle: "Cancel")
                guard ask.runModal() == .alertFirstButtonReturn else { return }

                values.port = machine.port
                let port = try await values.upload(gcode: gcode, name: name)
                let done = NSAlert()
                done.icon = Self.symbol("checkmark.circle.fill", .systemGreen)
                done.messageText = "Sheet \(sheet + 1) is loaded in CNCjs"
                done.informativeText = "\(name) is ready on \(port). Check it in CNCjs and start the job there."
                done.runModal()
            } catch {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.icon = Self.symbol("xmark.octagon.fill", .systemRed)
                alert.messageText = "Could not send sheet \(sheet + 1) to CNCjs"
                alert.informativeText = error.localizedDescription
                alert.runModal()
            }
        }
    }

    /// A coloured SF Symbol for an alert: macOS draws informational and
    /// warning alerts alike, with the app icon, so success and failure need
    /// their own icons to tell apart.
    private static func symbol(_ name: String, _ color: NSColor) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: 48, weight: .regular)
            .applying(NSImage.SymbolConfiguration(paletteColors: [.white, color]))
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config)
    }

    /// Says so when every piece on the sheet is disabled. False means nothing to write.
    private func hasPieces(_ sheet: Int) -> Bool {
        guard !project.hasEnabledPieces(onSheet: sheet) else { return true }
        let alert = NSAlert()
        alert.messageText = "Every piece on sheet \(sheet + 1) is disabled"
        alert.informativeText = "Disabled pieces are left out of exported files. Enable a piece to cut it."
        alert.runModal()
        return false
    }

    /// Warns about pieces marked in red. False means cancel.
    private func confirm(problems: Int, action: String) -> Bool {
        guard problems > 0 else { return true }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "\(problems) piece\(problems == 1 ? " is" : "s are") outside the work area or too close to another piece"
        alert.informativeText = "They are marked in red. Cutting this layout may damage the parts or the machine."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: action)
        return alert.runModal() == .alertSecondButtonReturn
    }
}
