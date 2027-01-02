import Darwin
import Foundation
import Testing
@testable import ProrabCore

@Suite("ProrabCLI")
struct ProrabCLITests {
    @Test("Handles help, version, argument errors, and missing app with documented exit codes")
    func helpErrorsAndMissingApp() {
        let help = ProrabCLIRunner.run(arguments: ["help"])
        #expect(help.exitCode == 0)
        #expect(help.stdout.contains("Usage: prorab"))

        let version = ProrabCLIRunner.run(arguments: ["--version"])
        #expect(version.exitCode == 0)
        #expect(version.stdout.contains(ProrabInfo.appName))

        let badCmd = ProrabCLIRunner.run(arguments: ["bogus"])
        #expect(badCmd.exitCode == 2)
        #expect(badCmd.stderr.contains("Unknown command"))

        let missingLogsProc = ProrabCLIRunner.run(arguments: ["logs"])
        #expect(missingLogsProc.exitCode == 2)
        #expect(missingLogsProc.stderr.contains("requires a process name"))

        let missingSocket = URL(fileURLWithPath: "/tmp/prorab-missing-\(UUID().uuidString.prefix(8)).sock")
        let notRunning = ProrabCLIRunner.run(arguments: ["status"], defaultSocketURL: missingSocket)
        #expect(notRunning.exitCode == 3)
        #expect(notRunning.stderr.contains("Prorab.app is not running"))
    }

    @Test("Exercises start <path>, status, logs, check, stop, restart <path>, reload, and --json end-to-end")
    func endToEndCLICommands() async throws {
        let shortID = UUID().uuidString.prefix(8)
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("prorab-cli-\(shortID)", isDirectory: true)
        let projectDir = tempDir.appendingPathComponent("shop-app", isDirectory: true)
        let nestedDir = projectDir.appendingPathComponent("app/models", isDirectory: true)
        let logsDir = tempDir.appendingPathComponent("logs", isDirectory: true)
        let socketURL = URL(fileURLWithPath: "/tmp/prorab-cli-\(shortID).sock")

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

        // 1. `prorab start Procfile.dev --wait 3s` from projectDir registers and starts it
        let start = ProrabCLIRunner.run(
            arguments: ["start", "Procfile.dev", "--wait", "3s"],
            cwd: projectDir.path,
            defaultSocketURL: socketURL
        )
        #expect(start.exitCode == 0)
        #expect(start.stdout.contains("shop-app"))
        #expect(start.stdout.contains("web"))
        #expect(start.stdout.contains("ERR"))
        #expect(start.stdout.contains("Compile failed"))

        // 2. `prorab status --json` from nestedDir auto-matches shop-app and returns valid JSON
        let jsonStatus = ProrabCLIRunner.run(
            arguments: ["status", "--json"],
            cwd: nestedDir.path,
            defaultSocketURL: socketURL
        )
        #expect(jsonStatus.exitCode == 0)
        let decoded = try JSONDecoder().decode(ControlResponse.self, from: Data(jsonStatus.stdout.utf8))
        #expect(decoded.ok == true)
        #expect(decoded.status?.projects.map(\.name) == ["shop-app"])
        #expect(decoded.status?.unhealthyCount == 1)

        // 3. `prorab check` exits 1 with concise error details while `deploy` is in error state
        let checkFail = ProrabCLIRunner.run(
            arguments: ["check"],
            cwd: nestedDir.path,
            defaultSocketURL: socketURL
        )
        #expect(checkFail.exitCode == 1)
        #expect(checkFail.stdout.contains("Compile failed"))

        // 4. `prorab logs deploy --errors` prints the OSC 7501 error excerpt
        let errLogs = ProrabCLIRunner.run(
            arguments: ["logs", "deploy", "--errors"],
            cwd: nestedDir.path,
            defaultSocketURL: socketURL
        )
        #expect(errLogs.exitCode == 0)
        #expect(errLogs.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "Compile failed")

        // 5. `prorab logs web --path` prints the rolling log path, and `logs web -n 10` shows output
        let pathOut = ProrabCLIRunner.run(
            arguments: ["logs", "web", "--path"],
            cwd: nestedDir.path,
            defaultSocketURL: socketURL
        )
        #expect(pathOut.exitCode == 0)
        #expect(pathOut.stdout.contains("web.log"))

        var sawWebLine = false
        for _ in 0..<20 {
            let webLogs = ProrabCLIRunner.run(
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

        // 6. `prorab stop deploy` + `prorab check --wait 2s` -> exits 0 ("OK")
        let stopDeploy = ProrabCLIRunner.run(
            arguments: ["stop", "deploy"],
            cwd: nestedDir.path,
            defaultSocketURL: socketURL
        )
        #expect(stopDeploy.exitCode == 0)

        let checkPass = ProrabCLIRunner.run(
            arguments: ["check", "--wait", "2s"],
            cwd: nestedDir.path,
            defaultSocketURL: socketURL
        )
        #expect(checkPass.exitCode == 0)
        #expect(checkPass.stdout.hasPrefix("OK "))

        // 7. Update Procfile and run `prorab reload`
        try "web: echo \"v2\"; sleep 10\n".write(to: procfileURL, atomically: true, encoding: .utf8)
        let reload = ProrabCLIRunner.run(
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

    @Test("Prints and installs portable SKILL.md matching skills/prorab/SKILL.md in repo")
    func skillPrintInstallAndRepoSync() throws {
        let printed = ProrabCLIRunner.run(arguments: ["skill"])
        #expect(printed.exitCode == 0)
        #expect(printed.stdout == ProrabSkill.markdown)

        // Verify repo file `skills/prorab/SKILL.md` stays byte-for-byte in sync with embedded copy.
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // ProrabCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
        let diskSkillURL = repoRoot.appendingPathComponent("skills/prorab/SKILL.md")
        let diskMarkdown = try String(contentsOf: diskSkillURL, encoding: .utf8)
        #expect(printed.stdout == diskMarkdown)

        let tempInstallDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("prorab-skill-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempInstallDir) }

        let installed = ProrabCLIRunner.run(arguments: ["skill", "--install", tempInstallDir.path])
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
            .appendingPathComponent("prorab-demo-logs-\(shortID)", isDirectory: true)
        let socketURL = URL(fileURLWithPath: "/tmp/prorab-demo-\(shortID).sock")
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
        let start = ProrabCLIRunner.run(
            arguments: ["start", "./Procfile", "--wait", "3s"],
            cwd: demoDir.path,
            defaultSocketURL: socketURL
        )
        #expect(start.exitCode == 0)
        #expect(start.stdout.contains("osc7501-demo"))

        // Wait briefly for `error` tab to transition from working -> error (2s in demo.sh)
        var sawMigrationError = false
        for _ in 0..<30 {
            let errOut = ProrabCLIRunner.run(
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

        // `prorab check` catches the unhealthy blocked/error tabs with exit code 1
        let checkUnhealthy = ProrabCLIRunner.run(
            arguments: ["check"],
            cwd: demoDir.path,
            defaultSocketURL: socketURL
        )
        #expect(checkUnhealthy.exitCode == 1)
        #expect(checkUnhealthy.stdout.contains("ALLOW") || checkUnhealthy.stdout.contains("AUTH") || checkUnhealthy.stdout.contains("ERR"))

        // Stop project -> `prorab check` now exits 0 cleanly
        let stopAll = ProrabCLIRunner.run(
            arguments: ["stop"],
            cwd: demoDir.path,
            defaultSocketURL: socketURL
        )
        #expect(stopAll.exitCode == 0)

        let checkClean = ProrabCLIRunner.run(
            arguments: ["check", "--wait", "2s"],
            cwd: demoDir.path,
            defaultSocketURL: socketURL
        )
        #expect(checkClean.exitCode == 0)

        await MainActor.run {
            workspace.stopAllProcessesSynchronously()
        }
    }

    @Test("Supports multi-process restart/stop/logs, project-wide logs --errors, rich status, readiness wait, and clean CR-free logs")
    func multiProcessRichStatusReadinessAndCleanLogs() async throws {
        let shortID = UUID().uuidString.prefix(8)
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("prorab-multi-\(shortID)", isDirectory: true)
        let projectDir = tempDir.appendingPathComponent("multi-app", isDirectory: true)
        let logsDir = tempDir.appendingPathComponent("logs", isDirectory: true)
        let socketURL = URL(fileURLWithPath: "/tmp/prorab-multi-\(shortID).sock")

        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
        defer {
            _ = unlink(socketURL.path)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let serverPy = projectDir.appendingPathComponent("server.py")
        try """
        import socket, time
        s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        s.bind(('127.0.0.1', 0))
        s.listen(1)
        port = s.getsockname()[1]
        print(f'* Listening on http://127.0.0.1:{port}', flush=True)
        print('progress 10%\\rprogress 100%', flush=True)
        time.sleep(20)
        """.write(to: serverPy, atomically: true, encoding: .utf8)

        let procfileURL = projectDir.appendingPathComponent("Procfile.dev")
        // Base64: "Web err" -> V2ViIGVycg== , "Worker err" -> V29ya2VyIGVycg==
        let procfile = """
        web: python3 server.py
        tg: printf '\\033]7501;state=done:app=tg\\033\\\\'; echo "Starting processing"; sleep 20
        js: printf '\\033]7501;state=done:app=js\\033\\\\'; sleep 20
        bad1: printf '\\033]7501;state=error:app=bad1:msg=V2ViIGVycg==\\033\\\\'; sleep 20
        bad2: printf '\\033]7501;state=error:app=bad2:msg=V29ya2VyIGVycg==\\033\\\\'; sleep 20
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

        // Start project
        let start = ProrabCLIRunner.run(
            arguments: ["start", "Procfile.dev", "--wait", "4s"],
            cwd: projectDir.path,
            defaultSocketURL: socketURL
        )
        #expect(start.exitCode == 0)

        // Wait briefly for web to bind its listening port
        var webPidBefore: Int32?
        var tgPidBefore: Int32?
        var detectedPort: Int?
        for _ in 0..<30 {
            let statusJSON = ProrabCLIRunner.run(
                arguments: ["status", "web", "tg", "--json"],
                cwd: projectDir.path,
                defaultSocketURL: socketURL
            )
            if statusJSON.exitCode == 0,
               let decoded = try? JSONDecoder().decode(ControlResponse.self, from: Data(statusJSON.stdout.utf8)),
               let procs = decoded.status?.projects.first?.processes
            {
                let web = procs.first(where: { $0.name == "web" })
                let tg = procs.first(where: { $0.name == "tg" })
                if let wPid = web?.pid, let tPid = tg?.pid, let port = web?.listeningPorts?.first {
                    webPidBefore = wPid
                    tgPidBefore = tPid
                    detectedPort = port
                    break
                }
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        let initialWebPid = try #require(webPidBefore)
        let initialTgPid = try #require(tgPidBefore)
        let boundPort = try #require(detectedPort)

        // Rich status text output includes pid=, :<port>, and up <duration>
        let richStatus = ProrabCLIRunner.run(
            arguments: ["status", "web", "tg"],
            cwd: projectDir.path,
            defaultSocketURL: socketURL
        )
        #expect(richStatus.exitCode == 0)
        #expect(richStatus.stdout.contains("pid=\(initialWebPid)"))
        #expect(richStatus.stdout.contains(":\(boundPort)"))
        #expect(richStatus.stdout.contains("up "))
        #expect(richStatus.stdout.contains("pid=\(initialTgPid)"))
        #expect(!richStatus.stdout.contains("bad1"))

        // Multi-process parallel restart with --wait 8s returns early on readiness (far faster than 8s!)
        let restartStart = Date()
        let multiRestart = ProrabCLIRunner.run(
            arguments: ["restart", "web", "tg", "--wait", "8s", "--json"],
            cwd: projectDir.path,
            defaultSocketURL: socketURL
        )
        let restartElapsed = Date().timeIntervalSince(restartStart)
        #expect(multiRestart.exitCode == 0)
        #expect(restartElapsed < 5.0)

        let restartedDecoded = try JSONDecoder().decode(ControlResponse.self, from: Data(multiRestart.stdout.utf8))
        let restartedProcs = restartedDecoded.status?.projects.first?.processes ?? []
        #expect(restartedProcs.map(\.name) == ["web", "tg"])
        let newWebPid = try #require(restartedProcs.first(where: { $0.name == "web" })?.pid)
        let newTgPid = try #require(restartedProcs.first(where: { $0.name == "tg" })?.pid)
        #expect(newWebPid != initialWebPid)
        #expect(newTgPid != initialTgPid)

        // Logs have zero raw \r characters and multi-process logs dumps both with headers
        let multiLogs = ProrabCLIRunner.run(
            arguments: ["logs", "web", "tg", "-n", "20"],
            cwd: projectDir.path,
            defaultSocketURL: socketURL
        )
        #expect(multiLogs.exitCode == 0)
        #expect(!multiLogs.stdout.utf8.contains(0x0D))
        #expect(multiLogs.stdout.contains("==> multi-app/web <=="))
        #expect(multiLogs.stdout.contains("==> multi-app/tg <=="))
        #expect(multiLogs.stdout.contains("Starting processing"))

        // Project-wide `prorab logs --errors` (no process name) dumps errors from both bad1 and bad2
        var sawBothErrors = false
        for _ in 0..<20 {
            let allErrors = ProrabCLIRunner.run(
                arguments: ["logs", "--errors"],
                cwd: projectDir.path,
                defaultSocketURL: socketURL
            )
            if allErrors.exitCode == 0
                && allErrors.stdout.contains("==> multi-app/bad1 <==")
                && allErrors.stdout.contains("Web err")
                && allErrors.stdout.contains("==> multi-app/bad2 <==")
                && allErrors.stdout.contains("Worker err")
                && !allErrors.stdout.contains("==> multi-app/web <==")
            {
                sawBothErrors = true
                break
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        #expect(sawBothErrors)

        // Multi-process stop stops both bad1 and bad2 in one call -> project-wide logs --errors now clean
        let multiStop = ProrabCLIRunner.run(
            arguments: ["stop", "bad1", "bad2"],
            cwd: projectDir.path,
            defaultSocketURL: socketURL
        )
        #expect(multiStop.exitCode == 0)

        let cleanCheck = ProrabCLIRunner.run(
            arguments: ["check", "--wait", "2s"],
            cwd: projectDir.path,
            defaultSocketURL: socketURL
        )
        #expect(cleanCheck.exitCode == 0)

        let noErrors = ProrabCLIRunner.run(
            arguments: ["logs", "--errors"],
            cwd: projectDir.path,
            defaultSocketURL: socketURL
        )
        #expect(noErrors.exitCode == 0)
        #expect(noErrors.stdout.contains("(no errors recorded)"))

        await MainActor.run {
            workspace.stopAllProcessesSynchronously()
        }
    }

    @Test("Resolves PRORAB_SOCKET env override, formats uptime, and sanitizes CR lines")
    func socketEnvUptimeAndSanitizeHelpers() {
        let envSocket = ControlSocketPath.resolvedURL(arguments: [], environment: ["PRORAB_SOCKET": "/tmp/custom-prorab.sock"])
        #expect(envSocket.path == "/tmp/custom-prorab.sock")

        let argSocket = ControlSocketPath.resolvedURL(
            arguments: ["ProrabApp", "--background", "--socket", "/tmp/arg-prorab.sock"],
            environment: ["PRORAB_SOCKET": "/tmp/custom-prorab.sock"]
        )
        #expect(argSocket.path == "/tmp/arg-prorab.sock")

        let defaultResolved = ControlSocketPath.resolvedURL(arguments: [], environment: [:])
        #expect(defaultResolved == ControlSocketPath.defaultURL)

        let bundleURL = ProrabCLIRunner.enclosingAppBundleURL(
            executablePath: "/Applications/Prorab.app/Contents/MacOS/prorab"
        )
        #expect(bundleURL?.path == "/Applications/Prorab.app")
        #expect(ProrabCLIRunner.enclosingAppBundleURL(executablePath: "/usr/local/bin/prorab") == nil)

        #expect(ProrabCLIRunner.formatUptime(0) == "0s")
        #expect(ProrabCLIRunner.formatUptime(45) == "45s")
        #expect(ProrabCLIRunner.formatUptime(240) == "4m")
        #expect(ProrabCLIRunner.formatUptime(7_200) == "2h")
        #expect(ProrabCLIRunner.formatUptime(8_100) == "2h15m")
        #expect(ProrabCLIRunner.formatUptime(93_600) == "1d2h")

        #expect(ControlServer.sanitizeLine("hello\r") == "hello")
        #expect(ControlServer.sanitizeLine("10%\r50%\r100%\r") == "100%")
        #expect(ControlServer.sanitizeMultilineText("a\r\nb\r\n") == "a\nb\n")
    }

    @Test("Auto-launches Prorab.app on start/restart/reload, supports --launch and --no-launch")
    func autoLaunchAndLaunchFlags() async throws {
        let shortID = UUID().uuidString.prefix(8)
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("prorab-launch-\(shortID)", isDirectory: true)
        let projectDir = tempDir.appendingPathComponent("launch-app", isDirectory: true)
        let logsDir = tempDir.appendingPathComponent("logs", isDirectory: true)
        let socketURL = URL(fileURLWithPath: "/tmp/prorab-launch-\(shortID).sock")

        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
        defer {
            _ = unlink(socketURL.path)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let procfileURL = projectDir.appendingPathComponent("Procfile.dev")
        try "web: echo '* Listening on http://127.0.0.1:3000'; sleep 10\n"
            .write(to: procfileURL, atomically: true, encoding: .utf8)

        // Conflicting flags -> exit 2
        let conflict = ProrabCLIRunner.run(
            arguments: ["status", "--launch", "--no-launch"],
            defaultSocketURL: socketURL
        )
        #expect(conflict.exitCode == 2)

        final class LaunchCounter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func increment() {
                lock.lock()
                value += 1
                lock.unlock()
            }
            var count: Int {
                lock.lock()
                defer { lock.unlock() }
                return value
            }
        }

        // `status` without `--launch` does NOT launch and exits 3
        let statusCounter = LaunchCounter()
        let plainStatus = ProrabCLIRunner.run(
            arguments: ["status"],
            cwd: projectDir.path,
            defaultSocketURL: socketURL,
            appLauncher: { _ in statusCounter.increment() },
            launchTimeoutSeconds: 0.5
        )
        #expect(plainStatus.exitCode == 3)
        #expect(statusCounter.count == 0)

        // `start --no-launch` does NOT launch and exits 3
        let noLaunchCounter = LaunchCounter()
        let noLaunchStart = ProrabCLIRunner.run(
            arguments: ["start", "Procfile.dev", "--no-launch"],
            cwd: projectDir.path,
            defaultSocketURL: socketURL,
            appLauncher: { _ in noLaunchCounter.increment() },
            launchTimeoutSeconds: 0.5
        )
        #expect(noLaunchStart.exitCode == 3)
        #expect(noLaunchCounter.count == 0)

        // `start Procfile.dev --wait 3s` auto-launches when socket is absent and waits for it to bind
        let workspace = await MainActor.run {
            WorkspaceState(spawnsProcesses: true, shell: "/bin/sh", logsDirectory: logsDir)
        }
        let server = ControlServer(workspace: workspace, socketURL: socketURL)
        defer {
            server.stop()
            Task { @MainActor in
                workspace.stopAllProcessesSynchronously()
            }
        }

        let startCounter = LaunchCounter()
        let autoStart = ProrabCLIRunner.run(
            arguments: ["start", "Procfile.dev", "--wait", "3s"],
            cwd: projectDir.path,
            defaultSocketURL: socketURL,
            appLauncher: { _ in
                startCounter.increment()
                DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(150)) {
                    try? server.start()
                }
            },
            launchTimeoutSeconds: 3.0
        )
        #expect(startCounter.count == 1)
        #expect(autoStart.exitCode == 0)
        #expect(autoStart.stdout.contains("launch-app"))
        #expect(autoStart.stdout.contains("web"))

        // Stop server and verify `status --launch` launches and succeeds
        server.stop()
        let statusLaunchCounter = LaunchCounter()
        let launchedStatus = ProrabCLIRunner.run(
            arguments: ["status", "--launch"],
            cwd: projectDir.path,
            defaultSocketURL: socketURL,
            appLauncher: { _ in
                statusLaunchCounter.increment()
                DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(150)) {
                    try? server.start()
                }
            },
            launchTimeoutSeconds: 3.0
        )
        #expect(statusLaunchCounter.count == 1)
        #expect(launchedStatus.exitCode == 0)
        #expect(launchedStatus.stdout.contains("launch-app"))

        await MainActor.run {
            workspace.stopAllProcessesSynchronously()
        }
    }
}
