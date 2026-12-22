import Dispatch
import Foundation

/// Writes ANSI-stripped process output to a bounded rolling plain-text log file on disk so
/// humans and coding agents can inspect recent output without parsing VT escape codes.
///
/// Default location: `~/Library/Logs/Vilicus/<project>/<process>.log` (5 MB rolling cap).
public final class RollingLogWriter: @unchecked Sendable {
    public let fileURL: URL
    public let maxBytes: Int

    private let ioQueue = DispatchQueue(label: "local.vilicus.logwriter", qos: .utility)
    private var fileHandle: FileHandle?
    private var currentSize: Int = 0

    public static var defaultLogsDirectory: URL {
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library", isDirectory: true)
        return library
            .appendingPathComponent("Logs", isDirectory: true)
            .appendingPathComponent("Vilicus", isDirectory: true)
    }

    public init(
        projectName: String,
        processName: String,
        baseDirectory: URL = RollingLogWriter.defaultLogsDirectory,
        maxBytes: Int = 5 * 1024 * 1024
    ) {
        self.maxBytes = max(4_096, maxBytes)
        let safeProject = Self.sanitizePathComponent(projectName)
        let safeProcess = Self.sanitizePathComponent(processName)
        self.fileURL = baseDirectory
            .appendingPathComponent(safeProject, isDirectory: true)
            .appendingPathComponent("\(safeProcess).log", isDirectory: false)
    }

    deinit {
        try? fileHandle?.close()
    }

    /// Truncates or creates the log file with a timestamped session header.
    public func startNewSession(command: String) {
        let header = "=== Vilicus session started (\(ISO8601DateFormatter().string(from: Date()))): \(command) ===\n"
        ioQueue.async { [weak self] in
            self?.resetFileSync(initialText: header)
        }
    }

    /// Appends plain text asynchronously on the utility I/O queue, compacting if over `maxBytes`.
    public func append(_ plainText: String) {
        guard !plainText.isEmpty else { return }
        let data = Data(plainText.utf8)
        ioQueue.async { [weak self] in
            self?.appendSync(data)
        }
    }

    /// Waits for all queued writes to hit disk (used in tests and clean shutdown).
    public func flushSynchronously() {
        ioQueue.sync {
            try? fileHandle?.synchronize()
        }
    }

    public func close() {
        ioQueue.async { [weak self] in
            try? self?.fileHandle?.close()
            self?.fileHandle = nil
        }
    }

    // MARK: - Private I/O (ioQueue only)

    private func resetFileSync(initialText: String) {
        try? fileHandle?.close()
        fileHandle = nil

        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let data = Data(initialText.utf8)
        try? data.write(to: fileURL, options: .atomic)
        currentSize = data.count

        fileHandle = try? FileHandle(forWritingTo: fileURL)
        _ = try? fileHandle?.seekToEnd()
    }

    private func appendSync(_ data: Data) {
        if fileHandle == nil {
            let dir = fileURL.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: fileURL.path) {
                FileManager.default.createFile(atPath: fileURL.path, contents: nil)
                currentSize = 0
            } else {
                let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
                currentSize = (attrs?[.size] as? Int) ?? 0
            }
            fileHandle = try? FileHandle(forWritingTo: fileURL)
            _ = try? fileHandle?.seekToEnd()
        }

        guard let handle = fileHandle else { return }
        do {
            try handle.write(contentsOf: data)
            currentSize += data.count
            if currentSize > maxBytes {
                compactSync()
            }
        } catch {
            // Keep process I/O unaffected if log disk write fails.
        }
    }

    /// Keeps the newest half of the log file (aligned to the next newline) so size stays <= `maxBytes`.
    private func compactSync() {
        try? fileHandle?.close()
        fileHandle = nil

        guard let existing = try? Data(contentsOf: fileURL) else { return }
        let keepTarget = max(1_024, maxBytes / 2)
        guard existing.count > keepTarget else {
            currentSize = existing.count
            fileHandle = try? FileHandle(forWritingTo: fileURL)
            _ = try? fileHandle?.seekToEnd()
            return
        }

        let sliceStart = existing.count - keepTarget
        var tail = existing.subdata(in: sliceStart..<existing.count)
        if let firstNewline = tail.firstIndex(of: 0x0A), firstNewline + 1 < tail.count {
            tail = tail.subdata(in: (firstNewline + 1)..<tail.count)
        }

        try? tail.write(to: fileURL, options: .atomic)
        currentSize = tail.count
        fileHandle = try? FileHandle(forWritingTo: fileURL)
        _ = try? fileHandle?.seekToEnd()
    }

    public static func sanitizePathComponent(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        let mapped = raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        let result = String(mapped).trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return result.isEmpty ? "unnamed" : result
    }
}
