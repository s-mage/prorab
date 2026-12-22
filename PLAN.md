# Vilicus Plan

Incremental, always-runnable implementation plan for Vilicus (native macOS SwiftUI + AppKit Foreman `Procfile` GUI powered by `libghostty-vt`).

> **How to use this file:** Work through one step at a time. At the end of every step, build and test so the app stays runnable and verifiable. Update checkboxes and the **Current Status** section as you go so work can resume cleanly across sessions.

## Current Status

- **Last updated:** 2026-12-22
- **Next step:** Manual checkpoint after Step 4 (then Step 5 — terminal integration)
- **Manual checkpoints requested by user:** after **Step 4** and after **Step 8**

## Environment & Versions (checked 2026-12-22)

| Component | Installed | Latest Known | Status |
| --- | --- | --- | --- |
| **Xcode** | `27.3` (`/Applications/Xcode.app`, `xcode-select` active) | `27.3` (Dec 14, 2026) | Up to date |
| **Swift** | `6.4.4` (via Xcode 27.3) | `6.4.4` | Up to date |
| **Zig** | `0.17.1` (`/opt/homebrew/bin/zig`) | `0.17.1` (Nov 2, 2026) | Up to date |
| **macOS** | `27.2.1` (`arm64`) | `27.3.1` (Dec 21, 2026) | Point update available (install via System Settings if desired) |

*(Note: verify `brew upgrade zig` later if Homebrew API access is needed; sandboxed `brew info` reported local `0.17.1` installed, matching ziglang.org's latest `0.17.1`.)*

## Architecture Summary

- **Package/App approach:** Pure Swift Package Manager (`Package.swift`) + `scripts/build-app.sh` that builds `build/Vilicus.app` with `Info.plist` and ad-hoc signing (`codesign --force --sign -`). Avoids opaque `.xcodeproj`/`project.pbxproj` files so every file stays easy to read and review.
- **Separation of concerns:**
  - `VilicusCore` — pure Swift library + unit tests (no SwiftUI/AppKit): `Procfile` parsing, persistence store, process runtime, `libghostty-vt` wrapper, watcher detectors, rolling logs, `@Observable` state.
  - `VilicusApp` — thin SwiftUI shell + small AppKit islands (`TerminalNSView` + CoreText renderer + `NSEvent` keyboard/mouse bridge, `NSOpenPanel` picker).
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
- [x] Create `Package.swift` with `VilicusCore` (library), `VilicusCoreTests` (test target), and `VilicusApp` (executable).
- [x] Create `scripts/build-app.sh` to build `build/Vilicus.app` (with `Info.plist`, bundle ID, non-sandboxed entitlements, ad-hoc sign).
- [x] Render a basic macOS window (`NavigationSplitView` skeleton with compact sidebar and empty detail area, minimum usable window size, standard Quit/About menus).
- [x] **Verify:** `swift test` passes; `scripts/build-app.sh` builds `build/Vilicus.app`; launching it opens the window cleanly.

### Step 2 — Button to add a file that opens a Finder window
- [x] Add `+ Add Procfile…` button in the sidebar footer (and toolbar/menu shortcut `Cmd+O`).
- [x] Open `NSOpenPanel` configured for files (allow selecting `Procfile`, `Procfile.dev`, etc., including dotfiles/extensionless files).
- [x] Append selected file(s) to in-memory `WorkspaceState` (deduplicate by standardized path) and display the project name (parent folder + filename if non-default) in the sidebar.
- [x] Add a `Remove` button/context action per saved file.
- [x] **Verify:** `swift test` passes; clicking `+ Add Procfile…` opens Finder dialog, adds the selected file to the sidebar, ignores duplicates/cancel, and allows removal.

### Step 3 — Save the file so you don't lose it on next app open
- [x] Add `SavedProjectsStore` in `VilicusCore` reading/writing `~/Library/Application Support/Vilicus/projects.json` (human-readable JSON, atomic writes, configurable storage URL for unit tests).
- [x] Persist only project/Procfile references (never active pane selection).
- [x] Load saved entries automatically on app launch; handle missing/moved Procfiles gracefully with an inline warning indicator instead of crashing.
- [x] **Verify:** Unit tests cover round-trip save/load, duplicate handling, corrupt/missing file handling. Manual check: add a Procfile, quit app, relaunch, confirm it is still listed.

### Step 4 — Run button: process the file, put project name and tabs into the UI
> **Manual checkpoint:** Stop here and let the user inspect how the UI feels (density, naming, sidebar ergonomics, 30+ rows across ~6 projects).
- [x] Add `ProcfileParser` in `VilicusCore`:
  - Parse `name: command`, splitting on the **first** colon `:` only.
  - Ignore blank lines and `#` comment lines; trim whitespace; preserve order.
  - Report malformed lines (line number + content) without failing the whole file.
- [x] Add a `Run` button per project (and a `Run All` option or quick action) that parses the `Procfile` and populates the sidebar with the project group header and one compact tab row per line.
- [x] Clicking a tab selects it and shows its name, parsed command, working directory, and placeholder detail pane (ready for terminal view in Step 5).
- [x] Show inline parse error banner/row if a Procfile has malformed lines or cannot be read.
- [x] **Verify (automated):** 10/10 `swift test` unit tests pass and `scripts/build-app.sh` builds & signs `build/Vilicus.app`.
- [ ] **Manual checkpoint:** Add real Procfile(s), relaunch to confirm persistence, click Run, and verify project names, dense tab rows, and selection feel right.

### Step 5 — Add terminal integration (actually run the commands)
- [ ] Fetch and pin latest `libghostty-vt` 1.x `.xcframework` from `https://release.files.ghostty.org/libghostty-vt/<VERSION>/` and verify `SHA256SUMS`.
- [ ] Wire `CGhosttyVT` into `Package.swift` and `scripts/build-app.sh` (embed/sign if dynamic).
- [ ] Add `PtySession` in `VilicusCore` (`openpty`, `fork`, `setpgid`, fresh shell launch, `cwd` = Procfile directory, async read loop, serialized write, `TIOCSWINSZ` resize).
- [ ] Add `GhosttyTerminal` wrapper around `libghostty-vt` C API (thread-safe feed, `render_state` snapshot, `key_encoder`, scrollback offset).
- [ ] Add `TerminalNSView` (`NSViewRepresentable` + CoreText monospace grid renderer + `NSEvent` keyboard/mouse/scroll/selection/copy-paste).
- [ ] Wire Step 4's `Run` button to actually spawn each process in its own PTY and display the selected tab's interactive terminal.
- [ ] Ensure app termination (`applicationWillTerminate`) kills all spawned process groups cleanly.
- [ ] **Verify:** Run a real `Procfile` including an interactive Ruby `binding.irb` breakpoint; type into it and resume; test scrollback, colors, resize, and clean quit with zero leftover processes.

### Step 6 — Stop / Restart buttons per tab
- [ ] Implement graceful group stop in `PtySession` (`SIGINT` → wait → `SIGTERM` → wait → `SIGKILL` via `killpg`) and exit-code capture via `waitpid`.
- [ ] Add Stop and Restart (spawns a brand-new shell session) controls on each tab row (hover/context menu) and in the active pane header.
- [ ] **Verify:** Unit test for process-group stop (including child subprocesses) and restart exit codes. Manual check: stop and restart individual processes with zero orphaned children / `EADDRINUSE`.

### Step 7 — Stop / Restart buttons per project
- [ ] Add Stop Project and Restart Project (fresh shell session per tab) controls on each project header.
- [ ] Add Full Reload (re-read `Procfile` from disk, stop removed processes, restart/start updated & new ones).
- [ ] **Verify:** Edit a Procfile on disk, trigger Full Reload / Restart Project / Stop Project, verify old process groups exit cleanly and new tabs start.

### Step 8 — Detection of running / exit / compilation failed in the main UI
> **Manual checkpoint:** Stop here and let the user inspect status clarity and error detection on real Rails / `tsc` / `esbuild` projects.
- [ ] Implement unified `ProcessStatus` (`stopped`, `running`, `buildError(count:)`, `exited(code:)`) plus orthogonal `scrollOffset` (`SCROLL[n]`) and low-confidence `warningFlag`.
- [ ] Add ANSI stripping helper and `ProcessDetector` protocol with:
  - `tsc --watch` detector (`Found 0 errors.` vs `Found N errors?.`, capturing error block across screen clears).
  - `esbuild --watch` detector (`[watch] build finished` vs `✘ [ERROR]` / error count).
  - Generic uncertain warning heuristic (flag only, no spammy notifications).
- [ ] Add compact badges/SF Symbols in sidebar rows and active pane header (`SCROLL[n]`, `EXITED[code]`, `ERR[n]`).
- [ ] Add bounded ANSI-stripped rolling log writer (`~/Library/Logs/Vilicus/<project>/<process>.log`, 5 MB cap) with "Copy log path" / "Copy last error" actions for LLM debugging.
- [ ] **Verify:** Unit tests against captured real `tsc --watch`, `esbuild --watch` (JS & CSS), `rails`, `sidekiq`, and `anycable` transcripts. Manual check against live projects.

### Step 9 — Multiple active terminals layout
- [ ] Implement ephemeral active slot list in `WorkspaceState` (never saved between sessions):
  - Click process tab → replace focused active slot (or open sole pane if none active).
  - `Cmd+Click` (or `+`) → append pane alongside currently active panes.
  - Click project header → open all processes in that project as active panes.
  - `×` on active pane → deactivate (hide without killing process).
  - `Deactivate Project` button on project header → hide all panes in that project without killing processes.
- [ ] Build adaptive multi-pane grid layout (`1` full, `2` split, `3–4` 2×2, `5–6` 3×2, scrollable with minimum readable pane size on narrower windows).
- [ ] **Verify:** Open a full project (5–6 interactive panes), interact with two panes, deactivate individual panes and the whole project while processes keep running, resize window smaller without collapsing.

### Later (after Step 9)
- [ ] `MenuBarExtra` top bar health icon + quick jump menu to unhealthy processes.
- [ ] `UNUserNotificationCenter` notifications for reliable failure transitions (debounced, suppressed when focused).
- [ ] Settings window (shell path, font family/size, scrollback limit, Option-as-Meta, log cap, notification preferences).
- [ ] Stress test: 6 projects, 30+ processes (Rails server, Sidekiq, AnyCable, `tsc --watch`, `esbuild --watch` JS/CSS).
- [ ] `docs/architecture.md` reviewer guide with curated links to Apple, `libghostty-vt`, and POSIX docs.

---

## Documentation & Learning Map

- `libghostty-vt`: [lib.ghostty.org/vt/](https://lib.ghostty.org/vt/) · Releases: `https://release.files.ghostty.org/libghostty-vt/<VERSION>/` · Repo: [github.com/ghostty-org/ghostty](https://github.com/ghostty-org/ghostty)
- Inspiration: [github.com/ursm/zellij-foreman](https://github.com/ursm/zellij-foreman)
- Apple docs: [NavigationSplitView](https://developer.apple.com/documentation/swiftui/navigationsplitview) · [MenuBarExtra](https://developer.apple.com/documentation/swiftui/menubarextra) · [UNUserNotificationCenter](https://developer.apple.com/documentation/usernotifications/unusernotificationcenter) · plus searchable APIs `NSViewRepresentable`, `@Observable`, `NSOpenPanel`, `NSView`, `NSPasteboard`, `CTFont`/`CTLine`
- POSIX `man` pages: `man 3 openpty`, `man 2 fork`, `man 2 setpgid`, `man 4 tty`, `man 2 waitpid`, `man 2 killpg`
