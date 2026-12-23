import Foundation

/// Portable coding-agent skill (`SKILL.md`) embedded into `vilicus` so users can print or install it
/// without needing a repository checkout. Verified in unit tests against `skills/vilicus/SKILL.md`.
public enum VilicusSkill {
    public static var defaultInstallDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".agents", isDirectory: true)
            .appendingPathComponent("skills", isDirectory: true)
            .appendingPathComponent("vilicus", isDirectory: true)
    }

    public static func install(into directory: URL = defaultInstallDirectory) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let targetFile = directory.appendingPathComponent("SKILL.md", isDirectory: false)
        try markdown.write(to: targetFile, atomically: true, encoding: .utf8)
        return targetFile
    }

    public static let markdown = """
    ---
    name: vilicus
    description: Inspect, tail logs for, restart, and health-check Procfile dev processes managed by Vilicus (Rails server, Sidekiq, AnyCable, tsc --watch, esbuild --watch, etc.). Use before starting/killing dev servers, after dependency/migration/Procfile changes, when debugging build or runtime errors, and before finishing a task.
    ---

    # Vilicus Process Manager (`vilicus` CLI)

    Use the `vilicus` CLI whenever working in a project whose development processes (`Procfile`, `Procfile.dev`, etc.) are managed by **Vilicus.app**.

    ## Core Rules

    1. **Inspect before spawning.** Run `vilicus status` before starting a dev server, worker, or file watcher (`rails s`, `bin/dev`, `foreman`, `sidekiq`, `tsc --watch`, `esbuild --watch`). If Vilicus already manages it, **do not** kill it or spawn a duplicate copy inside your own shell.
    2. **Debug via Vilicus logs.** Read ANSI-stripped errors and logs with `vilicus logs <process> --errors` or `vilicus logs <process> -n 100` instead of grepping raw terminals or restarting servers blindly.
    3. **Restart cleanly after changes.** After updating dependencies (`Gemfile`, `package.json`), running migrations, changing environment/config, or editing a `Procfile`, restart through Vilicus (`vilicus restart <process> --wait 5s` or `vilicus reload --wait 5s`).
    4. **Verify before finishing.** Run `vilicus check --wait 3s` before concluding a task to verify there are no watcher compilation errors (`ERR[n]`), crashed processes (`EXITED[code]`), or OSC 7501 `error`/`blocked` states.
    5. **Respect human-attention prompts.** If a process reports `ALLOW`, `ASK`, `AUTH`, or `INPUT` (OSC 7501 `blocked`), report the process name and prompt message to the user so they can approve or respond in Vilicus.
    6. **Graceful fallback.** If `vilicus` exits with code `3` (`Vilicus.app is not running`), fall back to normal project workflows — never start `Vilicus.app` unexpectedly unless the user asked.

    ## Quick Command Reference

    All commands auto-match the project from your current working directory (override with `-p/--project <name|path>` or `-a/--all`; add `--json` for structured output):

    ```sh
    # 1. See what is running, errored, or waiting on input
    vilicus status
    vilicus status --all

    # 2. Read last captured error or recent ANSI-stripped log lines
    vilicus logs js --errors
    vilicus logs web -n 100
    vilicus logs web --path

    # 3. Start, stop, restart, or reload Procfile processes
    vilicus start ./Procfile.dev --wait 5s    # registers Procfile if needed and starts it
    vilicus restart web --wait 5s             # restarts one process and waits briefly to settle
    vilicus restart ./Procfile.dev --wait 5s  # re-reads Procfile and restarts project
    vilicus reload --wait 5s                  # re-reads Procfile for current project and restarts
    vilicus stop worker

    # 4. Health check (exit 0 = healthy, exit 1 = error/crash/attention prompt)
    vilicus check --wait 3s
    ```

    ## Exit Codes

    - `0` — Success (and healthy for `vilicus check`)
    - `1` — Unhealthy process (`check`) or command failed
    - `2` — Invalid CLI arguments
    - `3` — `Vilicus.app` is not running

    """
}
