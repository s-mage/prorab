# Troubleshooting and Recipes

Prorab relies on login shell configuration and standard terminal and OS protocols rather than parsing tool output strings. This page covers common setup issues and recipes for wiring structured status reporting into development processes.

If you use a coding agent with the Prorab skill installed via `prorab skill --install`, you can ask it to inspect your `Procfile`, find which tools do not report readiness, progress, or errors natively via `sd_notify`, `OSC 7501`, or `OSC 9;4` but expose lifecycle or error hooks, and wire those hooks into your repository.

## Commands not found or wrong runtime version

Prorab launches each process in a non-interactive login shell via `$SHELL -l -c <command>`. It does not inject hardcoded paths for Homebrew or version managers.

In `zsh`, a non-interactive login shell reads `~/.zshenv`, `~/.zprofile`, and `~/.zlogin`, and skips `~/.zshrc`. In `bash`, it reads `~/.bash_profile` or `~/.profile`, and skips `~/.bashrc` unless sourced from the profile file.

Put `PATH` setup for Homebrew, `mise`, `rbenv`, `asdf`, or `nodenv` in `~/.zprofile` or `~/.bash_profile` instead of `~/.zshrc` or `~/.bashrc`.

```sh
# ~/.zprofile
eval "$(/opt/homebrew/bin/brew shellenv)"
eval "$(mise activate zsh --shims)"
```

Interactive hooks such as `mise activate zsh` rely on interactive shell prompts and do not run inside `-c` subshells. Passing `--shims` adds the shim directory to `PATH` so both login subshells and GUI-launched apps resolve project tool versions.

## Readiness and the starting indicator

Prorab exposes a per-process `NOTIFY_SOCKET` Unix datagram socket for `sd_notify(3)`. When a process sends `READY=1`, Prorab clears the starting indicator, refreshes listening ports immediately, and settles `prorab start --wait` and `prorab restart --wait`. Once a process sends any `sd_notify` packet, Prorab remembers that capability across restarts until its `Procfile` command changes.

Daemon readiness uses `sd_notify` rather than `OSC 7501` because `sd_notify` is the standard daemon lifecycle protocol for `READY=1`, `RELOADING=1`, and `STOPPING=1`, works outside TTYs including under `systemd` in production, and maps directly to Prorab's starting state. `OSC 7501` models task state such as working, error, and blocked rather than server boot readiness.

Servers such as Puma send `sd_notify` automatically when `NOTIFY_SOCKET` is set. You can add the same boot-readiness behavior to Sidekiq or any other background worker from its startup hook using stdlib sockets.

```ruby
# config/initializers/sidekiq.rb
if ENV["NOTIFY_SOCKET"]
  Sidekiq.configure_server do |config|
    config.on(:startup) do
      require "socket"
      sock = Socket.new(:UNIX, :DGRAM)
      sock.send("READY=1\nSTATUS=Sidekiq ready\n", 0, Socket.pack_sockaddr_un(ENV["NOTIFY_SOCKET"]))
      sock.close
    rescue StandardError
      nil
    end
  end
end
```

## Rails error reporting

Prorab does not scrape Rails log output for exception class names. To surface unhandled development errors in the sidebar and `prorab status`, subscribe through `Rails.error` and emit `OSC 7501` on `STDOUT` or `STDERR` in development.

```ruby
# config/initializers/osc7501_status.rb
if Rails.env.development? && $stdout.tty?
  require "base64"

  class Osc7501ErrorSubscriber
    def report(error, handled:, severity:, context:, source: nil)
      return if handled

      msg = Base64.strict_encode64("#{error.class}: #{error.message}")
      $stdout.write("\e]7501;state=error:app=rails:msg=#{msg}\e\\")
      $stdout.flush
    end
  end

  Rails.error.subscribe(Osc7501ErrorSubscriber.new)
end
```

Clear the error state on the next clean request with a development middleware or Rack hook that emits `\e]7501;state=idle:app=rails\e\\`.

## Sidekiq error reporting

Wire `Sidekiq` error handlers to emit `OSC 7501` when a job fails in development.

```ruby
# config/initializers/sidekiq.rb
if Rails.env.development? && $stdout.tty?
  require "base64"

  Sidekiq.configure_server do |config|
    config.error_handlers << lambda do |ex, _ctx, _cfg = nil|
      msg = Base64.strict_encode64("#{ex.class}: #{ex.message}")
      $stdout.write("\e]7501;state=error:app=sidekiq:msg=#{msg}\e\\")
      $stdout.flush
    end
  end
end
```

## Watchers and bundlers

Long-lived watchers such as `esbuild`, `vite`, `bun`, and `tsc` stay running after compilation failures and do not exit with a non-zero code. Wire a build plugin to emit `OSC 7501` or `OSC 9;4` on build start and completion.

```js
// esbuild plugin
const osc7501StatusPlugin = {
  name: "osc7501-status",
  setup(build) {
    build.onStart(() => {
      if (!process.stdout.isTTY) return;
      process.stdout.write("\x1b]7501;state=working:app=esbuild\x1b\\");
    });
    build.onEnd((result) => {
      if (!process.stdout.isTTY) return;
      if (result.errors.length > 0) {
        const first = result.errors[0].text;
        const msg = Buffer.from(`${result.errors.length} error(s): ${first}`).toString("base64");
        process.stdout.write(`\x1b]7501;state=error:app=esbuild:msg=${msg}\x1b\\`);
      } else {
        process.stdout.write("\x1b]7501;state=done:app=esbuild\x1b\\");
      }
    });
  },
};
```

Equivalent lifecycle hooks exist in `vite` and `rollup` via `buildStart` and `buildEnd`, and in `bun` via `Bun.build` plugins. Tools that only emit `OSC 9;4` progress and error sequences also work out of the box because Prorab runs on `libghostty-vt`.

## Reference

- [OSC 7501 Program Status specification](https://superlogical.com/rex/docs/build/program-status)
- [OSC 9;4 progress bar sequence](https://learn.microsoft.com/en-us/windows/terminal/tutorials/progress-bar-sequence)
- [sd_notify(3) systemd readiness protocol](https://www.freedesktop.org/software/systemd/man/sd_notify.html)
- [Agent integration guide](agent-integration.md)
