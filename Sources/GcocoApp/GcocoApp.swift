import AppKit
import SwiftUI

@main
struct GcocoApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    private var project: Project { delegate.project }

    var body: some Scene {
        Window("GcoCo", id: "main") {
            ContentView(project: project, exporter: delegate.exporter)
                .frame(minWidth: 820, minHeight: 520)
        }
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About GcoCo") { AboutPanel.show() }
            }
            CommandGroup(replacing: .newItem) {
                Button("Clear All Pieces") { project.removeAll() }
                    .keyboardShortcut("n")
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
                Button("Save Layout") { delegate.saveLayout() }
                    .keyboardShortcut("s")
                Divider()
                Button("Export All Sheets…") { delegate.exporter.exportAll() }
                    .keyboardShortcut("e")
                    .disabled(!delegate.exporter.canExport)
                Button("Export Current Sheet…") { delegate.exporter.exportCurrentSheet() }
                    .keyboardShortcut("e", modifiers: [.command, .option])
                    .disabled(!delegate.exporter.canExport)
                Button("Send Current Sheet to CNCjs") { delegate.exporter.sendCurrentSheet() }
                    .disabled(!delegate.exporter.canSend)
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
    lazy var exporter = Exporter(project: project, cncjs: cncjs)

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when started as a bare executable (`swift run GcocoApp`) rather than from the .app bundle.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        // Closing the main window quits. AppKit's own "quit after the last window
        // closed" is off: it also fires when the save question closes, before the
        // main window is back, and would ask again.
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
        // Ask before the window closes, while it is still on screen: route its
        // close button (File ▸ Close and ⌘W press it too) to `closeClicked`.
        // Replacing the window's delegate instead makes SwiftUI drop the window.
        NotificationCenter.default.addObserver(forName: NSWindow.didBecomeMainNotification, object: nil,
                                               queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, let window = note.object as? NSWindow, self.isMainWindow(window),
                      let button = window.standardWindowButton(.closeButton),
                      button.action != #selector(AppDelegate.closeClicked(_:)) else { return }
                button.target = self
                button.action = #selector(AppDelegate.closeClicked(_:))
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

    @objc func closeClicked(_ sender: NSButton) {
        guard let window = sender.window, confirmQuit() else { return }
        window.close()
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

    /// Saves the layout (⌘S), reporting a failure.
    @discardableResult
    func saveLayout() -> Bool {
        do {
            try project.save()
            return true
        } catch {
            NSAlert(error: error).runModal()
            return false
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        confirmQuit() ? .terminateNow : .terminateCancel
    }

    /// Set once the user has chosen Save or Don't Save, so closing the window
    /// and the quit that follows ask only once.
    private var quitConfirmed = false

    /// Offers to save a layout changed since the last ⌘S. False means cancel.
    private func confirmQuit() -> Bool {
        guard project.hasUnsavedChanges, !quitConfirmed else { return true }
        let alert = NSAlert()
        alert.messageText = "Save the layout before quitting?"
        alert.informativeText = "Saved pieces and their positions are opened again at the next launch. Without saving, the changes since the last save are lost."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Don't Save")
        alert.buttons[2].hasDestructiveAction = true
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            quitConfirmed = saveLayout()
        case .alertThirdButtonReturn:
            quitConfirmed = true
        default:
            quitConfirmed = false
        }
        return quitConfirmed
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
        case (1, [.command]): // S
            saveLayout()
        case (14, [.command]): // E
            exporter.exportAll()
        case (14, [.command, .option]):
            exporter.exportCurrentSheet()
        case (13, [.command]): // W: close through the same question as the close button
            guard let window = event.window, let button = window.standardWindowButton(.closeButton),
                  button.action == #selector(closeClicked(_:)) else { return false }
            closeClicked(button)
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

