# Prorab Plan

Incremental, always-runnable implementation plan for Prorab (native macOS SwiftUI + AppKit Foreman `Procfile` GUI powered by `libghostty-vt`).

> **How to use this file:** Work through one step at a time. At the end of every step, build and test so the app stays runnable and verifiable. Update checkboxes and the **Current Status** section as you go so work can resume cleanly across sessions.

## Current Status

- **Last updated:** 2026-12-23
- **Next step:** Ready to commit & tag **`v0.1.0`** (Step 13 packaging, universal builds, local installer, GitHub Release workflow, and install docs are in place).
- **Manual checkpoints requested by user:** after **Step 4** *(passed)* and after **Step 8** *(passed)*

## Environment & Versions (checked 2026-12-22)

| Component | Installed | Latest Known | Status |
| --- | --- | --- | --- |
| **Xcode** | `27.3` (`/Applications/Xcode.app`, `xcode-select` active) | `27.3` (Dec 14, 2026) | Up to date |
| **Swift** | `6.4.4` (via Xcode 27.3) | `6.4.4` | Up to date |
| **Zig** | `0.17.1` (`/opt/homebrew/bin/zig`) | `0.17.1` (Nov 2, 2026) | Up to date |
| **macOS** | `27.2.1` (`arm64`) | `27.3.1` (Dec 21, 2026) | Point update available (install via System Settings if desired) |

*(Note: verify `brew upgrade zig` later if Homebrew API access is needed; sandboxed `brew info` reported local `0.17.1` installed, matching ziglang.org's latest `0.17.1`.)*

## Architecture Summary

- **Package/App approach:** Pure Swift Package Manager (`Package.swift`) + `scripts/build-app.sh` that builds `build/Prorab.app` with `Info.plist` and ad-hoc signing (`codesign --force --sign -`). Avoids opaque `.xcodeproj`/`project.pbxproj` files so every file stays easy to read and review.
- **Separation of concerns:**
  - `ProrabCore` — pure Swift library + unit tests (no SwiftUI/AppKit): `Procfile` parsing, persistence store, process runtime, `libghostty-vt` wrapper, watcher detectors, rolling logs, `@Observable` state.
  - `ProrabApp` — thin SwiftUI shell + small AppKit islands (`TerminalNSView` + CoreText renderer + `NSEvent` keyboard/mouse bridge, `NSOpenPanel` picker).
- **Terminal engine:** `libghostty-vt` 1.0+ (stable C ABI, headless VT parser/grid/scrollback/`render_state`/`key_encoder`) — see [lib.ghostty.org/vt/](https://lib.ghostty.org/vt/). We own the PTY so raw bytes fan out cleanly to `libghostty-vt`, watcher error detectors, scroll offset tracking, and optional ANSI-stripped rolling logs.
- **Key constraints to remember:**
  - A real Unix PTY merges `stdout` and `stderr` (so `isatty()` stays true for `binding.irb` / `debug` / colors). Rely on exit codes + structured watcher output (`tsc`, `esbuild`) for reliable alerts; treat keyword matching as uncertain.
  - Four of five target tools (`sidekiq`, `anycable`, `tsc --watch`, `esbuild --watch`) do not write log files by default; `rails server` writes `log/development.log` but misses pre-boot crashes.
  - GUI apps do not inherit terminal `PATH`, so processes must launch via a fresh shell session (`bash` / configurable shell) in a dedicated process group (`setpgid`, killed via `killpg`).
  - Active pane layout is **ephemeral** (never persisted across app restarts).
- **Detailed design reference:** `.gemini/antigravity/brain/d07915c8-c259-4a75-83a1-8dbf42013aca/implementation_plan.md`

---

## Incremental Steps

### Step 1 — Draw a window
- [x] Create `Package.swift` with `ProrabCore` (library), `ProrabCoreTests` (test target), and `ProrabApp` (executable).
- [x] Create `scripts/build-app.sh` to build `build/Prorab.app` (with `Info.plist`, bundle ID, non-sandboxed entitlements, ad-hoc sign).
- [x] Render a basic macOS window (`NavigationSplitView` skeleton with compact sidebar and empty detail area, minimum usable window size, standard Quit/About menus).
- [x] **Verify:** `swift test` passes; `scripts/build-app.sh` builds `build/Prorab.app`; launching it opens the window cleanly.

### Step 2 — Button to add a file that opens a Finder window
- [x] Add `+ Add Procfile…` button in the sidebar footer (and toolbar/menu shortcut `Cmd+O`).
- [x] Open `NSOpenPanel` configured for files (allow selecting `Procfile`, `Procfile.dev`, etc., including dotfiles/extensionless files).
- [x] Append selected file(s) to in-memory `WorkspaceState` (deduplicate by standardized path) and display the project name (parent folder + filename if non-default) in the sidebar.
- [x] Add a `Remove` button/context action per saved file.
- [x] **Verify:** `swift test` passes; clicking `+ Add Procfile…` opens Finder dialog, adds the selected file to the sidebar, ignores duplicates/cancel, and allows removal.

### Step 3 — Save the file so you don't lose it on next app open
- [x] Add `SavedProjectsStore` in `ProrabCore` reading/writing `~/Library/Application Support/Prorab/projects.json` (human-readable JSON, atomic writes, configurable storage URL for unit tests).
- [x] Persist only project/Procfile references (never active pane selection).
- [x] Load saved entries automatically on app launch; handle missing/moved Procfiles gracefully with an inline warning indicator instead of crashing.
- [x] **Verify:** Unit tests cover round-trip save/load, duplicate handling, corrupt/missing file handling. Manual check: add a Procfile, quit app, relaunch, confirm it is still listed.

### Step 4 — Run button: process the file, put project name and tabs into the UI
> **Manual checkpoint:** Stop here and let the user inspect how the UI feels (density, naming, sidebar ergonomics, 30+ rows across ~6 projects).
- [x] Add `ProcfileParser` in `ProrabCore`:
  - Parse `name: command`, splitting on the **first** colon `:` only.
  - Ignore blank lines and `#` comment lines; trim whitespace; preserve order.
  - Report malformed lines (line number + content) without failing the whole file.
- [x] Add a `Run` button per project (and a `Run All` option or quick action) that parses the `Procfile` and populates the sidebar with the project group header and one compact tab row per line.
- [x] Clicking a tab selects it and shows its name, parsed command, working directory, and placeholder detail pane (ready for terminal view in Step 5).
- [x] Show inline parse error banner/row if a Procfile has malformed lines or cannot be read.
- [x] **Verify (automated):** 10/10 `swift test` unit tests pass and `scripts/build-app.sh` builds & signs `build/Prorab.app`.
- [x] **Manual checkpoint:** Add real Procfile(s), relaunch to confirm persistence, click Run, and verify project names, dense tab rows, and selection feel right.

### Step 5 — Add terminal integration (actually run the commands)
- [x] Fetch and pin latest `libghostty-vt` 1.x `.xcframework` from `https://release.files.ghostty.org/libghostty-vt/<VERSION>/` and verify `SHA256SUMS` (`1.1.0`, `scripts/fetch-libghostty.sh`).
- [x] Wire `GhosttyVt` binary target + `CProrabPty` into `Package.swift` and `scripts/build-app.sh` (static library, no dynamic embedding needed).
- [x] Add `PtySession` in `ProrabCore` (`openpty`, `fork`, `setsid`, `TIOCSCTTY`, fresh login shell launch, `cwd` = Procfile directory, async read loop, serialized write, `TIOCSWINSZ` resize, process-group kill).
- [x] Add `GhosttyTerminalEngine` wrapper around `libghostty-vt` C API (thread-safe feed, `render_state` snapshot, `key_encoder`, bracketed paste, selection formatter, DSR/DA replies, scrollback offset).
- [x] Add `TerminalNSView` (`NSViewRepresentable` + CoreText monospace grid renderer + `NSEvent` keyboard/scroll/selection/copy-paste).
- [x] Wire Step 4's `Run` button to actually spawn each process in its own PTY and display the selected tab's interactive terminal.
- [x] Ensure app termination (`applicationWillTerminate`) kills all spawned process groups cleanly.
- [x] **Verify:** 19/19 `swift test` unit + integration tests pass (including interactive stdin/stdout PTY round-trip, zero-orphan process-group kill, truecolor ANSI rendering, scrollback, selection copy, DSR replies) and `scripts/build-app.sh` builds & signs `build/Prorab.app`.

### Step 6 — Stop / Restart buttons per tab
- [x] Implement graceful group stop in `PtySession` (`SIGINT` → wait → `SIGTERM` → wait → `SIGKILL` via `killpg`) and exit-code capture via `waitpid`.
- [x] Add Stop and Restart (spawns a brand-new shell session) controls on each tab row (always-visible icons + context menu) and in the active pane header.
- [x] **Verify:** Unit tests cover process-group stop (including child subprocesses), clean user stop (`.stopped` vs unexpected `.exited(code)`), and single-tab restart.

### Step 7 — Stop / Restart buttons per project
- [x] Project header shows only the applicable controls: **Play** when stopped, or **Stop** + unified **Reload & Restart** (re-reads `Procfile` from disk, stops removed processes, updates changed ones, starts new ones, and restarts all in fresh shells) when running.
- [x] Remove Project lives in the project context menu (with Undo banner) rather than taking a header button slot.
- [x] **Verify:** Automated lifecycle test verifies editing a Procfile on disk, unified Reload & Restart, Stop Project (preserving tabs/scrollback), and clean process group termination.

### Step 8 — Detection of running / exit / compilation failed in the main UI
> **Manual checkpoint:** Stop here and let the user inspect status clarity and error detection on real Rails / `tsc` / `esbuild` projects.
- [x] Implement unified `ProcessStatus` (`stopped`, `stopping`, `running`, `needsAttention(kind:)`, `programError`, `buildError(count:)`, `exited(code:)`) plus low-confidence `hasWarning`.
- [x] Add `AnsiStripper` and `ProcessOutputAnalyzer` with:
  - `tsc --watch` detector (`Found 0 errors.` vs `Found N errors?.`, capturing error block across screen clears).
  - `esbuild --watch` detector (`[watch] build finished` vs `✘ [ERROR]` / error count).
  - Generic uncertain warning heuristic + crash tail buffer (flag only, no spammy notifications).
- [x] Implement **OSC 7501 (Program Status Protocol)** ([spec](https://mitchellh.com/writing/program-status-osc7501)) via `libghostty-vt` (`GHOSTTY_TERMINAL_OPT_PROGRAM_STATUS` + `GHOSTTY_TERMINAL_OPT_SEMANTIC_PROMPT`):
  - Automatic capability query reply (`ESC ] 7501 ; ? ST` -> `states=idle,working,done,blocked,error:kinds=permission,question,auth`) through `write_pty`.
  - Spec-compliant `ProgramStatusStore`: per-`id` full replacement, hierarchical `clear` subtrees, ancestor `app` inheritance, 256-record LRU cap, Unicode BiDi/invisible-char sanitization, priority aggregation (`blocked > error > working > done > idle`), lifecycle cleanup on exit/prompt start (preserving `done`/`error`), and acknowledging `done` on pane focus.
  - Surface `blocked` (`ALLOW` / `ASK` / `AUTH` / `INPUT`), `error` (`ERR` + `lastErrorExcerpt` for `Cmd+Shift+C`), `working` progress (`%`), `done`, and sanitized live status messages in the sidebar and pane header; include `blocked` and `error` in `Cmd+E` (`Jump to Next Error or Prompt`).
- [x] Add compact status dots and monospace badges in sidebar rows and active pane header (`EXITED[code]`, `ERR[n]`, `ALLOW`/`ASK`/`AUTH`/`INPUT`; no `SCROLL[n]` badge — status dot suffices for running processes), plus pressing `Enter` on an active exited/stopped terminal restarts it.
- [x] Apply Boring Tomorrow light color scheme (full 256-color palette, cursor, and selection colors translated from WezTerm TOML to `libghostty-vt`).
- [x] Add bounded ANSI-stripped rolling log writer (`~/Library/Logs/Prorab/<project>/<process>.log`, 5 MB cap) with "Copy Log Path" / "Copy Error" actions for LLM debugging.
- [x] **Verify (automated):** `swift test` unit + integration tests pass and `scripts/build-app.sh` builds & signs `build/Prorab.app`.
- [x] **Manual checkpoint:** Inspect live status indicators, Stop/Start/Reload controls, Enter-to-restart, Boring Tomorrow colors, error detection, and Copy Error / Copy Log Path on real projects.

### Step 9 — Multiple active terminals layout
- [x] Implement ephemeral active slot list in `WorkspaceState` (never saved between sessions):
  - Click process tab → replace focused active slot (or focus if already active, or open sole pane if none active).
  - `Cmd+Click` (or context menu "Open in Split") → append pane alongside currently active panes.
  - Click project header → instantly toggle showing/hiding all processes in that project as active panes (`Cmd+Click` appends; double-click starts all processes and opens their panes).
  - `×` on active pane → deactivate (hide without killing process).
- [x] Pre-load all saved Procfiles on app launch (and on add) without starting processes so every process tab is immediately listed in the sidebar.
- [x] Build adaptive multi-pane grid layout (`TerminalGridLayout`: `1` full, `2` split, `3` 2+1, `4` 2×2, `5` 3+2, `6` 3×2, scrollable with minimum readable pane size `360×220` on narrower/shorter windows).
- [x] Unify top bar (`32 pt`) on the same line as macOS traffic lights with native titlebar drag + double-click zoom, icon-only pane actions, unified 12 pt header typography, and keyboard-focus-accurate active pane indicator.
- [x] **Verify:** Unit + integration tests in `MultiPaneLayoutTests` verify grid shapes, narrow-window clamping/scrolling, Cmd+Click append, slot replacement, project open, non-destructive hide, and ephemeral restart behavior; `build/Prorab.app` built & signed.

### Keyboard Shortcuts & Polish (completed)
- [x] Review all hover effects across the app and remove unnecessary hover boxes/highlights; apply UI audit fixes (spacing over cards, fixed-order context menus with dimmed unavailable items, right-aligned sidebar actions, deduplicated project header prefixes).
- [x] Add native macOS keyboard shortcuts:
  - **Panes & navigation:** `Cmd+W` close focused pane (replaces window close), `Cmd+Option+W` close project panes, `Cmd+Shift+W` close all panes, `Cmd+]` / `Cmd+[` next/previous pane, `Cmd+1`…`Cmd+8` focus pane N, `Cmd+9` focus last pane, `Cmd+E` jump to next error or prompt, `Cmd+B` toggle sidebar.
  - **3-tier process lifecycle:** `Cmd+R` / `Cmd+.` start/restart or stop focused process; `Cmd+Option+R` / `Cmd+Option+.` reload & restart or stop focused project; `Cmd+Shift+R` / `Cmd+Shift+.` start all or stop all projects.
  - **Terminal & diagnostics:** `Cmd+F` / `Cmd+G` / `Cmd+Shift+G` find in scrollback (next/previous), `Cmd+K` clear terminal (mode-preserving), `Cmd+Up` / `Cmd+Down` scroll to top/bottom, `Cmd+A` / `Cmd+C` / `Cmd+V` select/copy/paste, `Cmd+=` / `Cmd+-` / `Cmd+0` zoom terminal font, `Cmd+Shift+C` copy last error, `Cmd+Option+C` copy log path, `Cmd+O` add Procfile, `Cmd+Z` undo remove project, `Enter` start/restart stopped or exited tab.

### Step 10 — Local Control API (Unix Domain Socket inside `Prorab.app`)
- [x] Add a lightweight newline-delimited JSON control server in `ProrabCore` listening on a user-only (`0600`) Unix domain socket at `~/Library/Application Support/Prorab/control.sock` (no TCP ports, zero port collisions, automatic stale-socket cleanup on launch and unlink on quit).
- [x] Expose read + lifecycle operations backed directly by `WorkspaceState`:
  - `status`: returns all projects (or filtered by working directory / project name) with each process's name, command, `ProcessStatus`, `hasWarning`, OSC 7501 `programStatus` (`state`, `kind`, `progress`, `app`, `title`, `message`), `lastErrorExcerpt`, and `logFilePath`.
  - `logs`: returns last `N` lines of a process's ANSI-stripped rolling log (or its `lastErrorExcerpt` / log path).
  - `start` / `stop` / `restart` / `reload`: controls a single process, a whole project, or all projects, and optionally registers a `Procfile` path on the fly (`start <path>` / `restart <path>`) if not yet added, with optional bounded `wait` so callers can wait for a watcher build cycle or immediate boot failure to settle.
- [x] **Verify:** Unit + integration tests in `ControlServerTests` connect over a temporary Unix socket, query status (including `ERR[n]` and OSC 7501 `blocked`/`error`), read logs, register-and-start/restart a Procfile path, and run start/stop/restart/reload end-to-end.

### Step 11 — `prorab` CLI (for both humans and LLMs)
- [x] Add a `prorab` executable target (`ProrabCLI`) in `Package.swift` and bundle/install helper (`Prorab.app/Contents/MacOS/prorab` + `scripts/install-cli.sh` symlink helper for `~/.local/bin/prorab` or custom directory).
- [x] Auto-detect the target project from the caller's current working directory (`cwd` matching a registered project root or subdirectory), with `--project <name>` and `--all` overrides.
- [x] Commands (compact, token-efficient text by default; `--json` for structured output):
  - `prorab status [--project <name> | --all] [--json]` — shows what is running, stopped, errored (`ERR[n]`, `EXITED[code]`), or waiting on human input (`ALLOW`/`ASK`/`AUTH`/`INPUT`), plus OSC 7501 messages and log paths.
  - `prorab logs <process> [--project <name>] [--lines N] [--errors] [--path]` — tails recent ANSI-stripped output or prints the latest captured error excerpt without grepping raw terminals or restarting servers.
  - `prorab start [<process> | <procfile-path> | --all] [--project <name>] [--wait <seconds>]` and `prorab restart [<process> | <procfile-path> | --all] [--project <name>] [--wait <seconds>]` — lets agents or humans start/restart a process or project, or pass a `Procfile` path to register and run/restart it in one command; plus `prorab stop [<process> | --all]` and `prorab reload [--project <name>]`.
  - `prorab check [--project <name> | --all] [--wait <seconds>] [--json]` — verification command that exits `0` when all running/managed processes are healthy, or exits non-zero with a concise failure/attention summary (designed both for agents checking their work before finishing and for agent `Stop` / completion hooks).
- [x] Clear, actionable error when `Prorab.app` is not running (exit code `3` + message; never silently spawns orphan background servers outside the GUI).
- [x] **Verify:** Automated CLI integration tests (`ProrabCLITests`) exercise `status`, `logs`, `start <path>`, `restart <path>`, `reload`, `check` exit codes, `cwd` auto-detection, and `--json` output against a live test `ControlServer`.

### Step 12 — Portable Agent Skill & Harness Integration
- [x] Author a portable agent skill at `skills/prorab/SKILL.md` (compatible with Antigravity, Claude Code, Codex, Cursor, Gemini CLI, etc.) teaching LLMs:
  1. **Inspect first:** Run `prorab status` before starting any dev server, worker, or watcher (`rails s`, `sidekiq`, `tsc --watch`, `esbuild --watch`) — never kill or spawn duplicate processes inside the agent's own shell when Prorab already manages them.
  2. **Debug via Prorab:** Use `prorab logs <proc> --errors` / `--lines N` to inspect build errors or crashes.
  3. **Manage lifecycle cleanly:** Use `prorab restart <proc> --wait`, `prorab reload`, or `prorab start <Procfile>` after dependency updates (`Gemfile`, `package.json`), migrations, or `Procfile` edits.
  4. **Verify before finishing:** Run `prorab check` before concluding a task so watcher compilation errors, crashes, or OSC 7501 `blocked`/`error` prompts are caught immediately.
- [x] Add `prorab skill [--install [dir]]` helper (verified byte-for-byte against `skills/prorab/SKILL.md`, also bundled in `Prorab.app/Contents/Resources/SKILL.md`) + concise `AGENTS.md` / Claude Code `Stop`-hook recipe (`prorab check` at turn end) in `docs/agent-integration.md`.
- [x] **Verify:** Automated dry-run test exercises the skill workflow against `examples/osc7501-demo/Procfile` (`start ./Procfile`, `logs error --errors`, `check` exit code `1` -> `stop` -> `check` exit code `0`); **44/44 tests passing** and `build/Prorab.app` rebuilt & signed.

### Step 13 — Packaging, Installation & v0.1.0 Release
- [x] Rename codebase, bundle, CLI, paths/identifiers, skill, and docs to **Prorab** (`Prorab.app`, `prorab`).
- [x] Add custom Constructivist logo (`assets/logo.svg`, `assets/icon.svg`), generate `assets/AppIcon.icns`, and add clean single-pane empty state.
- [x] Support universal (`arm64` + `x86_64`) release builds in `scripts/build-app.sh` (ad-hoc signed, `VERSION` override).
- [x] Add one-command local installer (`scripts/install.sh`) installing `/Applications/Prorab.app`, CLI symlink on `PATH`, and portable agent `SKILL.md`.
- [x] Add release packaging (`scripts/release.sh` producing `.dmg` with `/Applications` drag-and-drop link, `.zip`, and `SHA256SUMS`) + GitHub Actions release workflow (`.github/workflows/release.yml` on `v*` tags).
- [x] Update `README.md` with clear install instructions (including macOS Gatekeeper `xattr -dr com.apple.quarantine` note for ad-hoc signed releases) and bump version to `0.1.0`.
- [ ] Run local release verification (`./scripts/release.sh v0.1.0`), commit, and push tag `v0.1.0`.

### Later (after Step 13)
- [x] **Find in terminal scrollback (`Cmd+F`)** — native `libghostty-vt` `GhosttySearch` (`search.h`) with inline non-modal find bar (`Cmd+F` / `Cmd+G` / `Cmd+Shift+G`, `Enter` / `Shift+Enter`, `Esc`), match count, automatic scroll-to-match across scrollback and soft-wrapped lines, and active/inactive match highlights in `TerminalNSView`.
- [ ] **Configurable starter shell & profile** — choose shell and an optional startup RC script (e.g. `~/.bashrc-foreman`) sourced before launching Procfile commands so version/env managers like `mise` handle Ruby/Node versions and `.env` cleanly without re-implementing `.env` parsing.
- [ ] **Light/dark appearance & macOS accessibility modes** — respect system dark/light appearance, Increase Contrast, Reduce Motion, and configurable terminal color themes (Boring Tomorrow light default, dark preset, WezTerm/Ghostty theme file import).
- [ ] **Lightweight runtime info in CLI** — expose process uptime (and optionally RSS memory / listening port) in `prorab status` / `--json`.
- [ ] Settings window (shell path, starter profile/RC file, font family/size, color theme, scrollback limit, Option-as-Meta, log cap).
- [ ] Stress test: 6 projects, 30+ processes (Rails server, Sidekiq, AnyCable, `tsc --watch`, `esbuild --watch` JS/CSS).
- [ ] `docs/architecture.md` reviewer guide with curated links to Apple, `libghostty-vt`, and POSIX docs.
- [ ] *(Deferred — needs UX design)* `MenuBarExtra` health indicator & `UNUserNotificationCenter` notifications: must not flicker or spam while an LLM is actively editing/restarting code. Avoid a lazy settings toggle — explore smarter signals instead (e.g. settling/debounce windows over rapid rebuilds, quiet periods after CLI-driven restarts/checks, or alerting only on persistent unresolved failures and OSC 7501 human-attention prompts).

---

## Documentation & Learning Map

- `libghostty-vt`: [lib.ghostty.org/vt/](https://lib.ghostty.org/vt/) · Releases: `https://release.files.ghostty.org/libghostty-vt/<VERSION>/` · Repo: [github.com/ghostty-org/ghostty](https://github.com/ghostty-org/ghostty)
- OSC 7501 Program Status Protocol: [mitchellh.com/writing/program-status-osc7501](https://mitchellh.com/writing/program-status-osc7501) · Spec: [superlogical.com/rex/docs/build/program-status](https://www.superlogical.com/rex/docs/build/program-status)
- Inspiration: [github.com/ursm/zellij-foreman](https://github.com/ursm/zellij-foreman)
- Apple docs: [NavigationSplitView](https://developer.apple.com/documentation/swiftui/navigationsplitview) · [MenuBarExtra](https://developer.apple.com/documentation/swiftui/menubarextra) · [UNUserNotificationCenter](https://developer.apple.com/documentation/usernotifications/unusernotificationcenter) · plus searchable APIs `NSViewRepresentable`, `@Observable`, `NSOpenPanel`, `NSView`, `NSPasteboard`, `CTFont`/`CTLine`
- POSIX `man` pages: `man 3 openpty`, `man 2 fork`, `man 2 setpgid`, `man 4 tty`, `man 2 waitpid`, `man 2 killpg`
