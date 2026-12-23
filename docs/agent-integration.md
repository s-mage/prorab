# Using Vilicus with Coding Agents (LLMs)

Vilicus exposes a local Unix domain socket (`~/Library/Application Support/Vilicus/control.sock`, `0600`) and the `vilicus` CLI so coding agents (Antigravity, Claude Code, Codex, Cursor, Gemini CLI, etc.) can inspect running services, read ANSI-stripped logs, restart processes after changes, and verify watcher health instead of spawning duplicate dev servers inside their own shell.

## 1. Install the `vilicus` CLI

Build the app bundle and symlink `vilicus` onto your `PATH` (defaults to `~/.local/bin/vilicus`):

```sh
./scripts/build-app.sh
./scripts/install-cli.sh
```

Verify while `Vilicus.app` is open:

```sh
vilicus status
```

## 2. Install the Portable Agent Skill

The portable skill lives at [skills/vilicus/SKILL.md](../skills/vilicus/SKILL.md) and is also embedded inside the `vilicus` CLI.

Install into `~/.agents/skills/vilicus/SKILL.md` (default):

```sh
vilicus skill --install
```

Or install into another harness's skills directory (for example Claude Code or Codex):

```sh
vilicus skill --install ~/.claude/skills/vilicus
vilicus skill --install ~/.codex/skills/vilicus
```

Or print the raw `SKILL.md` to stdout:

```sh
vilicus skill
```

## 3. Optional `AGENTS.md` / `CLAUDE.md` Snippet

If you prefer a short project instruction in a repository's `AGENTS.md` or `CLAUDE.md`:

```markdown
## Local Dev Processes (Vilicus)
- This repo's dev servers and watchers run in Vilicus. Run `vilicus status` before starting any dev server or watcher — never spawn duplicate `rails s`, `sidekiq`, `tsc --watch`, or `esbuild --watch` processes.
- Inspect failures with `vilicus logs <process> --errors` or `vilicus logs <process> -n 100`.
- After dependency, migration, or `Procfile` changes, run `vilicus restart <process> --wait 5s` or `vilicus reload --wait 5s`.
- Before finishing a task, run `vilicus check --wait 3s` to verify all running processes are healthy.
```

## 4. Optional Completion Hook (`Stop` Hook Recipe)

Because `vilicus check` exits `0` when healthy, `1` when any process has `ERR[n]` / `EXITED[code != 0]` / OSC 7501 `error` or `blocked`, and `3` when `Vilicus.app` is not running, it plugs directly into harness completion hooks without any push daemon.

Example shell command for a Claude Code `Stop` hook (ignores exit code `3` when Vilicus isn't open so unrelated projects are unaffected):

```sh
vilicus check --wait 2s; rc=$?; if [ "$rc" -eq 3 ]; then exit 0; else exit "$rc"; fi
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
            "command": "vilicus check --wait 2s; rc=$?; if [ \"$rc\" -eq 3 ]; then exit 0; else exit \"$rc\"; fi"
          }
        ]
      }
    ]
  }
}
```
