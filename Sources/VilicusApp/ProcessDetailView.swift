import AppKit
import SwiftUI
import VilicusCore

/// Detail pane hosting the selected process's live `libghostty-vt` terminal alongside a compact,
/// always-visible header bar (status, Start or Stop/Restart, Copy Error / Copy Log Path).
/// Follows AGENTS.md: no bordered cards, no modals/popovers.
struct ProcessDetailView: View {
    var workspace: WorkspaceState

    @State private var copiedFeedback: String?

    var body: some View {
        if let details = workspace.selectedDetails() {
            let project = details.project
            let entry = details.entry
            let selection = ProcessSelection(projectID: project.id, entryID: entry.id)
            let session = workspace.session(for: selection)
            let issues = workspace.parseIssues[project.id] ?? []

            VStack(alignment: .leading, spacing: 0) {
                header(project: project, entry: entry, selection: selection, session: session)
                Divider()

                if !issues.isEmpty {
                    issuesBanner(issues)
                    Divider()
                }

                if let session {
                    TerminalView(session: session) {
                        workspace.restartProcess(selection: selection)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView(
                        "Not Running",
                        systemImage: "terminal",
                        description: Text("Click Run on \(project.displayName) or Start to launch \(entry.name).")
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        } else if workspace.projects.isEmpty {
            ContentUnavailableView(
                VilicusInfo.appName,
                systemImage: "terminal",
                description: Text("Click “Add Procfile…” to register a project.")
            )
        } else {
            ContentUnavailableView(
                "No Process Selected",
                systemImage: "play.rectangle",
                description: Text("Click Run on a project in the sidebar, then select a process tab.")
            )
        }
    }

    private func header(
        project: ProjectEntry,
        entry: ProcfileEntry,
        selection: ProcessSelection,
        session: ProcessSession?
    ) -> some View {
        let status = session?.status ?? .stopped

        return HStack(spacing: 10) {
            HStack(spacing: 5) {
                Text(project.displayName)
                    .font(.system(size: 13))
                    .foregroundStyle(.primary)
                Text("/")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                Text(entry.name)
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.primary)
            }
            .fixedSize(horizontal: true, vertical: false)

            statusLabel(status: status, hasWarning: session?.hasWarning ?? false)
                .fixedSize(horizontal: true, vertical: false)

            Text(entry.command)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)

            Spacer(minLength: 8)

            if let copiedFeedback {
                Text(copiedFeedback)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
            }

            if let excerpt = session?.lastErrorExcerpt, !excerpt.isEmpty {
                Button("Copy Error") {
                    copyToPasteboard(excerpt, feedback: "Copied error")
                }
                .buttonStyle(.borderless)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.red)
            }

            if let logURL = session?.logFileURL {
                Button("Copy Log Path") {
                    copyToPasteboard(logURL.path, feedback: "Copied log path")
                }
                .buttonStyle(.borderless)
                .font(.system(size: 11))
                .foregroundStyle(.primary)
            }

            if status.isRunning {
                Button {
                    workspace.stopProcess(selection: selection)
                } label: {
                    Label("Stop", systemImage: "stop.fill")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.primary)

                Button {
                    workspace.restartProcess(selection: selection)
                } label: {
                    Label("Restart", systemImage: "arrow.clockwise")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.primary)
            } else {
                Button {
                    workspace.restartProcess(selection: selection)
                } label: {
                    Label("Start", systemImage: "play.fill")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.primary)
            }

            Button("Reveal") {
                NSWorkspace.shared.activateFileViewerSelecting([project.procfileURL])
            }
            .buttonStyle(.link)
            .font(.system(size: 11))
            .help("Reveal \(project.fileName) in Finder")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private func statusLabel(status: ProcessStatus, hasWarning: Bool) -> some View {
        switch status {
        case .running:
            if hasWarning {
                Text("Running (warning)")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.orange)
            } else {
                Text("Running")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.green)
            }
        case let .buildError(count):
            Text("ERR[\(count)]")
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(.red)
        case let .exited(code):
            Text("EXITED[\(code)]")
                .font(.system(size: 11, weight: code == 0 ? .medium : .semibold, design: .monospaced))
                .foregroundStyle(code == 0 ? Color.secondary : Color.red)
        case .stopped:
            Text("Stopped")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
        }
    }

    private func issuesBanner(_ issues: [ProcfileIssue]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(issues) { issue in
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.orange)
                    Text("Procfile line \(issue.lineNumber): \(issue.message)")
                        .font(.system(size: 11))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(.orange.opacity(0.12))
    }

    private func copyToPasteboard(_ string: String, feedback: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
        copiedFeedback = feedback
        Task {
            try? await Task.sleep(for: .seconds(1.4))
            if copiedFeedback == feedback {
                copiedFeedback = nil
            }
        }
    }
}
