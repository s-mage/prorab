import Foundation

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

    /// Default location: ~/Library/Application Support/Vilicus/projects.json
    public static var `default`: SavedProjectsStore {
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Application Support", isDirectory: true)

        return SavedProjectsStore(
            storageURL: base
                .appendingPathComponent("Vilicus", isDirectory: true)
                .appendingPathComponent("projects.json", isDirectory: false)
        )
    }

    private struct FileEnvelope: Codable {
        let version: Int
        let projects: [ProjectEntry]
    }

    /// Loads saved projects. Returns an empty array if the file does not exist yet.
    /// Throws if the file exists but cannot be read or decoded (never silently wipes it).
    public func load() throws -> [ProjectEntry] {
        guard FileManager.default.fileExists(atPath: storageURL.path) else {
            return []
        }
        let data = try Data(contentsOf: storageURL)
        let envelope = try JSONDecoder().decode(FileEnvelope.self, from: data)
        return envelope.projects
    }

    public func save(_ projects: [ProjectEntry]) throws {
        let directory = storageURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(FileEnvelope(version: 1, projects: projects))
        try data.write(to: storageURL, options: .atomic)
    }
}
