import Foundation

/// The projects kept inside the app: one `SavedLayout` file per project in a
/// folder, named by id, and an `index.json` with names and when each was last
/// opened, so listing them does not read the (possibly large) files.
///
/// The files are the truth: an index entry without a file is dropped, and a
/// file missing from the index is listed again under the name stored in it.
public struct ProjectStore: Sendable {
    public struct Info: Codable, Equatable, Identifiable, Sendable {
        public let id: UUID
        public var name: String
        public var opened: Date
    }

    public let directory: URL
    /// Most recently opened first.
    public private(set) var projects: [Info] = []
    /// Whether the folder had never held a project when it was read.
    public let isNew: Bool

    private var indexURL: URL { directory.appendingPathComponent("index.json") }

    public init(directory: URL) {
        self.directory = directory
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let index = directory.appendingPathComponent("index.json")
        let onDisk = Dictionary(files.compactMap { url in
            url.pathExtension == "json" ? UUID(uuidString: url.deletingPathExtension().lastPathComponent).map { ($0, url) } : nil
        }, uniquingKeysWith: { a, _ in a })
        isNew = onDisk.isEmpty && !FileManager.default.fileExists(atPath: index.path)

        let listed = (try? JSONDecoder().decode([Info].self, from: Data(contentsOf: index))) ?? []
        projects = listed.filter { onDisk[$0.id] != nil }
        let known = Set(projects.map(\.id))
        for (id, url) in onDisk where !known.contains(id) {
            guard let layout = try? SavedLayout.read(from: url) else { continue }
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            projects.append(Info(id: id, name: uniqueName(layout.name ?? "Recovered"), opened: modified ?? .distantPast))
        }
        sort()
    }

    public func url(for id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString).json")
    }

    public func name(of id: UUID) -> String? {
        projects.first { $0.id == id }?.name
    }

    /// `name` trimmed, or with a number after it if another project has that name.
    public func uniqueName(_ name: String, except id: UUID? = nil) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.isEmpty ? "Untitled" : trimmed
        let taken = Set(projects.filter { $0.id != id }.map { $0.name.lowercased() })
        var candidate = base
        var n = 2
        while taken.contains(candidate.lowercased()) {
            candidate = "\(base) \(n)"
            n += 1
        }
        return candidate
    }

    /// Lists a new project as the most recent one. The caller writes its file,
    /// then the index.
    public mutating func add(name: String, at date: Date = Date()) -> UUID {
        let info = Info(id: UUID(), name: uniqueName(name), opened: date)
        projects.append(info)
        sort()
        return info.id
    }

    public mutating func rename(_ id: UUID, to name: String) {
        guard let i = projects.firstIndex(where: { $0.id == id }) else { return }
        projects[i].name = uniqueName(name, except: id)
    }

    public mutating func markOpened(_ id: UUID, at date: Date = Date()) {
        guard let i = projects.firstIndex(where: { $0.id == id }) else { return }
        projects[i].opened = date
        sort()
    }

    /// Moves the project's file to the Trash and stops listing it. If the file
    /// cannot be moved, the project stays.
    public mutating func delete(_ id: UUID, trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) throws {
        let file = url(for: id)
        if FileManager.default.fileExists(atPath: file.path) { try trash(file) }
        projects.removeAll { $0.id == id }
    }

    public func writeIndex() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(projects).write(to: indexURL, options: .atomic)
    }

    private mutating func sort() {
        projects.sort { $0.opened > $1.opened }
    }
}
