import Foundation

/// A machine (serial port) that CNCjs has open.
public struct CNCjsController: Equatable, Sendable {
    /// Serial port path, e.g. `/dev/ttyUSB0`; programs are loaded by this name.
    public var port: String
    /// Firmware CNCjs talks to, e.g. "Grbl".
    public var type: String?
    /// CNCjs's workflow for the loaded program: "idle", "running" or "paused".
    public var workflow: String?

    public init(port: String, type: String? = nil, workflow: String? = nil) {
        self.port = port
        self.type = type
        self.workflow = workflow
    }

    /// A program is being run or is paused midway; loading another would replace it.
    public var isBusy: Bool { workflow.map { $0 != "idle" } ?? false }
}

public enum CNCjsError: Error, Equatable, LocalizedError {
    case invalidAddress(String)
    /// The request did not get an answer (wrong address, CNCjs not running, network down).
    case unreachable(String)
    /// The user name or password was refused, or CNCjs has users and none was given.
    case authenticationFailed
    /// CNCjs refused the request: it only accepts private network addresses
    /// unless `allowRemoteAccess` is on, and refuses expired tokens the same way.
    case forbidden
    /// No machine is open on `port` in CNCjs; `open` lists the ports that are.
    case portNotOpen(port: String, open: [String])
    /// No port was given and CNCjs has no machine open.
    case noMachineConnected
    /// No port was given and CNCjs has several machines open.
    case severalMachines(open: [String])
    /// A job is running or paused on `port`; CNCjs itself would replace it.
    case jobInProgress(port: String, paused: Bool)
    case server(status: Int, message: String)
    case unexpectedResponse

    public var errorDescription: String? {
        switch self {
        case .invalidAddress(let a):
            return "“\(a)” is not a valid CNCjs address. Use host:port, for example 192.168.1.10:8000."
        case .unreachable(let reason):
            return "Could not reach CNCjs. \(reason)"
        case .authenticationFailed:
            return "CNCjs did not accept the user name and password."
        case .forbidden:
            return "CNCjs refused access. It only accepts computers on the local network unless allowRemoteAccess is on in its settings (~/.cncrc)."
        case .portNotOpen(let port, let open):
            let list = open.isEmpty ? "No machine is connected in CNCjs." : "Connected: \(open.joined(separator: ", "))."
            return "The machine on \(port) is not connected in CNCjs. \(list) Open the port in CNCjs and try again."
        case .noMachineConnected:
            return "No machine is connected in CNCjs. Connect it in CNCjs and try again."
        case .severalMachines(let open):
            return "Several machines are connected in CNCjs (\(open.joined(separator: ", "))). Choose one as Machine port in GcoCo Settings."
        case .jobInProgress(let port, let paused):
            return paused
                ? "A job is paused on \(port) in CNCjs. Stop it in CNCjs before sending a new program."
                : "A job is running on \(port) in CNCjs. Wait until it finishes or stop it, then send again."
        case .server(let status, let message):
            return "CNCjs answered with an error (\(status)): \(message)"
        case .unexpectedResponse:
            return "CNCjs sent an answer GcoCo does not understand."
        }
    }
}

/// A client for the CNCjs HTTP API (https://github.com/cncjs/cncjs): signs in
/// and loads a program into a machine's workflow, where it shows up in the
/// CNCjs page ready to start. Nothing here starts the machine.
public struct CNCjsClient: Sendable {
    public static let defaultPort = 8000

    public let baseURL: URL
    let session: URLSession

    public init(address: String, session: URLSession = .shared) throws {
        guard let url = Self.baseURL(from: address) else { throw CNCjsError.invalidAddress(address) }
        baseURL = url
        self.session = session
    }

    /// `host`, `host:port` or a full `http(s)://` URL; without a port CNCjs's
    /// default 8000 is used (only when no scheme is given).
    public static func baseURL(from address: String) -> URL? {
        let s = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let bare = !s.contains("://")
        guard var c = URLComponents(string: bare ? "http://" + s : s),
              let scheme = c.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = c.host, !host.isEmpty else { return nil }
        if bare, c.port == nil { c.port = defaultPort }
        return c.url
    }

    // MARK: Requests

    func request(_ path: String, method: String, token: String? = nil, json: [String: Any]? = nil) -> URLRequest {
        var r = URLRequest(url: baseURL.appendingPathComponent(path), timeoutInterval: 10)
        r.httpMethod = method
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let json {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
        }
        return r
    }

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw CNCjsError.unexpectedResponse }
            return (data, http.statusCode)
        } catch let error as CNCjsError {
            throw error
        } catch {
            throw CNCjsError.unreachable(reason(for: error))
        }
    }

    /// URLSession's own texts talk about "the Internet", which says nothing
    /// useful about a machine on the local network.
    func reason(for error: Error) -> String {
        let place = baseURL.port.map { "\(baseURL.host ?? ""):\($0)" } ?? (baseURL.host ?? baseURL.absoluteString)
        guard let e = error as? URLError else { return error.localizedDescription }
        switch e.code {
        case .notConnectedToInternet, .networkConnectionLost:
            // macOS 15+ reports a denied Local Network permission this way too.
            return "\(place) is not reachable from this Mac. Check that GcoCo is allowed in System Settings ▸ Privacy & Security ▸ Local Network (if it already is, turn it off and on again: macOS loses track after an update), and that the Mac is on the same network as CNCjs."
        case .cannotFindHost, .dnsLookupFailed:
            return "There is no computer named \(baseURL.host ?? place) on the network. Check the address."
        case .cannotConnectToHost:
            return "Nothing answers at \(place). Check that CNCjs is running and the address and port are right."
        case .timedOut:
            return "\(place) did not answer in time. Check the address and that CNCjs is running."
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
             .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot:
            return "The secure connection to \(place) failed. CNCjs usually runs on plain http://."
        default:
            return e.localizedDescription
        }
    }

    /// CNCjs answers errors as `{"msg": "..."}`, or plain text for 403.
    static func message(in data: Data) -> String {
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let msg = obj["msg"] as? String {
            return msg
        }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func error(status: Int, data: Data) -> CNCjsError {
        switch status {
        case 401: return .authenticationFailed
        case 403: return .forbidden
        default: return .server(status: status, message: message(in: data))
        }
    }

    // MARK: API

    /// A token for the other calls. With no users set up in CNCjs any name and
    /// password (empty too) are accepted.
    public func signIn(user: String, password: String) async throws -> String {
        let (data, status) = try await send(request("api/signin", method: "POST",
                                                    json: ["name": user, "password": password]))
        guard status == 200 else { throw Self.error(status: status, data: data) }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = obj["token"] as? String, !token.isEmpty else { throw CNCjsError.unexpectedResponse }
        return token
    }

    /// Machines CNCjs currently has open.
    public func controllers(token: String) async throws -> [CNCjsController] {
        let (data, status) = try await send(request("api/controllers", method: "GET", token: token))
        guard status == 200 else { throw Self.error(status: status, data: data) }
        guard let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw CNCjsError.unexpectedResponse
        }
        return list.compactMap { c in
            guard let port = c["port"] as? String else { return nil }
            return CNCjsController(port: port, type: (c["controller"] as? [String: Any])?["type"] as? String,
                                   workflow: (c["workflow"] as? [String: Any])?["state"] as? String)
        }
    }

    /// Loads `gcode` as `name` into the machine on `port`, replacing the
    /// program loaded there. The job is not started.
    public func load(gcode: String, name: String, port: String, token: String) async throws {
        let (data, status) = try await send(request("api/gcode", method: "POST", token: token,
                                                    json: ["port": port, "name": name, "gcode": gcode]))
        guard status == 200 else {
            if status == 400, Self.message(in: data) == "Controller not found" {
                let open = (try? await controllers(token: token))?.map(\.port) ?? []
                throw CNCjsError.portNotOpen(port: port, open: open)
            }
            throw Self.error(status: status, data: data)
        }
    }

    /// The machine to load into: the one on `port` or, with `port` empty, the
    /// only machine CNCjs has open. Throws if it is not connected or is in the
    /// middle of a job (CNCjs would replace the running program without a word).
    public func machine(port: String, token: String) async throws -> CNCjsController {
        let open = try await controllers(token: token)
        let machine: CNCjsController
        if port.isEmpty {
            guard let only = open.first else { throw CNCjsError.noMachineConnected }
            guard open.count == 1 else { throw CNCjsError.severalMachines(open: open.map(\.port)) }
            machine = only
        } else {
            guard let found = open.first(where: { $0.port == port }) else {
                throw CNCjsError.portNotOpen(port: port, open: open.map(\.port))
            }
            machine = found
        }
        if machine.isBusy { throw CNCjsError.jobInProgress(port: machine.port, paused: machine.workflow == "paused") }
        return machine
    }

    /// Signs in and finds the machine as `machine(port:token:)` does, without loading anything.
    public func check(port: String, user: String, password: String) async throws -> CNCjsController {
        let token = try await signIn(user: user, password: password)
        return try await machine(port: port, token: token)
    }

    /// Signs in, finds the machine and loads the program into it. Returns the
    /// port it went to.
    @discardableResult
    public func upload(gcode: String, name: String, port: String, user: String, password: String) async throws -> String {
        let token = try await signIn(user: user, password: password)
        let target = try await machine(port: port, token: token)
        try await load(gcode: gcode, name: name, port: target.port, token: token)
        return target.port
    }
}
