import Foundation
import Testing
@testable import ProrabCore

@Suite("ProcessDetectionAndLogs")
struct ProcessDetectionTests {
    @Test("AnsiStripper removes CSI, OSC, and split escape sequences cleanly")
    func stripsSplitAnsiSequences() {
        var stripper = AnsiStripper()

        let chunk1 = Data("\u{1B}[1;31mERR".utf8)
        let chunk2 = Data("OR\u{1B}[0m \u{1B}]0;title".utf8)
        let chunk3 = Data("\u{07}ok\r\n".utf8)

        let combined = stripper.strip(chunk1) + stripper.strip(chunk2) + stripper.strip(chunk3)
        #expect(combined == "ERROR ok\r\n")
    }

    @Test("ProcessOutputAnalyzer preserves crash tail, handles carriage returns, and resets cleanly")
    func preservesCrashTailAndResets() {
        var analyzer = ProcessOutputAnalyzer()

        analyzer.processPlainText("boot line 1\r\nprogress 10%\rprogress 100%\r\n\n")
        analyzer.processPlainText("fatal: something broke")

        let excerpt = analyzer.flushForUnexpectedExit()
        #expect(excerpt == "boot line 1\nprogress 100%\nfatal: something broke")

        analyzer.reset()
        #expect(analyzer.flushForUnexpectedExit() == nil)
    }

    @Test("ProcessOutputAnalyzer caps crash tail to the last 20 non-empty lines")
    func capsCrashTailToTwentyLines() {
        var analyzer = ProcessOutputAnalyzer()
        for i in 1...35 {
            analyzer.processPlainText("line-\(i)\n")
        }

        let excerpt = analyzer.flushForUnexpectedExit()
        let lines = excerpt?.split(separator: "\n").map(String.init) ?? []
        #expect(lines.count == 20)
        #expect(lines.first == "line-16")
        #expect(lines.last == "line-35")
    }

    @Test("RollingLogWriter creates log file and compacts when exceeding cap")
    func rollingLogCompacts() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("prorab-logs-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let writer = RollingLogWriter(
            projectName: "my app/dev",
            processName: "web:3000",
            baseDirectory: dir,
            maxBytes: 4_096
        )
        writer.startNewSession(command: "bin/rails s")

        for i in 1...200 {
            writer.append("log-line-\(i)-abcdefghijklmnopqrstuvwxyz0123456789\n")
        }
        writer.flushSynchronously()

        let data = try Data(contentsOf: writer.fileURL)
        #expect(data.count <= 4_096)

        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains("log-line-200-"))
        #expect(!text.contains("log-line-1-"))
    }

    @Test("RollingLogWriter strips CRLF across chunk boundaries and bare CR progress redraws")
    func rollingLogStripsCarriageReturns() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("prorab-cr-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let writer = RollingLogWriter(projectName: "demo", processName: "web", baseDirectory: dir)
        writer.startNewSession(command: "bin/rails s")
        // Split \r\n across two chunks, plus inline \r\n and bare \r spinner updates.
        writer.append("line-one\r")
        writer.append("\nline-two\r\n10%\r50%\r100%\r\n")
        writer.flushSynchronously()

        let text = try String(contentsOf: writer.fileURL, encoding: .utf8)
        #expect(!text.utf8.contains(0x0D))
        #expect(text.contains("line-one\nline-two\n10%\n50%\n100%\n"))
    }
}
