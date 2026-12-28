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

    @Test("Detects tsc --watch error transitions and clean recovery across screen clears")
    func detectsTypeScriptWatchLifecycle() {
        var analyzer = ProcessOutputAnalyzer(command: "yarn tsc --noEmit --watch")
        #expect(analyzer.watcherKind == .typescript)

        // Initial clean build
        let boot = AnsiStripper.strip("""
        \u{1B}[2J\u{1B}[3J\u{1B}[H[5:10:01 PM] Starting compilation in watch mode...

        [5:10:03 PM] Found 0 errors. Watching for file changes.
        """)
        let u1 = analyzer.processPlainText(boot + "\n")
        #expect(u1.buildErrorCount == 0)
        #expect(u1.lastErrorExcerpt == nil)

        // File change introduces 2 TypeScript errors
        let broken = AnsiStripper.strip("""
        \u{1B}[2J\u{1B}[3J\u{1B}[H[5:11:12 PM] File change detected. Starting incremental compilation...

        app/javascript/pages/Home.tsx(14,7): error TS2322: Type 'number' is not assignable to type 'string'.
        app/javascript/pages/Home.tsx(28,3): error TS2304: Cannot find name 'missingVar'.

        [5:11:13 PM] Found 2 errors. Watching for file changes.
        """)
        let u2 = analyzer.processPlainText(broken + "\n")
        #expect(u2.buildErrorCount == 2)
        #expect(u2.lastErrorExcerpt?.contains("TS2322") == true)
        #expect(u2.lastErrorExcerpt?.contains("TS2304") == true)

        // Fix errors -> clean build recovers
        let fixed = """
        [5:12:00 PM] File change detected. Starting incremental compilation...

        [5:12:01 PM] Found 0 errors. Watching for file changes.
        """
        let u3 = analyzer.processPlainText(fixed + "\n")
        #expect(u3.buildErrorCount == 0)
        #expect(u3.lastErrorExcerpt == nil)
    }

    @Test("Detects esbuild --watch JS/CSS build failures and recovery")
    func detectsEsbuildWatchLifecycle() {
        var analyzer = ProcessOutputAnalyzer(command: "yarn build:css --watch")
        #expect(analyzer.watcherKind == .esbuild)

        let failure = """
        [watch] build started (change: "app/assets/stylesheets/application.css")
        ✘ [ERROR] Unexpected "}"

            app/assets/stylesheets/application.css:42:0:
              42 │ }
                 ╵ ^

        1 error
        [watch] build finished, watching for changes...
        """
        let u1 = analyzer.processPlainText(failure + "\n")
        #expect(u1.buildErrorCount == 1)
        #expect(u1.lastErrorExcerpt?.contains("Unexpected") == true)

        let recovery = """
        [watch] build started (change: "app/assets/stylesheets/application.css")
        [watch] build finished, watching for changes...
        """
        let u2 = analyzer.processPlainText(recovery + "\n")
        #expect(u2.buildErrorCount == 0)
        #expect(u2.lastErrorExcerpt == nil)
    }

    @Test("Flags generic Rails/Sidekiq errors and preserves tail excerpt on crash")
    func genericHeuristicAndCrashTail() {
        var analyzer = ProcessOutputAnalyzer(command: "bin/rails server -p 3000")
        #expect(analyzer.watcherKind == .generic)

        let output = """
        => Booting Puma
        => Rails 8.0.1 application starting in development
        Exiting
        /gems/puma/binder.rb:342:in `add_tcp_listener': Address already in use - bind(2) for "127.0.0.1" port 3000 (Errno::EADDRINUSE)
        """
        let u = analyzer.processPlainText(output + "\n")
        #expect(u.buildErrorCount == nil)
        #expect(u.hasWarning == true)

        let excerpt = analyzer.flushForUnexpectedExit()
        #expect(excerpt?.contains("Address already in use") == true)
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

    @Test("ProcessOutputAnalyzer tracks isBuilding and readiness across watchers and servers")
    func tracksBuildingAndReadinessSignals() {
        var tsc = ProcessOutputAnalyzer(command: "yarn tsc --noEmit --watch")
        let u1 = tsc.processPlainText("[5:10:01 PM] Starting compilation in watch mode...\n")
        #expect(u1.isBuilding == true)
        #expect(u1.hasReportedReady == false)

        let u2 = tsc.processPlainText("[5:10:03 PM] Found 0 errors. Watching for file changes.\n")
        #expect(u2.isBuilding == false)
        #expect(u2.hasReportedReady == true)

        let u3 = tsc.processPlainText("[5:11:00 PM] File change detected. Starting incremental compilation...\n")
        #expect(u3.isBuilding == true)
        #expect(u3.hasReportedReady == false)

        var puma = ProcessOutputAnalyzer(command: "bin/rails server")
        let p1 = puma.processPlainText("=> Booting Puma\n")
        #expect(p1.hasReportedReady == false)

        let p2 = puma.processPlainText("* Listening on http://127.0.0.1:3000\n")
        #expect(p2.hasReportedReady == true)

        var failedServer = ProcessOutputAnalyzer(command: "bin/rails server")
        let f1 = failedServer.processPlainText("Error listening on 127.0.0.1:3000: Address already in use\n")
        #expect(f1.hasWarning == true)
        #expect(f1.hasReportedReady == false)
    }
}
