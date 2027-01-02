# Prorab Plan

Prorab is a native macOS Foreman GUI for running and monitoring `Procfile` projects. This plan tracks what has shipped and what is queued for later after daily use at work.

## Status

Prorab is at `v0.8.0`. Core process execution, multi-pane interactive terminals, protocol-based status and readiness detection, PTY input-mode and listening-port inspection, undo and redo for Project and Active Pane state, CLI control, find in scrollback, and system dark mode are complete. All output string heuristics and hardcoded `PATH` shims have been removed in favor of standard protocols and login shell configuration. The next step is using Prorab daily on real work projects to surface real friction before expanding scope.

## Glossary

- **Project**: A registered `Procfile` file on disk and the group of processes parsed from it.
- **Process Tab**: One entry in a `Procfile` shown as a compact row under its Project in the sidebar.
- **Active Pane**: A visible interactive terminal hosted in the right-hand grid. Active Pane selection is ephemeral and resets on app restart.
- **Program Status**: Structured process state reported by a child program through `OSC 7501`, such as working progress, done, blocked on human input, or error.

## Architecture

Prorab builds with Swift Package Manager and packages into an ad-hoc signed Apple Silicon macOS app bundle. Core process management, `Procfile` parsing, terminal emulation, log writing, and the local control server live in a pure Swift library separate from the SwiftUI and AppKit shell.

Each Process Tab owns a real Unix PTY launched inside a fresh login shell and its own process group. Owning the PTY lets raw terminal output fan out to `libghostty-vt`, scrollback search, a crash-tail buffer, and ANSI-stripped rolling log files. Merging `stdout` and `stderr` inside a PTY preserves `isatty` for interactive debuggers like `binding.irb`, so failure and readiness detection comes from exit codes, `sd_notify`, `OSC 7501` Program Status reports, `OSC 9;4` progress and error reports, listening ports, and PTY `termios` flags.

GUI apps on macOS do not inherit an interactive terminal `PATH`, so each process launches in a login shell that reads the user's login profile and terminates via process-group signals on stop or app quit. Only Project references and learned `sd_notify` process names are persisted across launches. Active Panes are never persisted.

## Done

### Core app and terminal runtime

- [x] Native macOS split-view window with hidden titlebar, unified top bar aligned with traffic lights, and persistent Project list stored as JSON.
- [x] `Procfile` parser that splits on the first colon, ignores blank lines and comments, preserves entry order, and reports malformed lines without failing the file.
- [x] Project pre-loading on app launch and on add so Process Tabs appear in the sidebar without auto-starting commands.
- [x] Interactive terminal emulation via `libghostty-vt` with grid-locked CoreText rendering, scrollback, copy-on-select, double-click word and triple-click line selection, copy and paste, bracketed paste, keyboard encoding, and `DSR` replies.
- [x] Per-process stop and restart with graceful `SIGINT`, `SIGTERM`, and `SIGKILL` escalation across the full process group.
- [x] Per-project run, stop, and unified reload and restart that re-reads the `Procfile` from disk, stops removed entries, updates changed commands, and starts new entries in fresh shells.
- [x] Unified multi-step undo and redo across Project additions, Project removals, Active Pane layout, and focus changes.

### Status detection, logs, and layout

- [x] Unified status indicators for stopped, stopping, starting, running, program errors, attention prompts, and exit codes, with rolling crash-tail capture on non-zero exits.
- [x] `OSC 7501` Program Status support with capability query replies, hierarchical record management, progress percentages, human-attention badges, and acknowledgement on pane focus.
- [x] `OSC 9;4` progress, pause, and error tracking across the sidebar, Active Pane headers, `Cmd+E`, and CLI status output.
- [x] `sd_notify` supervisor support via per-process `NOTIFY_SOCKET` datagram sockets handling `READY=1`, `RELOADING=1`, `STOPPING=1`, and `STATUS=` notifications, learning which processes speak `sd_notify` across restarts to drive the starting indicator, instant port refresh, and `--wait` readiness.
- [x] Kernel PTY `termios` detection via `ICANON` and `ECHO` flags so paused debuggers, interactive REPLs, and password prompts surface as attention states in the sidebar, `Cmd+E`, and CLI.
- [x] Kernel TCP listening-port detection via `libproc` across each tab's process group and child tree, shown inline after process names in the GUI and in `prorab status`.
- [x] Bounded ANSI- and carriage-return-stripped rolling log files per process with one-click copy for the log path and last error excerpt.
- [x] Troubleshooting and recipe documentation in [docs/troubleshooting.md](docs/troubleshooting.md) covering login shell `PATH` setup, `sd_notify` workers, and `OSC 7501` hooks for Rails, Sidekiq, and JS bundlers.
- [x] Adaptive ephemeral multi-pane grid supporting single click to replace, `Cmd+Click` to append, Project header click to toggle all Project panes, double-click to start all Project processes, immediate terminal keyboard focus on tab open and switch, focus accent bar tied to real keyboard focus, and non-destructive pane hiding.
- [x] Keyboard shortcuts across pane navigation, process and project lifecycle, terminal clearing, font zoom, error jumping via `Cmd+E`, and diagnostics copy.

### CLI, agent integration, polish, and packaging

- [x] User-only Unix domain socket control server inside the app exposing status, logs, and lifecycle actions, honoring `PRORAB_SOCKET` and `--socket` in both the app and CLI.
- [x] Bundled `prorab` CLI with working-directory project detection, multi-process arguments, project-wide `prorab logs --errors`, PID, port, and uptime status output, readiness-based `--wait`, background auto-launch on `start`, `restart`, and `reload`, `--json` output, and `skill`. See [docs/agent-integration.md](docs/agent-integration.md) and [skills/prorab/SKILL.md](skills/prorab/SKILL.md).
- [x] Custom Constructivist logo, app icon, sharp geometric icon set, and single-pane empty state.
- [x] Apple Silicon (`arm64`) release packaging with `.dmg`, `.zip`, `SHA256SUMS`, local installer script, and GitHub Actions release workflow.
- [x] Find in terminal scrollback via `Cmd+F`, `Cmd+G`, and `Cmd+Shift+G` backed by `libghostty-vt` search, inline non-modal find bar, match counts, scroll-to-match, and active match highlighting.
- [x] Automatic macOS Light and Dark appearance using Boring Tomorrow in light mode and the original `#1C1E26` and `#E6E8EE` colors with Ghostty default palette in dark mode, including live switching and `CSI ? 996 n` and mode `2031` color-scheme reporting.

## Planned for later

### Sidebar overview and anomaly controls

- [ ] Add an unhealthy processes toggle in the sidebar. Show the control only when at least one process has a program error, non-zero exit, or attention prompt, and open all unhealthy processes together as Active Panes when toggled.
- [ ] Add a sidebar toggle to hide stopped Projects. Hide Projects that have no running processes while keeping stopped Process Tabs inside active Projects visible.
- [ ] Add an anomaly resource indicator backed by macOS `proc_pid_rusage` summed across each Process Tab's process group and child PIDs from `proc_listpgrppids` and `proc_listchildpids`. Sample `ri_phys_footprint` for physical memory, `ri_user_time` and `ri_system_time` deltas for CPU percentage, and `ri_diskio_bytesread` and `ri_diskio_byteswritten` for disk I/O. Stay hidden during normal operation and surface a compact indicator only when a process spikes CPU, thrashes disk, or leaks memory.

### Shell environment and CLI metrics

- [ ] Support a configurable starter shell and optional startup profile script such as `~/.bashrc-foreman` so version managers like `mise` and project environment files load before `Procfile` commands run.
- [ ] Expose resolved process environment variables by reading each running process's `envp` block via macOS `sysctl` with `KERN_PROCARGS2`. This lets users and coding agents verify variables like `DATABASE_URL`, `REDIS_URL`, `KAFKA_BROKERS`, `RAILS_ENV`, and `PORT` that a process actually booted with and catch `.env` drift without restarting. UI placement is still open.
- [ ] Expose `proc_pid_rusage` memory, CPU, and disk I/O metrics in `prorab status` and `--json` alongside the existing PID, uptime, and listening ports.

### Themes, accessibility, and settings

- [ ] Support custom terminal themes and theme file import for WezTerm and Ghostty formats, including a future Boring Tomorrow dark palette.
- [ ] Improve macOS accessibility by adding spoken process status to sidebar row labels, adapting borders and active tints for Increase Contrast, and exposing terminal text through `NSAccessibility`.
- [ ] Add a settings window once starter shell, profile script, theme, font, scrollback limit, and Option-as-Meta options are ready to configure.

### Verification, documentation, and alerts

- [ ] Stress test against Rails server, Sidekiq, AnyCable, `tsc`, and `esbuild` watch processes across six Projects and thirty or more Process Tabs.
- [ ] Write a reviewer architecture guide linking Swift, AppKit, `libghostty-vt`, and POSIX documentation.
- [ ] Design a menu bar health indicator and desktop notifications that stay quiet during rapid LLM-driven edits and restarts.

## Upstream protocol adoption

Prorab avoids scraping process stdout and relies on open protocols instead. Upstream contributions to common dev tools benefit every modern terminal and supervisor.

- [ ] `sd_notify` readiness support in background workers that do not bind a TCP port, such as Sidekiq, Solid Queue, GoodJob, and Karafka.
- [ ] `OSC 9;4` or `OSC 7501` build start, error, and clean-recovery reporting in watch-mode compilers and bundlers, such as `esbuild`, `vite`, `bun`, and `tsc`.
- [ ] `OSC 7501` error reporting hooks or small companion integrations for Rails and Sidekiq development workflows.

## Open questions

- An LLM editing code triggers rapid rebuilds and `prorab restart` calls. What settling rule keeps desktop notifications and a menu bar indicator quiet during active edits while still alerting on persistent failures and `OSC 7501` prompts?
- When the anomaly resource indicator monitors child process trees, what CPU and memory thresholds distinguish a runaway Ruby or Node process from normal asset compilation spikes?

## Code pointers

| Area | Path |
| --- | --- |
| Core library | `Sources/ProrabCore` |
| macOS UI and terminal view | `Sources/ProrabApp` |
| CLI executable | `Sources/ProrabCLI` |
| Tests | `Tests/ProrabCoreTests` |
| Build, install, and release scripts | `scripts/` |
| Agent integration guide | [docs/agent-integration.md](docs/agent-integration.md) |
| Troubleshooting and recipes | [docs/troubleshooting.md](docs/troubleshooting.md) |
| Portable agent skill | [skills/prorab/SKILL.md](skills/prorab/SKILL.md) |

## External references

### Terminal protocols and emulation

- [libghostty-vt documentation](https://lib.ghostty.org/vt/)
- [OSC 7501 Program Status overview](https://mitchellh.com/writing/program-status-osc7501)
- [OSC 7501 Program Status specification](https://superlogical.com/rex/docs/build/program-status)
- [OSC 9;4 progress bar sequence](https://learn.microsoft.com/en-us/windows/terminal/tutorials/progress-bar-sequence)
- [OSC 133 semantic prompts proposal](https://gitlab.freedesktop.org/Per_Bothner/specifications/-/blob/master/proposals/semantic-prompts.md)
- [DEC mode 2031 and CSI ? 996 n color scheme reporting](https://contour-terminal.org/vt-extensions/color-palette-update-notifications)

### Process status, readiness, and OS inspection

- [sd_notify(3) systemd readiness protocol](https://www.freedesktop.org/software/systemd/man/sd_notify.html)
- [Puma systemd and sd_notify documentation](https://github.com/puma/puma/blob/master/docs/systemd.md)
- [termios(4) PTY flags including ICANON and ECHO](https://man.freebsd.org/cgi/man.cgi?query=termios)
- [openpty(3) pseudo-terminal allocation](https://man.freebsd.org/cgi/man.cgi?query=openpty)
- [setsid(2) process sessions and groups](https://man.freebsd.org/cgi/man.cgi?query=setsid)
- [killpg(2) process-group signaling](https://man.freebsd.org/cgi/man.cgi?query=killpg)
- [sysctl(3) process arguments and environment via KERN_PROCARGS2](https://man.freebsd.org/cgi/man.cgi?query=sysctl&sektion=3)
- [XNU libproc header for proc_pidinfo, proc_pidfdinfo, and proc_pid_rusage](https://github.com/apple-oss-distributions/xnu/blob/main/libsyscall/wrappers/libproc/libproc.h)

### Inspiration and macOS frameworks

- [zellij-foreman](https://github.com/ursm/zellij-foreman)
- [Apple NavigationSplitView](https://developer.apple.com/documentation/swiftui/navigationsplitview)
- [Apple MenuBarExtra](https://developer.apple.com/documentation/swiftui/menubarextra)
- [Apple UNUserNotificationCenter](https://developer.apple.com/documentation/usernotifications/unusernotificationcenter)
