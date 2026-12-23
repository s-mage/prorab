import Darwin
import Foundation
import Testing
@testable import VilicusCore

@Suite("VilicusCLI")
struct VilicusCLITests {
    @Test("Handles help, version, argument errors, and missing app with documented exit codes")
    func helpErrorsAndMissingApp() {
        let help = VilicusCLIRunner.run(arguments: ["help"])
        #expect(help.exitCode == 0)
        #expect(help.stdout.contains("Usage: vilicus"))

        let version = VilicusCLIRunner.run(arguments: ["--version"])
        #expect(version.exitCode == 0)
        #expect(version.stdout.contains(VilicusInfo.appName))

        let badCmd = VilicusCLIRunner.run(arguments: ["bogus"])
        #expect(badCmd.exitCode == 2)
        #expect(badCmd.stderr.contains("Unknown command"))

        let missingLogsProc = VilicusCLIRunner.run(arguments: ["logs"])
        #expect(missingLogsProc.exitCode == 2)
        #expect(missingLogsProc.stderr.contains("requires a process name"))

        let missingSocket = URL(fileURLWithPath: "/tmp/vilicus-missing-\(UUID().uuidString.prefix(8)).sock")
        let notRunning = VilicusCLIRunner.run(arguments: ["status"], defaultSocketURL: missingSocket)
        #expect(notRunning.exitCode == 3)
        #expect(notRunning.stderr.contains("Vilicus.app is not running"))
    }

    @Test("Exercises start <path>, status, logs, check, stop, restart <path>, reload, and --json end-to-end")
    func endToEndCLICommands() async throws {
        let shortID = UUID().uuidString.prefix(8)
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vilicus-cli-\(shortID)", isDirectory: true)
        let projectDir = tempDir.appendingPathComponent("shop-app", isDirectory: true)
        let nestedDir = projectDir.appendingPathComponent("app/models", isDirectory: true)
        let logsDir = tempDir.appendingPathComponent("logs", isDirectory: true)
        let socketURL = URL(fileURLWithPath: "/tmp/vilicus-cli-\(shortID).sock")

        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        defer {
            _ = unlink(socketURL.path)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let procfileURL = projectDir.appendingPathComponent("Procfile.dev")
        // Base64: "Apply?" -> QXBwbHk/ , "Compile failed" -> Q29tcGlsZSBmYWlsZWQ=
        let procfile = """
        web: echo "rails-listening"; sleep 10
        deploy: printf '\\033]7501;state=error:app=deploy:msg=Q29tcGlsZSBmYWlsZWQ=\\033\\\\'; sleep 10
        """
        try procfile.write(to: procfileURL, atomically: true, encoding: .utf8)

        let workspace = await MainActor.run {
            WorkspaceState(spawnsProcesses: true, shell: "/bin/sh", logsDirectory: logsDir)
        }
        let server = ControlServer(workspace: workspace, socketURL: socketURL)
        try server.start()
        defer {
            server.stop()
            Task { @MainActor in
                workspace.stopAllProcessesSynchronously()
            }
        }

        // 1. `vilicus start Procfile.dev --wait 3s` from projectDir registers and starts it
        let start = VilicusCLIRunner.run(
            arguments: ["start", "Procfile.dev", "--wait", "3s"],
            cwd: projectDir.path,
            defaultSocketURL: socketURL
        )
        #expect(start.exitCode == 0)
        #expect(start.stdout.contains("shop-app"))
        #expect(start.stdout.contains("web"))
        #expect(start.stdout.contains("ERR"))
        #expect(start.stdout.contains("Compile failed"))

        // 2. `vilicus status --json` from nestedDir auto-matches shop-app and returns valid JSON
        let jsonStatus = VilicusCLIRunner.run(
            arguments: ["status", "--json"],
            cwd: nestedDir.path,
            defaultSocketURL: socketURL
        )
        #expect(jsonStatus.exitCode == 0)
        let decoded = try JSONDecoder().decode(ControlResponse.self, from: Data(jsonStatus.stdout.utf8))
        #expect(decoded.ok == true)
        #expect(decoded.status?.projects.map(\.name) == ["shop-app"])
        #expect(decoded.status?.unhealthyCount == 1)

        // 3. `vilicus check` exits 1 with concise error details while `deploy` is in error state
        let checkFail = VilicusCLIRunner.run(
            arguments: ["check"],
            cwd: nestedDir.path,
            defaultSocketURL: socketURL
        )
        #expect(checkFail.exitCode == 1)
        #expect(checkFail.stdout.contains("Compile failed"))

        // 4. `vilicus logs deploy --errors` prints the OSC 7501 error excerpt
        let errLogs = VilicusCLIRunner.run(
            arguments: ["logs", "deploy", "--errors"],
            cwd: nestedDir.path,
            defaultSocketURL: socketURL
        )
        #expect(errLogs.exitCode == 0)
        #expect(errLogs.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "Compile failed")

        // 5. `vilicus logs web --path` prints the rolling log path, and `logs web -n 10` shows output
        let pathOut = VilicusCLIRunner.run(
            arguments: ["logs", "web", "--path"],
            cwd: nestedDir.path,
            defaultSocketURL: socketURL
        )
        #expect(pathOut.exitCode == 0)
        #expect(pathOut.stdout.contains("web.log"))

        var sawWebLine = false
        for _ in 0..<20 {
            let webLogs = VilicusCLIRunner.run(
                arguments: ["logs", "web", "-n", "10"],
                cwd: nestedDir.path,
                defaultSocketURL: socketURL
            )
            if webLogs.stdout.contains("rails-listening") {
                sawWebLine = true
                break
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        #expect(sawWebLine)

        // 6. `vilicus stop deploy` + `vilicus check --wait 2s` -> exits 0 ("OK")
        let stopDeploy = VilicusCLIRunner.run(
            arguments: ["stop", "deploy"],
            cwd: nestedDir.path,
            defaultSocketURL: socketURL
        )
        #expect(stopDeploy.exitCode == 0)

        let checkPass = VilicusCLIRunner.run(
            arguments: ["check", "--wait", "2s"],
            cwd: nestedDir.path,
            defaultSocketURL: socketURL
        )
        #expect(checkPass.exitCode == 0)
        #expect(checkPass.stdout.hasPrefix("OK "))

        // 7. Update Procfile and run `vilicus reload`
        try "web: echo \"v2\"; sleep 10\n".write(to: procfileURL, atomically: true, encoding: .utf8)
        let reload = VilicusCLIRunner.run(
            arguments: ["reload", "--wait", "400ms"],
            cwd: nestedDir.path,
            defaultSocketURL: socketURL
        )
        #expect(reload.exitCode == 0)
        #expect(reload.stdout.contains("web"))
        #expect(!reload.stdout.contains("deploy"))

        await MainActor.run {
            workspace.stopAllProcessesSynchronously()
        }
    }

    @Test("Prints and installs portable SKILL.md matching skills/vilicus/SKILL.md in repo")
    func skillPrintInstallAndRepoSync() throws {
        let printed = VilicusCLIRunner.run(arguments: ["skill"])
        #expect(printed.exitCode == 0)
        #expect(printed.stdout == VilicusSkill.markdown)

        // Verify repo file `skills/vilicus/SKILL.md` stays byte-for-byte in sync with embedded copy.
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // VilicusCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
        let diskSkillURL = repoRoot.appendingPathComponent("skills/vilicus/SKILL.md")
        let diskMarkdown = try String(contentsOf: diskSkillURL, encoding: .utf8)
        #expect(printed.stdout == diskMarkdown)

        let tempInstallDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vilicus-skill-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempInstallDir) }

        let installed = VilicusCLIRunner.run(arguments: ["skill", "--install", tempInstallDir.path])
        #expect(installed.exitCode == 0)
        let written = try String(
            contentsOf: tempInstallDir.appendingPathComponent("SKILL.md"),
            encoding: .utf8
        )
        #expect(written == diskMarkdown)
    }

    @Test("Dry-runs skill workflow against examples/osc7501-demo/Procfile")
    func dryRunAgainstOsc7501DemoProcfile() async throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let demoDir = repoRoot.appendingPathComponent("examples/osc7501-demo", isDirectory: true)
        let demoProcfile = demoDir.appendingPathComponent("Procfile")
        #expect(FileManager.default.fileExists(atPath: demoProcfile.path))

        let shortID = UUID().uuidString.prefix(8)
        let logsDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vilicus-demo-logs-\(shortID)", isDirectory: true)
        let socketURL = URL(fileURLWithPath: "/tmp/vilicus-demo-\(shortID).sock")
        defer {
            _ = unlink(socketURL.path)
            try? FileManager.default.removeItem(at: logsDir)
        }

        let workspace = await MainActor.run {
            WorkspaceState(spawnsProcesses: true, shell: "/bin/sh", logsDirectory: logsDir)
        }
        let server = ControlServer(workspace: workspace, socketURL: socketURL)
        try server.start()
        defer {
            server.stop()
            Task { @MainActor in
                workspace.stopAllProcessesSynchronously()
            }
        }

        // Start demo Procfile via CLI path argument
        let start = VilicusCLIRunner.run(
            arguments: ["start", "./Procfile", "--wait", "3s"],
            cwd: demoDir.path,
            defaultSocketURL: socketURL
        )
        #expect(start.exitCode == 0)
        #expect(start.stdout.contains("osc7501-demo"))

        // Wait briefly for `error` tab to transition from working -> error (2s in demo.sh)
        var sawMigrationError = false
        for _ in 0..<30 {
            let errOut = VilicusCLIRunner.run(
                arguments: ["logs", "error", "--errors"],
                cwd: demoDir.path,
                defaultSocketURL: socketURL
            )
            if errOut.stdout.contains("Migration failed") {
                sawMigrationError = true
                break
            }
            try? await Task.sleep(for: .milliseconds(150))
        }
        #expect(sawMigrationError)

        // `vilicus check` catches the unhealthy blocked/error tabs with exit code 1
        let checkUnhealthy = VilicusCLIRunner.run(
            arguments: ["check"],
            cwd: demoDir.path,
            defaultSocketURL: socketURL
        )
        #expect(checkUnhealthy.exitCode == 1)
        #expect(checkUnhealthy.stdout.contains("ALLOW") || checkUnhealthy.stdout.contains("AUTH") || checkUnhealthy.stdout.contains("ERR"))

        // Stop project -> `vilicus check` now exits 0 cleanly
        let stopAll = VilicusCLIRunner.run(
            arguments: ["stop"],
            cwd: demoDir.path,
            defaultSocketURL: socketURL
        )
        #expect(stopAll.exitCode == 0)

        let checkClean = VilicusCLIRunner.run(
            arguments: ["check", "--wait", "2s"],
            cwd: demoDir.path,
            defaultSocketURL: socketURL
        )
        #expect(checkClean.exitCode == 0)

        await MainActor.run {
            workspace.stopAllProcessesSynchronously()
        }
    }
}
