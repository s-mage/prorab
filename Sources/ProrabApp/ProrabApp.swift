import AppKit
import SwiftUI
import ProrabCore

// Entry point for a SwiftUI app on macOS:
// https://developer.apple.com/documentation/swiftui/app
// https://developer.apple.com/documentation/swiftui/nsapplicationdelegateadaptor
@main
struct ProrabApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var workspace = WorkspaceState(
        store: .default,
        colorScheme: ProrabApp.initialColorScheme()
    )
    @State private var controlServer: ControlServer?
    @State private var isSidebarVisible = true

    private static func initialColorScheme() -> TerminalColorScheme {
        UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark" ? .dark : .light
    }

    private var focusedSession: ProcessSession? {
        workspace.focusedProcess.flatMap { workspace.session(for: $0) }
    }

    var body: some Scene {
        WindowGroup(ProrabInfo.appName) {
            ContentView(workspace: workspace, isSidebarVisible: $isSidebarVisible)
                .frame(minWidth: 720, minHeight: 460)
                .onAppear {
                    let activeServer: ControlServer?
                    if let existing = controlServer {
                        activeServer = existing
                    } else {
                        let server = ControlServer(
                            workspace: workspace,
                            socketURL: ControlSocketPath.resolvedURL()
                        )
                        do {
                            try server.start()
                            controlServer = server
                            activeServer = server
                        } catch {
                            fputs("Prorab: failed to start control server: \(error.localizedDescription)\n", stderr)
                            activeServer = nil
                        }
                    }

                    appDelegate.onWillTerminate = { [workspace, activeServer] in
                        activeServer?.stop()
                        workspace.stopAllProcessesSynchronously()
                    }
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1200, height: 780)
        .commands {
            // File menu: Add Procfile + pane closing (replacing default Cmd+W window close
            // so pressing Cmd+W closes the focused pane instead of quitting the whole app).
            CommandGroup(replacing: .newItem) {
                Button("Add Procfile…") {
                    workspace.addProjects(urls: ProcfilePicker.pickFiles())
                }
                .keyboardShortcut("o", modifiers: .command)
            }

            CommandGroup(replacing: .saveItem) {
                Button("Close Pane") {
                    if let focused = workspace.focusedProcess {
                        workspace.deactivateProcess(focused)
                    }
                }
                .keyboardShortcut("w", modifiers: .command)
                .disabled(workspace.focusedProcess == nil)

                Button("Close Project Panes") {
                    if let projectID = workspace.focusedProjectID {
                        workspace.deactivateProject(id: projectID)
                    }
                }
                .keyboardShortcut("w", modifiers: [.command, .option])
                .disabled(workspace.focusedProjectID == nil)

                Button("Close All Panes") {
                    workspace.deactivateAllPanes()
                }
                .keyboardShortcut("w", modifiers: [.command, .shift])
                .disabled(workspace.activeProcesses.isEmpty)
            }

            CommandGroup(replacing: .undoRedo) {
                Button(workspace.undoMenuTitle) {
                    if let textView = NSApp.keyWindow?.firstResponder as? NSTextView,
                       textView.undoManager?.canUndo == true
                    {
                        textView.undoManager?.undo()
                    } else {
                        workspace.undo()
                    }
                }
                .keyboardShortcut("z", modifiers: .command)
                .disabled(!workspace.canUndo && focusedSession?.isSearchVisible != true)

                Button(workspace.redoMenuTitle) {
                    if let textView = NSApp.keyWindow?.firstResponder as? NSTextView,
                       textView.undoManager?.canRedo == true
                    {
                        textView.undoManager?.redo()
                    } else {
                        workspace.redo()
                    }
                }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(!workspace.canRedo && focusedSession?.isSearchVisible != true)
            }

            CommandGroup(replacing: .pasteboard) {
                Button("Cut") {
                    NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: nil)
                }
                .keyboardShortcut("x", modifiers: .command)

                Button("Copy") {
                    if let terminalView = NSApp.keyWindow?.firstResponder as? TerminalNSView {
                        terminalView.copy(nil)
                    } else if let textView = NSApp.keyWindow?.firstResponder as? NSTextView {
                        textView.copy(nil)
                    } else if !NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil),
                              let text = focusedSession?.selectedText(),
                              !text.isEmpty
                    {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                    }
                }
                .keyboardShortcut("c", modifiers: .command)

                Button("Paste") {
                    if let terminalView = NSApp.keyWindow?.firstResponder as? TerminalNSView {
                        terminalView.paste(nil)
                    } else if let textView = NSApp.keyWindow?.firstResponder as? NSTextView {
                        textView.paste(nil)
                    } else if !NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil),
                              let session = focusedSession,
                              session.isRunning,
                              let text = NSPasteboard.general.string(forType: .string),
                              !text.isEmpty
                    {
                        session.sendPaste(text)
                    }
                }
                .keyboardShortcut("v", modifiers: .command)

                Button("Select All") {
                    if let terminalView = NSApp.keyWindow?.firstResponder as? TerminalNSView {
                        terminalView.selectAll(nil)
                    } else if let textView = NSApp.keyWindow?.firstResponder as? NSTextView {
                        textView.selectAll(nil)
                    } else {
                        NSApp.sendAction(#selector(NSResponder.selectAll(_:)), to: nil, from: nil)
                    }
                }
                .keyboardShortcut("a", modifiers: .command)
            }

            CommandGroup(after: .textEditing) {
                Divider()

                Button("Find…") {
                    focusedSession?.openSearch()
                }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(focusedSession == nil)

                Button("Find Next") {
                    focusedSession?.findNextMatch()
                }
                .keyboardShortcut("g", modifiers: .command)
                .disabled(focusedSession == nil)

                Button("Find Previous") {
                    focusedSession?.findPreviousMatch()
                }
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .disabled(focusedSession == nil)
            }

            // Dedicated Process menu with 3-tier symmetry:
            //   Cmd        -> focused process
            //   Cmd+Option -> focused project
            //   Cmd+Shift  -> all projects
            CommandMenu("Process") {
                Button(focusedSession?.isRunning == true ? "Restart Process" : "Start Process") {
                    if let focused = workspace.focusedProcess {
                        workspace.restartProcess(selection: focused)
                    }
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(workspace.focusedProcess == nil || focusedSession?.status == .stopping)

                Button("Stop Process") {
                    if let focused = workspace.focusedProcess {
                        workspace.stopProcess(selection: focused)
                    }
                }
                .keyboardShortcut(".", modifiers: .command)
                .disabled(focusedSession?.isRunning != true)

                Button("Clear Terminal") {
                    focusedSession?.clearTerminal()
                }
                .keyboardShortcut("k", modifiers: .command)
                .disabled(focusedSession == nil)

                Divider()

                Button("Reload & Restart Project") {
                    if let projectID = workspace.focusedProjectID {
                        workspace.restartProject(id: projectID)
                    }
                }
                .keyboardShortcut("r", modifiers: [.command, .option])
                .disabled(workspace.focusedProjectID == nil)

                Button("Stop Project") {
                    if let projectID = workspace.focusedProjectID {
                        workspace.stopProject(id: projectID)
                    }
                }
                .keyboardShortcut(".", modifiers: [.command, .option])
                .disabled(workspace.focusedProjectID.map { !workspace.hasRunningProcess(in: $0) } ?? true)

                Divider()

                Button("Start All Projects") {
                    workspace.runAllProjects()
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(workspace.projects.isEmpty || workspace.allProjectsRunning)

                Button("Stop All Projects") {
                    workspace.stopAllProjects()
                }
                .keyboardShortcut(".", modifiers: [.command, .shift])
                .disabled(!workspace.hasAnyRunningProcess)

                Divider()

                Button("Copy Last Error") {
                    if let excerpt = focusedSession?.lastErrorExcerpt, !excerpt.isEmpty {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(excerpt, forType: .string)
                    }
                }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled((focusedSession?.lastErrorExcerpt ?? "").isEmpty)

                Button("Copy Log Path") {
                    if let logURL = focusedSession?.logFileURL {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(logURL.path, forType: .string)
                    }
                }
                .keyboardShortcut("c", modifiers: [.command, .option])
                .disabled(focusedSession?.logFileURL == nil)

                Divider()

                Button("Jump to Next Error or Prompt") {
                    workspace.focusNextUnhealthyProcess()
                }
                .keyboardShortcut("e", modifiers: .command)
                .disabled(workspace.unhealthyProcesses.isEmpty)
            }

            CommandGroup(after: .toolbar) {
                Button(isSidebarVisible ? "Hide Sidebar" : "Show Sidebar") {
                    isSidebarVisible.toggle()
                }
                .keyboardShortcut("b", modifiers: .command)

                Divider()

                Button("Focus Next Pane") {
                    workspace.focusAdjacentPane(offset: 1)
                }
                .keyboardShortcut("]", modifiers: .command)
                .disabled(workspace.activeProcesses.count < 2)

                Button("Focus Previous Pane") {
                    workspace.focusAdjacentPane(offset: -1)
                }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(workspace.activeProcesses.count < 2)

                Menu("Focus Pane") {
                    ForEach(0..<8, id: \.self) { index in
                        Button("Pane \(index + 1)") {
                            workspace.focusPane(at: index)
                        }
                        .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
                        .disabled(!workspace.activeProcesses.indices.contains(index))
                    }

                    Divider()

                    Button("Last Pane") {
                        workspace.focusLastPane()
                    }
                    .keyboardShortcut("9", modifiers: .command)
                    .disabled(workspace.activeProcesses.isEmpty)
                }

                Divider()

                Button("Zoom In") {
                    workspace.increaseTerminalFontSize()
                }
                .keyboardShortcut("=", modifiers: .command)
                .disabled(workspace.terminalFontSize >= WorkspaceState.maxTerminalFontSize)

                Button("Zoom Out") {
                    workspace.decreaseTerminalFontSize()
                }
                .keyboardShortcut("-", modifiers: .command)
                .disabled(workspace.terminalFontSize <= WorkspaceState.minTerminalFontSize)

                Button("Actual Size") {
                    workspace.resetTerminalFontSize()
                }
                .keyboardShortcut("0", modifiers: .command)
                .disabled(workspace.terminalFontSize == WorkspaceState.defaultTerminalFontSize)
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var onWillTerminate: (@MainActor () -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Ensure a normal macOS window with Dock icon when launched from CLI or Finder.
        // Skip stealing focus when auto-launched in the background (`open -g ... --args --background`).
        // https://developer.apple.com/documentation/appkit/nsapplication/setactivationpolicy(_:)
        NSApp.setActivationPolicy(.regular)
        let launchInBackground = CommandLine.arguments.contains("--background")
            || ProcessInfo.processInfo.environment["PRORAB_BACKGROUND"] == "1"
        if !launchInBackground {
            NSApp.activate()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationWillTerminate(_ notification: Notification) {
        onWillTerminate?()
    }
}
