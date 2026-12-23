<img src="assets/logo.svg" alt="Prorab" width="264">

# Prorab

Yet another foreman GUI.

Name: *прораб* (prorab) — Russian for foreman (*производитель работ*, works superintendent).

<video src="prorab-demo.mp4" controls muted playsinline width="100%">
  <a href="prorab-demo.mp4">Watch demo (prorab-demo.mp4)</a>
</video>

Foreman Procfile format is a convenion in Ruby on Rails world. It's a list of commands to run for the project. Ruby is also an interpreted language, which means you should be able to put a breakpoint into it and the terminal would need to be interactive for you to resume the execution.

I used to run wonderful https://github.com/ursm/zellij-foreman but it still requires a bunch of extra steps I could bake into the app to not do them manually.

So what it should do:
* read Procfile format
* open a tab for each line
* show each tab status like SCROLL[number]/EXITED[code]
* terminal is interactive
* (not in zellij) ideally, show when a watcher failed to compile e.g. typescript but waiting for recompilation
* (not in zellij) remember Procfiles I usually run, allow to add/remove them
* allow restart / full reload with new bash session per tab and per project

UI considerations
-----------------

This is a professional UI. It has to fit dozens of processes (30 at least) across a half a dozen projects. This should be designed to run in full screen of a macbook but don't collapse when the screen is smaller. MacOS settings tabs look dense enough, so that should be the first candidate to explore.

This is going to be a macOS app and we should use standard widgets and icons where possible. We should still consider custom widgets and icons where necessary.

The most important thing to know is that everything is fine. When something is not, like when a process exited, or maybe stderr had something, I should know. If we can do that reliably, we can send a notification. If we're less sure we can show an icon in macOS top bar.

The second most important thing is to be able to open a process in an interactive terminal. It's fine to have half a screen for it, but we don't care much about the other terminals content. We might need multiple interactive terminals at once (e.g. we debug an interaction between multiple services) but it should be much rarer than a single terminal.

So we want a sort of a tab UI but where multiple tabs can be active. Click on a tab should replace an active tab. Click on a project should open all project terminals as active tabs. Active tab controls should have a button to make it inactive. Same with project. We don't need to remember any of it between sessions.

Technical considerations
------------------------

The whole thing is going to be feasible only because libghostty is a commodity. https://lib.ghostty.org/vt/

I don't know how to code on any desktop framework but would like to be able to review the code. I can learn it to a certain extent but would need a lot of links to documentation.

Swift and swiftUI look like the most suitable tools for the job but I heard it's sometimes not possible to do what you want to do with them. We'll still try.

Things I want to test on are rails app (server, sidekiq, anycable), typescript compiler, esbuild for js and css. All in watch mode. 6 projects, 30 processes.

Realistically most of the time something is off an llm would be sent to fix it. Maybe we should keep logs for tools that don't duplicate their output to logs already. TBD but see if every important tool does that already.
