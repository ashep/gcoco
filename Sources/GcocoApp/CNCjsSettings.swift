import Foundation
import GcocoCore
import Observation
import Security

/// Where to send programs: the CNCjs server, the machine's serial port there
/// and, if CNCjs has users, the sign-in. The password is kept in the Keychain,
/// the rest in `UserDefaults`.
@MainActor @Observable
final class CNCjsSettings {
    struct Values: Equatable {
        var address = ""
        var port = ""
        var user = ""
        var password = ""

        /// Only the address is needed: with no port the only connected machine is used.
        var isComplete: Bool { CNCjsClient.baseURL(from: address) != nil }

        var trimmedPort: String { port.trimmingCharacters(in: .whitespaces) }

        func client() throws -> CNCjsClient { try CNCjsClient(address: address) }

        /// The machine a program would go to, checked without loading anything.
        func machine() async throws -> CNCjsController {
            try await client().check(port: trimmedPort, user: user, password: password)
        }

        /// Returns the port the program went to.
        @discardableResult
        func upload(gcode: String, name: String) async throws -> String {
            try await client().upload(gcode: gcode, name: name, port: trimmedPort, user: user, password: password)
        }
    }

    private(set) var address: String
    private(set) var port: String
    private(set) var user: String

    /// Send is offered once an address is saved.
    var isConfigured: Bool { Values(address: address, port: port).isComplete }

    init() {
        let d = UserDefaults.standard
        address = d.string(forKey: "cncjsAddress") ?? ""
        port = d.string(forKey: "cncjsPort") ?? ""
        user = d.string(forKey: "cncjsUser") ?? ""
    }

    /// The saved values. Reads the Keychain, which may ask the user once per
    /// app build (the app is ad-hoc signed), so it is only done when needed.
    func values() -> Values {
        Values(address: address, port: port, user: user, password: Keychain.password ?? "")
    }

    func save(_ v: Values) {
        address = v.address.trimmingCharacters(in: .whitespacesAndNewlines)
        port = v.port.trimmingCharacters(in: .whitespacesAndNewlines)
        user = v.user
        let d = UserDefaults.standard
        d.set(address, forKey: "cncjsAddress")
        d.set(port, forKey: "cncjsPort")
        d.set(user, forKey: "cncjsUser")
        if (Keychain.password ?? "") != v.password { Keychain.password = v.password }
    }
}

/// The CNCjs password as a generic password item.
enum Keychain {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "com.github.ashep.gcoco.cncjs",
        kSecAttrAccount as String: "cncjs",
    ]

    static var password: String? {
        get {
            var q = query
            q[kSecReturnData as String] = true
            q[kSecMatchLimit as String] = kSecMatchLimitOne
            var item: CFTypeRef?
            guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
            return String(data: data, encoding: .utf8)
        }
        set {
            SecItemDelete(query as CFDictionary)
            guard let newValue, !newValue.isEmpty else { return }
            var q = query
            q[kSecValueData as String] = Data(newValue.utf8)
            q[kSecAttrLabel as String] = "GcoCo: CNCjs password"
            SecItemAdd(q as CFDictionary, nil)
        }
    }
}
