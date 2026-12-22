import AppKit
import SwiftUI
import VilicusCore

/// Placeholder detail pane for Step 4 using spacing and typography instead of bordered boxes
/// (internal spacing 4 pt <= external spacing 20 pt) on an opaque text background.
/// Step 5 replaces the terminal notice with a real interactive libghostty-vt terminal.
struct ProcessDetailView: View {
    var workspace: WorkspaceState

    var body: some View {
        if let details = workspace.selectedDetails() {
            let project = details.project
            let entry = details.entry
            let issues = workspace.parseIssues[project.id] ?? []

            VStack(alignment: .leading, spacing: 0) {
                header(project: project, entry: entry)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        labeledRow("Command") {
                            Text(entry.command)
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(.primary)
                                .textSelection(.enabled)
                        }

                        labeledRow("Working Directory") {
                            Text(project.workingDirectory)
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(.primary)
                                .textSelection(.enabled)
                        }

                        labeledRow("Source") {
                            HStack(spacing: 10) {
                                Text("\(project.procfilePath):\(entry.lineNumber)")
                                    .font(.system(size: 12, design: .monospaced))
                                    .foregroundStyle(.primary)
                                    .textSelection(.enabled)

                                Button("Reveal in Finder") {
                                    NSWorkspace.shared.activateFileViewerSelecting([project.procfileURL])
                                }
                                .buttonStyle(.link)
                                .font(.system(size: 12))
                            }
                        }

                        labeledRow("Terminal") {
                            Text("Interactive libghostty-vt terminal execution will be attached here in Step 5.")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }

                        if !issues.isEmpty {
                            issuesSection(issues)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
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

    private func header(project: ProjectEntry, entry: ProcfileEntry) -> some View {
        HStack(spacing: 6) {
            Text(project.displayName)
                .font(.system(size: 13))
                .foregroundStyle(.primary)
            Text("/")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
            Text(entry.name)
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .foregroundStyle(.primary)
            Spacer()
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }

    private func issuesSection(_ issues: [ProcfileIssue]) -> some View {
        labeledRow("Parse Issues (\(issues.count))") {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(issues) { issue in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Line \(issue.lineNumber): \(issue.message)")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.orange)
                        Text(issue.line)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                    }
                }
            }
        }
    }

    private func labeledRow<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            content()
        }
    }
}
