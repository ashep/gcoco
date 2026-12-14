import AppKit
import SwiftUI

@main
struct GcocoApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    private var project: Project { delegate.project }

    var body: some Scene {
        Window("GcoCo", id: "main") {
            ContentView(project: project, exporter: delegate.exporter, actions: delegate.actions)
                .frame(minWidth: 820, minHeight: 520)
        }
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About GcoCo") { AboutPanel.show() }
            }
            CommandGroup(replacing: .newItem) {
                Button("Clear All Pieces") { project.removeAll() }
                    .disabled(project.isEmpty)
            }
            CommandGroup(replacing: .undoRedo) {
                Button("Undo") { delegate.undo() }
                    .keyboardShortcut("z")
                    .disabled(project.undoStack.isEmpty)
                Button("Redo") { delegate.redo() }
                    .keyboardShortcut("z", modifiers: [.command, .shift])
                    .disabled(project.redoStack.isEmpty)
            }
            CommandGroup(after: .newItem) {
                Button("Export All Sheets…") { delegate.exporter.exportAll() }
                    .keyboardShortcut("e")
                    .disabled(!delegate.exporter.canExport)
                Button("Export Current Sheet…") { delegate.exporter.exportCurrentSheet() }
                    .keyboardShortcut("e", modifiers: [.command, .option])
                    .disabled(!delegate.exporter.canExport)
                Button("Send Current Sheet to CNCjs") { delegate.exporter.sendCurrentSheet() }
                    .disabled(!delegate.exporter.canSend)
            }
            CommandMenu("Project") {
                Button("New Project…") { delegate.actions.new() }
                    .keyboardShortcut("n")
                    .disabled(project.isLoading)
                ProjectCommands(project: project, actions: delegate.actions)
                Divider()
                ProjectList(project: project, actions: delegate.actions)
                    .disabled(project.isLoading)
            }
            CommandMenu("Piece") {
                Button("Rotate Clockwise") { if let id = project.selection { project.rotate(id, clockwise: true) } }
                    .keyboardShortcut("r")
                    .disabled(project.selection == nil)
                Button("Rotate Counter-Clockwise") { if let id = project.selection { project.rotate(id) } }
                    .keyboardShortcut("r", modifiers: [.command, .option])
                    .disabled(project.selection == nil)
                Button("Duplicate") { if let id = project.selection { project.duplicate(id) } }
                    .keyboardShortcut("d")
                    .disabled(project.selection == nil)
                Button(project.selection.map(project.isDisabled) == true ? "Enable" : "Disable") {
                    if let id = project.selection { project.toggleDisabled(id) }
                }
                .disabled(project.selection == nil)
                Divider()
                // Plain Delete/Backspace is handled in `handleShortcut`, not here: a menu
                // shortcut without ⌘ would also fire while typing in a field.
                Button("Remove") { if let id = project.selection { project.remove(id) } }
                    .keyboardShortcut(.delete)
                    .disabled(project.selection == nil)
                Divider()
                Button("Auto Arrange") { project.autoArrange() }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                    .disabled(project.isEmpty)
            }
        }
        // After the main window: SwiftUI opens the first scene at launch.
        Settings {
            SettingsView(cncjs: delegate.cncjs)
        }
    }
}

@MainActor
/// The standard About panel with the author and a link to the GitHub repository.
enum AboutPanel {
    static let repository = URL(string: "https://github.com/ashep/gcoco")!

    static func show() {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        let base: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: style,
        ]
        let credits = NSMutableAttributedString(string: "Created by Oleksandr Shepetko\n\n", attributes: base)
        var link = base
        link[.link] = repository
        credits.append(NSAttributedString(string: "github.com/ashep/gcoco", attributes: link))
        // An empty build version hides the "(1.0.0)" the panel adds after the version.
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits, .version: ""])
        NSApp.activate(ignoringOtherApps: true)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let project = Project()
    let cncjs = CNCjsSettings()
    private var titleObservation: NSKeyValueObservation?
    lazy var actions = ProjectActions(project: project)
    lazy var exporter = Exporter(project: project, cncjs: cncjs)

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when started as a bare executable (`swift run GcocoApp`) rather than from the .app bundle.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        if let problem = project.launchError {
            DispatchQueue.main.async { ProjectActions.report("Not everything could be opened", problem) }
        }
        // Closing the main window quits.
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil,
                                               queue: .main) { note in
            guard let closing = note.object as? NSWindow, !(closing is NSPanel), closing.canBecomeMain else { return }
            // SwiftUI also posts this when files are opened into the running app,
            // without closing the window, so check what is actually still on screen.
            DispatchQueue.main.async {
                let open = NSApp.windows.contains { $0.isVisible && !($0 is NSPanel) && $0.canBecomeMain }
                if !open { NSApp.terminate(nil) }
            }
        }
        // The project menu in the toolbar stands in for the title. SwiftUI shows
        // the title again whenever it updates the toolbar, so watch for that.
        NotificationCenter.default.addObserver(forName: NSWindow.didUpdateNotification, object: nil,
                                               queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, let window = note.object as? NSWindow, self.titleObservation == nil,
                      self.isMainWindow(window) else { return }
                window.toolbarStyle = .unified // hiding the title makes it compact otherwise
                self.titleObservation = window.observe(\.titleVisibility, options: .initial) { window, _ in
                    MainActor.assumeIsolated {
                        if window.titleVisibility != .hidden { window.titleVisibility = .hidden }
                    }
                }
            }
        }
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated { self?.handleShortcut(event) == true } ? nil : event
        }
    }

    /// The layout window (SwiftUI names it after the scene id "main"), as
    /// opposed to Settings, About and panels.
    private func isMainWindow(_ window: NSWindow?) -> Bool {
        window?.identifier?.rawValue.hasPrefix("main") == true
    }

    /// ⌘Z: undoes typing in a number field while one is being edited, else the
    /// last layout change.
    func undo() {
        if let editor = NSApp.keyWindow?.firstResponder as? NSText {
            editor.undoManager?.undo()
        } else {
            project.undo()
        }
    }

    func redo() {
        if let editor = NSApp.keyWindow?.firstResponder as? NSText {
            editor.undoManager?.redo()
        } else {
            project.redo()
        }
    }

    /// Projects save themselves, so quitting only asks when that fails.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        while true {
            do {
                try project.flush()
                return .terminateNow
            } catch {
                // No Cancel: the window may already be closed.
                let alert = NSAlert()
                alert.alertStyle = .critical
                alert.messageText = "“\(project.name)” could not be saved"
                alert.informativeText = "\(error.localizedDescription) If you quit now, the latest changes are lost."
                alert.addButton(withTitle: "Try Again")
                alert.addButton(withTitle: "Quit Anyway")
                alert.buttons[1].hasDestructiveAction = true
                if alert.runModal() == .alertSecondButtonReturn { return .terminateNow }
            }
        }
    }

    /// The Piece menu's ⌘ shortcuts, matched by physical key. SwiftUI menu
    /// shortcuts match characters, so on a Cyrillic layout ⌘R (which types "к")
    /// never reaches the menu. Handling them here first also keeps the menu
    /// from firing a second time on a Latin layout.
    private func handleShortcut(_ event: NSEvent) -> Bool {
        guard NSApp.modalWindow == nil, event.window?.attachedSheet == nil else { return false }
        let mods = event.modifierFlags.intersection([.command, .option, .shift, .control])
        if event.keyCode == 43, mods == [.command] { // ",": Settings, from any window
            // macOS 14+ ignores a direct showSettingsWindow:, so press the
            // app menu's own Settings… item.
            guard let menu = NSApp.mainMenu?.items.first?.submenu,
                  let index = menu.items.firstIndex(where: { $0.keyEquivalent == "," && $0.isEnabled })
            else { return false }
            menu.performActionForItem(at: index)
            return true
        }
        // Everything else acts on the layout; Settings has text fields of its own.
        guard isMainWindow(event.window) else { return false }
        let id = project.selection
        switch (event.keyCode, mods) {
        case (15, [.command]): // R
            guard let id else { return false }
            project.rotate(id, clockwise: true)
        case (15, [.command, .option]):
            guard let id else { return false }
            project.rotate(id)
        case (15, [.command, .shift]):
            guard !project.isEmpty else { return false }
            project.autoArrange()
        case (2, [.command]): // D
            guard let id else { return false }
            project.duplicate(id)
        case (6, [.command]): // Z
            undo()
        case (6, [.command, .shift]):
            redo()
        case (45, [.command]): // N
            actions.new()
        case (1, [.command]): // S: projects save themselves; the habit just saves at once
            actions.save()
        case (14, [.command]): // E
            exporter.exportAll()
        case (14, [.command, .option]):
            exporter.exportCurrentSheet()
        case (13, [.command]): // W
            event.window?.performClose(nil)
        case (51, []), (117, []): // Delete (Backspace) and Forward Delete, unless typing in a field
            guard let id, !(event.window?.firstResponder is NSText) else { return false }
            project.remove(id)
        case (51, [.command]): // Delete (Backspace); in a text field it deletes to the line start
            guard let id, !(event.window?.firstResponder is NSText) else { return false }
            project.remove(id)
        default:
            return false
        }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Files dropped on the Dock icon or opened with "Open With".
    func application(_ application: NSApplication, open urls: [URL]) {
        Task { _ = await project.add(urls) }
    }
}

