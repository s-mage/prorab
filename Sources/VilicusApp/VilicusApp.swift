import AppKit
import SwiftUI
import VilicusCore

// Entry point for a SwiftUI app on macOS:
// https://developer.apple.com/documentation/swiftui/app
// https://developer.apple.com/documentation/swiftui/nsapplicationdelegateadaptor
@main
struct VilicusApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var workspace = WorkspaceState(store: .default)
    @State private var isSidebarVisible = true

    var body: some Scene {
        WindowGroup(VilicusInfo.appName) {
            ContentView(workspace: workspace, isSidebarVisible: $isSidebarVisible)
                .frame(minWidth: 720, minHeight: 460)
                .onAppear {
                    appDelegate.onWillTerminate = { [workspace] in
                        workspace.stopAllProcessesSynchronously()
                    }
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1200, height: 780)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Add Procfile…") {
                    workspace.addProjects(urls: ProcfilePicker.pickFiles())
                }
                .keyboardShortcut("o", modifiers: .command)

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
            }

            CommandGroup(after: .toolbar) {
                Button(isSidebarVisible ? "Hide Sidebar" : "Show Sidebar") {
                    isSidebarVisible.toggle()
                }
                .keyboardShortcut("s", modifiers: [.command, .control])

                Divider()

                Button("Hide Focused Pane") {
                    if let focused = workspace.focusedProcess {
                        workspace.deactivateProcess(focused)
                    }
                }
                .keyboardShortcut("w", modifiers: [.command, .option])
                .disabled(workspace.focusedProcess == nil)

                Button("Hide All Panes") {
                    workspace.deactivateAllPanes()
                }
                .keyboardShortcut("w", modifiers: [.command, .shift])
                .disabled(workspace.activeProcesses.isEmpty)
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var onWillTerminate: (@MainActor () -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Ensure a normal macOS window with Dock icon and keyboard focus when launched from CLI or Finder.
        // https://developer.apple.com/documentation/appkit/nsapplication/setactivationpolicy(_:)
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationWillTerminate(_ notification: Notification) {
        onWillTerminate?()
    }
}
