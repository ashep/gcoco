import AppKit
import SwiftUI

@main
struct GcocoApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    private var project: Project { delegate.project }

    var body: some Scene {
        Window("gcoco", id: "main") {
            ContentView(project: project)
                .frame(minWidth: 820, minHeight: 520)
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Clear All Pieces") { project.removeAll() }
                    .keyboardShortcut("n")
                    .disabled(project.isEmpty)
            }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let project = Project()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when started as a bare executable (`swift run GcocoApp`) rather than from the .app bundle.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Files dropped on the Dock icon or opened with "Open With".
    func application(_ application: NSApplication, open urls: [URL]) {
        Task { _ = await project.add(urls) }
    }
}
