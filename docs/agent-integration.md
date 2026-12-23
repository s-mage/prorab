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
- This repo's dev servers and watchers run in Prorab. Run `prorab status` before starting any dev server or watcher — never spawn duplicate `rails s`, `sidekiq`, `tsc --watch`, or `esbuild --watch` processes.
- Inspect failures with `prorab logs <process> --errors` or `prorab logs <process> -n 100`.
- After dependency, migration, or `Procfile` changes, run `prorab restart <process> --wait 5s` or `prorab reload --wait 5s`.
- Before finishing a task, run `prorab check --wait 3s` to verify all running processes are healthy.
```

## 4. Optional Completion Hook (`Stop` Hook Recipe)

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
