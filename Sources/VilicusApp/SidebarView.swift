import AppKit
import SwiftUI
import VilicusCore

/// Dense sidebar designed to fit 30+ processes across ~6 projects using proximity and typography
/// (internal spacing 1–4 pt <= external spacing 16 pt) without bordered cards or hover-hidden controls.
/// https://developer.apple.com/documentation/swiftui/lazyvstack
struct SidebarView: View {
    var workspace: WorkspaceState

    var body: some View {
        VStack(spacing: 0) {
            if let storageError = workspace.storageError {
                storageErrorBanner(storageError)
                Divider()
            }

            if workspace.projects.isEmpty {
                ContentUnavailableView(
                    "No Projects",
                    systemImage: "doc.text",
                    description: Text("Add a Procfile to get started.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        ForEach(workspace.projects) { project in
                            ProjectSectionView(workspace: workspace, project: project)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 10)
                }
            }

            if let removed = workspace.lastRemovedProject {
                Divider()
                undoBanner(removed)
            }

            Divider()

            HStack(spacing: 12) {
                Button {
                    workspace.addProjects(urls: ProcfilePicker.pickFiles())
                } label: {
                    Label("Add Procfile…", systemImage: "plus")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.primary)

                Button {
                    workspace.runAllProjects()
                } label: {
                    Label("Run All", systemImage: "play.fill")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(workspace.projects.isEmpty ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.primary))
                .disabled(workspace.projects.isEmpty)

                Spacer(minLength: 0)
            }
            .font(.system(size: 12))
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
    }

    private func storageErrorBanner(_ message: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(.system(size: 11))
                .foregroundStyle(.primary)
                .lineLimit(2)
            Spacer(minLength: 4)
            Button {
                workspace.storageError = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10))
                    .foregroundStyle(.primary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss error")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.orange.opacity(0.14))
    }

    private func undoBanner(_ snapshot: RemovedProjectSnapshot) -> some View {
        HStack(spacing: 8) {
            Text("Removed \(snapshot.project.displayName)")
                .font(.system(size: 11))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            Button("Undo") {
                workspace.undoLastRemoval()
            }
            .buttonStyle(.borderless)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Color.accentColor)
            Button {
                workspace.dismissUndoBanner()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss undo notice")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }
}

private struct ProjectSectionView: View {
    var workspace: WorkspaceState
    let project: ProjectEntry

    private var entries: [ProcfileEntry] {
        workspace.loadedProcesses[project.id] ?? []
    }

    private var issues: [ProcfileIssue] {
        workspace.parseIssues[project.id] ?? []
    }

    private var loadError: String? {
        workspace.loadErrors[project.id]
    }

    private var hasRun: Bool {
        workspace.loadedProcesses[project.id] != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            headerRow

            if let loadError {
                HStack(alignment: .top, spacing: 5) {
                    Image(systemName: "xmark.octagon.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.red)
                    Text(loadError)
                        .font(.system(size: 10))
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 6)
            }

            if !entries.isEmpty {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(entries) { entry in
                        ProcessTabRow(
                            entry: entry,
                            isSelected: workspace.selectedProcess == ProcessSelection(projectID: project.id, entryID: entry.id),
                            onSelect: {
                                workspace.selectedProcess = ProcessSelection(projectID: project.id, entryID: entry.id)
                            }
                        )
                    }
                }
            }

            if !issues.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(issues) { issue in
                        HStack(alignment: .top, spacing: 5) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(.orange)
                                .padding(.top, 1)
                            Text("Line \(issue.lineNumber): \(issue.message)")
                                .font(.system(size: 10))
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(.horizontal, 6)
                .padding(.top, 2)
            }
        }
    }

    private var headerRow: some View {
        HStack(spacing: 4) {
            if !project.fileExists {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.orange)
            }

            Text(project.displayName)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)

            if !entries.isEmpty {
                Text("\(entries.count)")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            Spacer(minLength: 4)

            // Distinct, always-visible controls in stable positions (no hover-only hiding
            // and no Run button morphing into Reload).
            HeaderIconButton(
                systemImage: "play.fill",
                accessibilityLabel: "Run \(project.displayName)",
                helpText: "Run",
                isDisabled: false,
                action: { workspace.runProject(id: project.id) }
            )

            HeaderIconButton(
                systemImage: "arrow.clockwise",
                accessibilityLabel: "Reload \(project.displayName)",
                helpText: "Reload",
                isDisabled: !hasRun,
                action: { workspace.runProject(id: project.id) }
            )

            HeaderIconButton(
                systemImage: "trash",
                accessibilityLabel: "Remove \(project.displayName)",
                helpText: "Remove",
                isDisabled: false,
                action: { workspace.removeProject(id: project.id) }
            )
        }
        .padding(.horizontal, 6)
        .frame(height: 24)
        .contextMenu {
            Button("Run") {
                workspace.runProject(id: project.id)
            }
            Button("Reload") {
                workspace.runProject(id: project.id)
            }
            .disabled(!hasRun)
            Button("Reveal in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([project.procfileURL])
            }
            Divider()
            Button("Remove", role: .destructive) {
                workspace.removeProject(id: project.id)
            }
        }
    }
}

private struct HeaderIconButton: View {
    let systemImage: String
    let accessibilityLabel: String
    let helpText: String
    let isDisabled: Bool
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(isDisabled ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.primary))
                .frame(width: 20, height: 20)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(isHovering && !isDisabled ? Color.primary.opacity(0.08) : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .onHover { hovering in
            isHovering = hovering
        }
        .accessibilityLabel(accessibilityLabel)
        .help(helpText)
    }
}

private struct ProcessTabRow: View {
    let entry: ProcfileEntry
    let isSelected: Bool
    let onSelect: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: onSelect) {
            HStack {
                Text(entry.name)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(isSelected ? Color.white : Color.primary)
                    .lineLimit(1)

                Spacer(minLength: 4)
            }
            .padding(.horizontal, 6)
            .frame(height: 22)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(backgroundColor)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovering = hovering
        }
    }

    private var backgroundColor: Color {
        if isSelected {
            return Color.accentColor
        }
        if isHovering {
            return Color.primary.opacity(0.06)
        }
        return Color.clear
    }
}
