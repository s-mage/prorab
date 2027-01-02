import Foundation

/// Persisted workspace metadata stored in `projects.json`: registered Procfile references
/// plus the set of process names per Procfile learned to speak `sd_notify(3)`.
public struct SavedWorkspaceRecord: Equatable, Sendable {
    public let projects: [ProjectEntry]
    /// Keyed by standardized `procfilePath` -> sorted process entry IDs that have sent `sd_notify`.
    public let sdNotifyProcesses: [String: [String]]

    public init(projects: [ProjectEntry], sdNotifyProcesses: [String: [String]] = [:]) {
        self.projects = projects
        self.sdNotifyProcesses = sdNotifyProcesses
    }
}

/// Persists remembered Procfile references as human-readable JSON on disk.
/// Uses atomic writes so a crash mid-write cannot leave a half-written file.
/// Active pane selection is intentionally NOT stored here (see README.md).
///
/// FileManager docs:
/// https://developer.apple.com/documentation/foundation/filemanager
/// JSONEncoder / JSONDecoder docs:
/// https://developer.apple.com/documentation/foundation/jsonencoder
public struct SavedProjectsStore: Sendable {
    public let storageURL: URL

    public init(storageURL: URL) {
        self.storageURL = storageURL
    }

    /// Default location: ~/Library/Application Support/Prorab/projects.json
    public static var `default`: SavedProjectsStore {
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Application Support", isDirectory: true)

        return SavedProjectsStore(
            storageURL: base
                .appendingPathComponent("Prorab", isDirectory: true)
                .appendingPathComponent("projects.json", isDirectory: false)
        )
    }

    private struct FileEnvelope: Codable {
        let version: Int
        let projects: [ProjectEntry]
        let sdNotifyProcesses: [String: [String]]?
    }

    /// Loads saved projects. Returns an empty array if the file does not exist yet.
    /// Throws if the file exists but cannot be read or decoded (never silently wipes it).
    public func load() throws -> [ProjectEntry] {
        try loadRecord().projects
    }

    /// Loads saved projects alongside learned `sd_notify` process capabilities.
    public func loadRecord() throws -> SavedWorkspaceRecord {
        guard FileManager.default.fileExists(atPath: storageURL.path) else {
            return SavedWorkspaceRecord(projects: [])
        }
        let data = try Data(contentsOf: storageURL)
        let envelope = try JSONDecoder().decode(FileEnvelope.self, from: data)
        return SavedWorkspaceRecord(
            projects: envelope.projects,
            sdNotifyProcesses: envelope.sdNotifyProcesses ?? [:]
        )
    }

    public func save(_ projects: [ProjectEntry]) throws {
        try save(projects: projects, sdNotifyProcesses: [:])
    }

    public func save(projects: [ProjectEntry], sdNotifyProcesses: [String: [String]]) throws {
        let directory = storageURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )

        let cleaned = sdNotifyProcesses.compactMapValues { names -> [String]? in
            let uniqueSorted = Array(Set(names)).sorted()
            return uniqueSorted.isEmpty ? nil : uniqueSorted
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let envelope = FileEnvelope(
            version: 1,
            projects: projects,
            sdNotifyProcesses: cleaned.isEmpty ? nil : cleaned
        )
        let data = try encoder.encode(envelope)
        try data.write(to: storageURL, options: .atomic)
    }
}
