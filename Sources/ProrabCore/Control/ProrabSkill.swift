import Foundation

/// Portable coding-agent skill (`SKILL.md`) embedded into `prorab` so users can print or install it
/// without needing a repository checkout. Verified in unit tests against `skills/prorab/SKILL.md`.
public enum ProrabSkill {
    public static var defaultInstallDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".agents", isDirectory: true)
            .appendingPathComponent("skills", isDirectory: true)
            .appendingPathComponent("prorab", isDirectory: true)
    }

    public static func install(into directory: URL = defaultInstallDirectory) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let targetFile = directory.appendingPathComponent("SKILL.md", isDirectory: false)
        try markdown.write(to: targetFile, atomically: true, encoding: .utf8)
        return targetFile
    }

    public static let markdown = """
    ---
    name: prorab
    description: Inspect, tail logs for, restart, and health-check Procfile dev processes managed by Prorab (Rails server, Sidekiq, AnyCable, tsc --watch, esbuild --watch, etc.). Use before starting/killing dev servers, after dependency/migration/Procfile changes, when debugging build or runtime errors, and before finishing a task.
    ---

    # Prorab Process Manager (`prorab` CLI)

    Use the `prorab` CLI whenever working in a project whose development processes (`Procfile`, `Procfile.dev`, etc.) are managed by **Prorab.app**.

    ## Core Rules

    1. **Inspect before spawning.** Run `prorab status` before starting a dev server, worker, or file watcher (`rails s`, `bin/dev`, `foreman`, `sidekiq`, `tsc --watch`, `esbuild --watch`). If Prorab already manages it, **do not** kill it or spawn a duplicate copy inside your own shell.
    2. **Debug via Prorab logs.** Read ANSI-stripped errors and logs with `prorab logs <process> --errors` or `prorab logs <process> -n 100` instead of grepping raw terminals or restarting servers blindly.
    3. **Restart cleanly after changes.** After updating dependencies (`Gemfile`, `package.json`), running migrations, changing environment/config, or editing a `Procfile`, restart through Prorab (`prorab restart <process> --wait 5s` or `prorab reload --wait 5s`).
    4. **Verify before finishing.** Run `prorab check --wait 3s` before concluding a task to verify there are no watcher compilation errors (`ERR[n]`), crashed processes (`EXITED[code]`), or OSC 7501 `error`/`blocked` states.
    5. **Respect human-attention prompts.** If a process reports `ALLOW`, `ASK`, `AUTH`, or `INPUT` (OSC 7501 `blocked`), report the process name and prompt message to the user so they can approve or respond in Prorab.
    6. **Graceful fallback.** If `prorab` exits with code `3` (`Prorab.app is not running`), fall back to normal project workflows — never start `Prorab.app` unexpectedly unless the user asked.

    ## Quick Command Reference

    All commands auto-match the project from your current working directory (override with `-p/--project <name|path>` or `-a/--all`; add `--json` for structured output):

    ```sh
    # 1. See what is running, errored, or waiting on input
    prorab status
    prorab status --all

    # 2. Read last captured error or recent ANSI-stripped log lines
    prorab logs js --errors
    prorab logs web -n 100
    prorab logs web --path

    # 3. Start, stop, restart, or reload Procfile processes
    prorab start ./Procfile.dev --wait 5s    # registers Procfile if needed and starts it
    prorab restart web --wait 5s             # restarts one process and waits briefly to settle
    prorab restart ./Procfile.dev --wait 5s  # re-reads Procfile and restarts project
    prorab reload --wait 5s                  # re-reads Procfile for current project and restarts
    prorab stop worker

    # 4. Health check (exit 0 = healthy, exit 1 = error/crash/attention prompt)
    prorab check --wait 3s
    ```

    ## Exit Codes

    - `0` — Success (and healthy for `prorab check`)
    - `1` — Unhealthy process (`check`) or command failed
    - `2` — Invalid CLI arguments
    - `3` — `Prorab.app` is not running

    """
}
