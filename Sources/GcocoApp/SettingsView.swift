import GcocoCore
import SwiftUI

/// GcoCo ▸ Settings (⌘,).
struct SettingsView: View {
    let cncjs: CNCjsSettings

    var body: some View {
        TabView {
            GCodeSettingsView()
                .tabItem { Label("G-code", systemImage: "doc.plaintext") }
            CNCjsSettingsView(settings: cncjs)
                .tabItem { Label("CNCjs", systemImage: "network") }
        }
        .frame(width: 480)
    }
}

/// G-code added to every combined file. Saved as it is typed.
struct GCodeSettingsView: View {
    @AppStorage(Project.startCodeKey) private var startCode = ""
    @AppStorage(Project.endCodeKey) private var endCode = ""

    var body: some View {
        Form {
            Section {
                TextEditor(text: $startCode)
                    .font(.body.monospaced())
                    .autocorrectionDisabled()
                    .frame(height: 80)
                    .labelsHidden()
            } header: {
                Text("Start of file")
            } footer: {
                Text("Added at the start of every exported or sent file, after G21 and G90, before the tool goes up to the clearance height. For example G53 G0 Z0 to raise it to the top of travel on a homed machine; when this code moves Z, the tool stays at that height until the first piece.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Section {
                TextEditor(text: $endCode)
                    .font(.body.monospaced())
                    .autocorrectionDisabled()
                    .frame(height: 80)
                    .labelsHidden()
            } header: {
                Text("End of file")
            } footer: {
                Text("Added to the end of every exported or sent file, after the tool has gone up to the clearance height and back to X0 Y0, before the final M2. For example M5 to stop the spindle, or a move to park the machine.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The CNCjs connection. Edits are kept in a draft until Save, and Test checks
/// the draft, so a connection can be tried before it is stored.
struct CNCjsSettingsView: View {
    let settings: CNCjsSettings
    @State private var draft = CNCjsSettings.Values()
    @State private var saved = CNCjsSettings.Values()
    @State private var test: TestState = .idle
    @State private var found: [CNCjsController] = []

    enum TestState: Equatable {
        case idle, running
        case ok(String)
        case warning(String)
        case failed(String)
    }

    var body: some View {
        Form {
            Section {
                TextField("Address", text: $draft.address, prompt: Text("192.168.1.10:8000"))
                HStack {
                    TextField("Machine port", text: $draft.port, prompt: Text("Auto"))
                    if !found.isEmpty {
                        Menu("Found") {
                            ForEach(found, id: \.port) { c in
                                Button(c.type.map { "\(c.port) (\($0))" } ?? c.port) { draft.port = c.port }
                            }
                        }
                        .fixedSize()
                        .help("Machines connected in CNCjs")
                    }
                }
            } footer: {
                Text("The CNCjs web address. Leave Machine port empty to use the machine connected in CNCjs; set it, as CNCjs shows it (e.g. /dev/ttyUSB0), only if CNCjs has several.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Section {
                TextField("User", text: $draft.user, prompt: Text("Optional"))
                SecureField("Password", text: $draft.password, prompt: Text("Optional"))
            } footer: {
                Text("Only needed if CNCjs has user accounts. The password is kept in the Keychain.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Section {
                HStack {
                    Spacer()
                    Button("Test") { runTest() }
                        .disabled(CNCjsClient.baseURL(from: draft.address) == nil || test == .running)
                    Button("Save") {
                        settings.save(draft)
                        saved = draft
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(draft == saved)
                }
                if test != .idle {
                    status
                }
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            saved = settings.values()
            draft = saved
        }
        .onChange(of: draft.address) { test = .idle }
        .onChange(of: draft.user) { test = .idle }
        .onChange(of: draft.password) { test = .idle }
    }

    @ViewBuilder private var status: some View {
        switch test {
        case .idle:
            EmptyView()
        case .running:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Connecting…").foregroundStyle(.secondary)
            }
        case .ok(let text):
            Label(text, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .warning(let text):
            Label(text, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        case .failed(let text):
            Label(text, systemImage: "xmark.octagon.fill").foregroundStyle(.red)
        }
    }

    private func runTest() {
        let values = draft
        test = .running
        Task {
            do {
                let client = try values.client()
                let token = try await client.signIn(user: values.user, password: values.password)
                let controllers = try await client.controllers(token: token)
                found = controllers
                let port = values.trimmedPort
                if port.isEmpty, controllers.count == 1 {
                    test = .ok("Connected. Programs go to \(controllers[0].port), the machine connected in CNCjs.")
                } else if port.isEmpty, controllers.count > 1 {
                    test = .warning("Connected. Several machines are connected in CNCjs: choose one under Found.")
                } else if controllers.contains(where: { $0.port == port }) {
                    test = .ok("Connected. \(port) is ready to receive programs.")
                } else if controllers.isEmpty {
                    test = .warning("Connected, but no machine is connected in CNCjs.")
                } else {
                    test = .warning("Connected, but \(port) is not connected in CNCjs. Connected: \(controllers.map(\.port).joined(separator: ", ")).")
                }
            } catch {
                found = []
                test = .failed(error.localizedDescription)
            }
        }
    }
}
