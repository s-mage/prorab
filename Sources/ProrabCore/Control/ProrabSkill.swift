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

    1. **Inspect before spawning.** Run `prorab status` before starting a dev server, worker, or file watcher (`rails s`, `bin/dev`, `foreman`, `sidekiq`, `tsc --watch`, `esbuild --watch`). `prorab status` includes PID, detected listening ports, and uptime. If Prorab manages the project, never use raw `kill`/`pkill` or spawn duplicate servers inside your own shell — control them through `prorab`.
    2. **Debug via Prorab logs.** Read clean, ANSI- and CR-stripped errors and logs with `prorab logs --errors` (all errors in the current project), `prorab logs <process> --errors`, or `prorab logs <process...> -n 100` instead of grepping raw terminals or restarting servers blindly.
    3. **Start, stop, and restart freely through Prorab.** Do not hesitate to run `prorab start`, `prorab stop`, `prorab restart`, or `prorab reload` whenever the task needs it (after updating `Gemfile`/`package.json`, running migrations, changing config/env, editing a `Procfile`, or starting a stopped stack). Use `prorab restart web tg --wait 5s` to restart multiple processes in parallel; `--wait` returns early as soon as processes report `sd_notify` `READY=1`, bind their ports, or report OSC 7501 readiness/errors.
    4. **Verify before finishing.** Run `prorab check --wait 3s` before concluding a task to verify there are no crashed processes (`EXITED[code]`), OSC 7501 `error`/`blocked` states, or OSC 9;4 error/pause states.
    5. **Respect human-attention prompts.** If a process reports `ALLOW`, `ASK`, `AUTH`, or `INPUT` (OSC 7501 `blocked` or PTY debugger/password mode), report the process name and prompt message to the user so they can approve or respond in Prorab.
    6. **Auto-launch when Prorab.app is closed.** `prorab start`, `prorab restart`, and `prorab reload` automatically launch `Prorab.app` in the background (without stealing window focus) and wait for its control socket; pass `--launch` on any other command (e.g., `prorab status --launch`) to do the same. Only fall back to ad-hoc shell workflows if launching `Prorab.app` itself fails with exit code `3` (e.g., `Prorab.app` is not installed).

    ## Wiring Status & Readiness Reporting in a Project

    Prorab runs on `libghostty-vt` and does not scrape stdout for tool-specific error strings. When setting up or improving a project's `Procfile` processes:

    1. **Check what is already reported first.** Run `prorab status --json` on the running stack before editing any code to see which processes already report `sdNotifyState` or `programStatus` natively (for example, Puma auto-enables `sd_notify` whenever `NOTIFY_SOCKET` is set). Only wire processes that are missing readiness or error reporting.
    2. **Name files after the protocols, not Prorab.** Name helpers, scripts, and initializers after the standards (`osc7501`, `sd_notify`), not `prorab` — these are standard protocols, not Prorab-specific adapters.
    3. **Keep `sd_notify` and `OSC 7501` separate with strict gating:**
       - **`sd_notify` (`NOTIFY_SOCKET`)** — daemon/server lifecycle only (`READY=1`, `STATUS=...`, `STOPPING=1`). Gate strictly on `NOTIFY_SOCKET` being set. Do not also emit `OSC 7501` on startup for processes that report readiness via `sd_notify`.
       - **`OSC 7501` (stdout escape sequence)** — build watcher progress (`working` → `done` / `error`) and runtime error/recovery reporting (`error` → `idle`). Gate strictly on stdout being a TTY (`process.stdout.isTTY` / `$stdout.tty?`), since Prorab attaches a PTY via `libghostty-vt`. Keep `OSC 7501` helpers in separate files from `sd_notify`.
    4. **OSC 7501 wire format and states:** `\\e]7501;state=<state>:app=<name>[:msg=<base64>]\\e\\\\` (`:msg=<base64>` is optional — omit it for `working`, `done`, and `idle`):
       - `working` — build or task in progress
       - `done` — finished build (watchers such as `esbuild`, `vite`, `bun`, `tsc`)
       - `idle` — daemon clearing a prior error (e.g. Rails after a clean request)
       - `error` — build or runtime failure (include base64 `msg`)
       - `blocked` — waiting on human input/approval
    5. **Verify with JSON status.** After wiring hooks, run `prorab reload --wait 5s` and inspect `sdNotifyState`, `sdNotifyStatus`, and `programStatus` in `prorab status --json` to confirm each process reports cleanly.
    6. **Login shell `PATH`.** If commands fail with "command not found" under Prorab, check that `PATH` setup (Homebrew, `mise activate --shims`, `rbenv`, etc.) lives in `~/.zprofile` or `~/.bash_profile`, since Prorab runs non-interactive login shells (`$SHELL -l -c`).

    ## Quick Command Reference

    All commands auto-match the project from your current working directory (override with `-p/--project <name|path>` or `-a/--all`; add `--json` for structured output; pass `--launch` / `--no-launch` to control background launching of `Prorab.app`):

    ```sh
    # 1. See what is running (with PID, listening port, uptime), errored, or waiting on input
    prorab status
    prorab status web tg
    prorab status --all

    # 2. Read captured errors or recent ANSI/CR-stripped log lines
    prorab logs --errors                     # all errors across the current project
    prorab logs js --errors                  # error excerpt for one process
    prorab logs web tg -n 50                 # recent logs for multiple processes
    prorab logs web --path                   # rolling log file path

    # 3. Start, stop, restart, or reload Procfile processes (auto-launches Prorab.app in background if closed)
    prorab start ./Procfile.dev --wait 5s    # registers Procfile if needed and starts it
    prorab restart web tg --wait 5s          # restarts multiple processes in parallel and returns early on readiness
    prorab restart ./Procfile.dev --wait 5s  # re-reads Procfile and restarts project
    prorab reload --wait 5s                  # re-reads Procfile for current project and restarts
    prorab stop worker tg                    # stops one or more processes

    # 4. Health check (exit 0 = healthy, exit 1 = error/crash/attention prompt)
    prorab check --wait 3s
    ```

    ## Control Socket & Agent Sandboxes

    `prorab` communicates with `Prorab.app` over a local `0600` Unix domain socket:

    - Default socket path: `~/Library/Application Support/Prorab/control.sock`
    - Rolling logs directory: `~/Library/Logs/Prorab/`
    - Override socket path: set `PRORAB_SOCKET=/path/to/control.sock` (honored by both `Prorab.app` and `prorab`) or pass `--socket <path>` to `prorab`.

    If `prorab` fails with `Permission denied connecting to Prorab control socket ... (errno 1)` inside a sandboxed agent shell, allowlist `~/Library/Application Support/Prorab/control.sock` in the sandbox configuration or configure `PRORAB_SOCKET` to a permitted directory.

    ## Exit Codes

    - `0` — Success (and healthy for `prorab check`)
    - `1` — Unhealthy process (`check`) or command failed
    - `2` — Invalid CLI arguments
    - `3` — `Prorab.app` is not running

    """
}
