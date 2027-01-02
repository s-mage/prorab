<img src="assets/logo-header.svg" alt="Prorab" width="264">

[Foreman](http://blog.daviddollar.org/2011/05/06/introducing-foreman.html) GUI for 2027. It does what you expect from Foreman and exposes itself to LLMs so that _you_ can still see what's going on in your local system.

Another explanation would be: imagine Docker Compose, but instead of container images there are bash scripts.

*Прораб* (prorab) is Russian for foreman (*производитель работ*, works superintendent).


https://github.com/user-attachments/assets/7b56a79b-3a7a-480d-b8aa-d1cfbec82abb


## Install

```sh
brew install --cask s-mage/tap/prorab
```

## What

The Foreman Procfile format is a convention in the Ruby world. It's a list of commands to run for a project. Ruby is also an interpreted language, which means you should be able to put a breakpoint into it and the terminal needs to be interactive for you to resume execution.

Prorab is a custom UI over a terminal to manage multiple Procfiles.

* Feels good to use (famous last words). Nothing flickers, hotkeys and clicks do what you mean. Dark mode.
* Shows status for each process. Understands exit codes, [`sd_notify`](https://www.freedesktop.org/software/systemd/man/sd_notify.html), [OSC 7501](https://mitchellh.com/writing/program-status-osc7501), [OSC 9;4](https://learn.microsoft.com/en-us/windows/terminal/tutorials/progress-bar-sequence), listening ports, and PTY [`ICANON` / `ECHO`](https://man.freebsd.org/cgi/man.cgi?query=termios) flags (detecting paused debuggers, REPLs, and password prompts).
* Debugging conveniences. Open several panes from different projects; put a debugger into the source code and it will stop. Copy on select. Search. Restart a process or a whole project.
* Exposes itself to LLMs so that you stay the upper part of [the centaur](https://locusmag.com/feature/commentary-cory-doctorow-reverse-centaurs/). LLMs can read the logs and restart processes instead of killing them and re-running them in their own terminal. You can intervene any time. There is a skill to teach them how to use Prorab: `prorab skill --install`. The CLI talks to `Prorab.app` over `~/Library/Application Support/Prorab/control.sock` (override via `PRORAB_SOCKET` or `--socket`; see [docs/agent-integration.md](docs/agent-integration.md) for sandbox allowlisting and hooks, and [docs/troubleshooting.md](docs/troubleshooting.md) for shell `PATH` setup and `OSC 7501` / `sd_notify` recipes).


## Why

Too many projects and LLMs. The otherwise wonderful [zellij-foreman](https://github.com/ursm/zellij-foreman) isn't really convenient when you have 40 processes running at the same time across multiple projects. I used to cope with it by having one large Procfile. But then I noticed my processes getting killed and re-run in LLMs' terminals, and I started seeing weird behaviour from outdated dependencies and whatnot. It's also much easier to make the UX better when you have a specialised tool instead of a generic one.

And also, this project is only feasible because libghostty-vt exists, and because LLMs are good. Not in my right mind would I hope to make a good terminal emulator myself, and making native apps used to be too steep of a learning curve for me.
