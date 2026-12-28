# Using Prorab with Coding Agents (LLMs)

Prorab exposes a local Unix domain socket (`~/Library/Application Support/Prorab/control.sock`, `0600`) and the `prorab` CLI so coding agents (Antigravity, Claude Code, Codex, Cursor, Gemini CLI, etc.) can inspect running services, read ANSI-stripped logs, restart processes after changes, and verify watcher health instead of spawning duplicate dev servers inside their own shell.

## 1. Install the `prorab` CLI

Build the app bundle and symlink `prorab` onto your `PATH` (defaults to `~/.local/bin/prorab`):

```sh
./scripts/build-app.sh
./scripts/install-cli.sh
```

Verify while `Prorab.app` is open:

```sh
prorab status
```

## 2. Install the Portable Agent Skill

The portable skill lives at [skills/prorab/SKILL.md](../skills/prorab/SKILL.md) and is also embedded inside the `prorab` CLI.

Install into `~/.agents/skills/prorab/SKILL.md` (default):

```sh
prorab skill --install
```

Or install into another harness's skills directory (for example Claude Code or Codex):

```sh
prorab skill --install ~/.claude/skills/prorab
prorab skill --install ~/.codex/skills/prorab
```

Or print the raw `SKILL.md` to stdout:

```sh
prorab skill
```

## 3. Optional `AGENTS.md` / `CLAUDE.md` Snippet

If you prefer a short project instruction in a repository's `AGENTS.md` or `CLAUDE.md`:

```markdown
## Local Dev Processes (Prorab)
- This repo's dev servers and watchers run in Prorab. Run `prorab status` before starting any dev server or watcher — never use raw `kill`/`pkill` or spawn duplicate `rails s`, `sidekiq`, `tsc --watch`, or `esbuild --watch` processes.
- Inspect failures with `prorab logs --errors`, `prorab logs <process> --errors`, or `prorab logs <process...> -n 100`.
- Start, stop, or restart processes freely through `prorab` (`prorab start ./Procfile.dev --wait 5s`, `prorab restart <process...> --wait 5s`, `prorab reload --wait 5s`, `prorab stop <process...>`). `start`, `restart`, and `reload` automatically launch `Prorab.app` in the background if it is closed.
- Before finishing a task, run `prorab check --wait 3s` to verify all running processes are healthy.
```

## 4. Control Socket Path and Agent Sandboxes

The `prorab` CLI talks to `Prorab.app` over a local `0600` Unix domain socket outside project workspaces. Sandboxed coding agents often block connections to paths outside the workspace with `errno 1` (`Operation not permitted`) unless the socket path is allowlisted or moved.

- Default control socket path: `~/Library/Application Support/Prorab/control.sock`
- Rolling plain-text log directory: `~/Library/Logs/Prorab/`
- Socket override: set `PRORAB_SOCKET` in the environment for both `Prorab.app` and `prorab`, or pass `--socket <path>` to `prorab`

To launch `Prorab.app` and `prorab` against a custom socket location such as `/tmp/prorab.sock`, set `PRORAB_SOCKET` before opening the app:

```sh
PRORAB_SOCKET=/tmp/prorab.sock open -a Prorab
PRORAB_SOCKET=/tmp/prorab.sock prorab status
```

To keep the default socket location while avoiding sandbox approval prompts, add `~/Library/Application Support/Prorab/control.sock` to the sandbox's allowed paths.

## 5. Optional Completion Hook (`Stop` Hook Recipe)

Because `prorab check` exits `0` when healthy, `1` when any process has `ERR[n]` / `EXITED[code != 0]` / OSC 7501 `error` or `blocked`, and `3` when `Prorab.app` is not running, it plugs directly into harness completion hooks without any push daemon.

Example shell command for a Claude Code `Stop` hook (ignores exit code `3` when Prorab isn't open so unrelated projects are unaffected):

```sh
prorab check --wait 2s; rc=$?; if [ "$rc" -eq 3 ]; then exit 0; else exit "$rc"; fi
```

Example `.claude/settings.json` snippet:

```json
{
  "hooks": {
    "Stop": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "prorab check --wait 2s; rc=$?; if [ \"$rc\" -eq 3 ]; then exit 0; else exit \"$rc\"; fi"
          }
        ]
      }
    ]
  }
}
```
