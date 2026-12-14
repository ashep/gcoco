import AppKit
import SwiftUI

/// Creating, switching, renaming and deleting projects with their dialogs,
/// shared by the toolbar's project menu and the Project menu.
@MainActor
final class ProjectActions {
    let project: Project

    init(project: Project) { self.project = project }

    func open(_ id: UUID) {
        let name = project.projects.first { $0.id == id }?.name ?? ""
        run("“\(name)” could not be opened") { try await self.project.open(id) }
    }

    func new() {
        guard !project.isLoading,
              let name = askName("New Project", button: "Create", suggestion: project.uniqueProjectName("Untitled")) else { return }
        run("The project could not be created") { try self.project.create(named: name) }
    }

    func rename() {
        guard let name = askName("Rename Project", button: "Rename", suggestion: project.name) else { return }
        project.renameProject(to: name)
    }

    func duplicate() {
        run("The project could not be duplicated") { try self.project.duplicateProject() }
    }

    func save() {
        run("“\(project.name)” could not be saved") { try self.project.flush() }
    }

    func delete() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Delete “\(project.name)”?"
        alert.informativeText = "The project and the G-code stored in it are moved to the Trash. Your original files and exported files are not touched."
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        alert.buttons[0].hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        run("The project could not be deleted") { try await self.project.deleteProject() }
    }

    private func run(_ failure: String, _ action: @escaping @MainActor () async throws -> Void) {
        Task {
            do { try await action() } catch { Self.report(failure, error.localizedDescription) }
        }
    }

    static func report(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = text
        alert.runModal()
    }

    /// Asks for a name, or nil if cancelled. An empty name counts as cancelled.
    private func askName(_ title: String, button: String, suggestion: String) -> String? {
        let field = NSTextField(string: suggestion)
        field.frame = NSRect(x: 0, y: 0, width: 240, height: 24)
        field.cell?.isScrollable = true
        let alert = NSAlert()
        alert.messageText = title
        alert.accessoryView = field
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }
}

/// Every project, the open one checked.
struct ProjectList: View {
    let project: Project
    let actions: ProjectActions

    var body: some View {
        ForEach(project.projects) { info in
            Toggle(info.name, isOn: Binding(get: { info.id == project.currentProject },
                                            set: { _ in actions.open(info.id) }))
        }
    }
}

/// Commands for the open project.
struct ProjectCommands: View {
    let project: Project
    let actions: ProjectActions

    var body: some View {
        Group {
            Button("Rename Project…") { actions.rename() }
            Button("Duplicate Project") { actions.duplicate() }
            Button("Delete Project…") { actions.delete() }
        }
        .disabled(project.isLoading)
    }
}
