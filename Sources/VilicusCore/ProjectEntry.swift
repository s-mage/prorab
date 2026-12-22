import Foundation

/// A remembered Procfile reference belonging to a project.
/// Stored in JSON (Step 3) without any ephemeral UI state like active tabs.
public struct ProjectEntry: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    /// Standardized absolute path to the Procfile on disk.
    public let procfilePath: String

    public init(id: UUID = UUID(), procfilePath: String) {
        self.id = id
        self.procfilePath = URL(fileURLWithPath: procfilePath).standardizedFileURL.path
    }

    public var procfileURL: URL {
        URL(fileURLWithPath: procfilePath)
    }

    public var fileName: String {
        procfileURL.lastPathComponent
    }

    public var workingDirectory: String {
        procfileURL.deletingLastPathComponent().path
    }

    /// Uses the parent folder name as the project heading.
    /// The exact filename (`Procfile`, `Procfile.dev`, etc.) remains available via `fileName`.
    public var displayName: String {
        let folderName = procfileURL.deletingLastPathComponent().lastPathComponent
        return folderName.isEmpty ? procfilePath : folderName
    }

    public var fileExists: Bool {
        FileManager.default.fileExists(atPath: procfilePath)
    }
}
