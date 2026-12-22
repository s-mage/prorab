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

            HStack(spacing: 10) {
                Button {
                    workspace.addProjects(urls: ProcfilePicker.pickFiles())
                } label: {
                    Label("Add Procfile…", systemImage: "plus")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.primary)

                Spacer(minLength: 4)

                if !workspace.allProjectsRunning {
                    Button {
                        workspace.runAllProjects()
                    } label: {
                        Label("Start All", systemImage: "play.fill")
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(workspace.projects.isEmpty ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.primary))
                    .disabled(workspace.projects.isEmpty)
                }

                if workspace.hasAnyRunningProcess {
                    Button {
                        workspace.stopAllProjects()
                    } label: {
                        Label("Stop All", systemImage: "stop.fill")
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.primary)
                }
            }
            .font(.system(size: 11.5))
            .lineLimit(1)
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

    private var hasRunning: Bool {
        workspace.hasRunningProcess(in: project.id)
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
                        let selection = ProcessSelection(projectID: project.id, entryID: entry.id)
                        ProcessTabRow(
                            entry: entry,
                            session: workspace.session(for: selection),
                            isSelected: workspace.selectedProcess == selection,
                            onSelect: {
                                workspace.selectedProcess = selection
                            },
                            onStop: {
                                workspace.stopProcess(selection: selection)
                            },
                            onRestart: {
                                workspace.restartProcess(selection: selection)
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
        HStack(spacing: 2) {
            if !project.fileExists {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.orange)
                    .padding(.trailing, 2)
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
                    .padding(.leading, 3)
            }

            Spacer(minLength: 4)

            // Show only the action that applies now: Stop + Reload/Restart when running, or Run when stopped.
            // Rare "Remove Project" lives in the context menu.
            if hasRunning {
                HeaderIconButton(
                    systemImage: "stop.fill",
                    accessibilityLabel: "Stop \(project.displayName)",
                    helpText: "Stop Project",
                    action: { workspace.stopProject(id: project.id) }
                )

                HeaderIconButton(
                    systemImage: "arrow.clockwise",
                    accessibilityLabel: "Reload and restart \(project.displayName)",
                    helpText: "Reload & Restart Project",
                    action: { workspace.restartProject(id: project.id) }
                )
            } else {
                HeaderIconButton(
                    systemImage: "play.fill",
                    accessibilityLabel: "Run \(project.displayName)",
                    helpText: "Run Project",
                    action: { workspace.runProject(id: project.id) }
                )
            }
        }
        .padding(.horizontal, 6)
        .frame(height: 24)
        .contextMenu {
            if hasRunning {
                Button("Stop Project") {
                    workspace.stopProject(id: project.id)
                }
                Button("Reload & Restart Project") {
                    workspace.restartProject(id: project.id)
                }
            } else {
                Button("Run Project") {
                    workspace.runProject(id: project.id)
                }
            }
            Divider()
            Button("Reveal in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([project.procfileURL])
            }
            Divider()
            Button("Remove Project", role: .destructive) {
                workspace.removeProject(id: project.id)
            }
        }
    }
}

private struct HeaderIconButton: View {
    let systemImage: String
    let accessibilityLabel: String
    let helpText: String
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.primary)
                .frame(width: 20, height: 20)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(isHovering ? Color.primary.opacity(0.08) : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovering = hovering
        }
        .accessibilityLabel(accessibilityLabel)
        .help(helpText)
    }
}

private struct ProcessTabRow: View {
    let entry: ProcfileEntry
    let session: ProcessSession?
    let isSelected: Bool
    let onSelect: () -> Void
    let onStop: () -> Void
    let onRestart: () -> Void

    @State private var isHovering = false

    private var status: ProcessStatus {
        session?.status ?? .stopped
    }

    private var hasWarning: Bool {
        session?.hasWarning ?? false
    }

    var body: some View {
        HStack(spacing: 4) {
            Button(action: onSelect) {
                HStack(spacing: 5) {
                    statusGlyph
                        .frame(width: 11, alignment: .center)

                    Text(entry.name)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(isSelected ? Color.white : Color.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Spacer(minLength: 4)

                    statusBadge
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // Show only controls that make sense for the tab's current state.
            if status.isRunning {
                TabIconButton(
                    systemImage: "stop.fill",
                    accessibilityLabel: "Stop \(entry.name)",
                    helpText: "Stop",
                    isSelectedRow: isSelected,
                    action: onStop
                )

                TabIconButton(
                    systemImage: "arrow.clockwise",
                    accessibilityLabel: "Restart \(entry.name)",
                    helpText: "Restart",
                    isSelectedRow: isSelected,
                    action: onRestart
                )
            } else {
                TabIconButton(
                    systemImage: "play.fill",
                    accessibilityLabel: "Start \(entry.name)",
                    helpText: "Start",
                    isSelectedRow: isSelected,
                    action: onRestart
                )
            }
        }
        .padding(.leading, 6)
        .padding(.trailing, 4)
        .frame(height: 22)
        .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(backgroundColor)
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovering = hovering
        }
        .contextMenu {
            if status.isRunning {
                Button("Stop") {
                    onStop()
                }
                Button("Restart") {
                    onRestart()
                }
            } else {
                Button("Start") {
                    onRestart()
                }
            }
            if let excerpt = session?.lastErrorExcerpt, !excerpt.isEmpty {
                Divider()
                Button("Copy Last Error") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(excerpt, forType: .string)
                }
            }
            if let logURL = session?.logFileURL {
                Button("Copy Log Path") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(logURL.path, forType: .string)
                }
            }
        }
    }

    @ViewBuilder
    private var statusGlyph: some View {
        switch status {
        case .running:
            Image(systemName: "circle.fill")
                .font(.system(size: 6))
                .foregroundStyle(isSelected ? Color.white : (hasWarning ? Color.orange : Color.green))
        case .buildError:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 9))
                .foregroundStyle(isSelected ? Color.white : Color.red)
        case let .exited(code):
            if code != 0 {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(isSelected ? Color.white : Color.red)
            } else {
                Image(systemName: "circle")
                    .font(.system(size: 6, weight: .semibold))
                    .foregroundStyle(isSelected ? Color.white.opacity(0.8) : Color.secondary)
            }
        case .stopped:
            Image(systemName: "circle")
                .font(.system(size: 6, weight: .semibold))
                .foregroundStyle(isSelected ? Color.white.opacity(0.8) : Color.secondary)
        }
    }

    @ViewBuilder
    private var statusBadge: some View {
        switch status {
        case let .buildError(count):
            Text("ERR[\(count)]")
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(isSelected ? Color.white : Color.red)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        case let .exited(code):
            Text("EXITED[\(code)]")
                .font(.system(size: 10, weight: code == 0 ? .regular : .semibold, design: .monospaced))
                .foregroundStyle(isSelected ? Color.white : (code == 0 ? Color.secondary : Color.red))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        case .running, .stopped:
            EmptyView()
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

private struct TabIconButton: View {
    let systemImage: String
    let accessibilityLabel: String
    let helpText: String
    let isSelectedRow: Bool
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(iconColor)
                .frame(width: 17, height: 17)
                .background(
                    RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                        .fill(hoverFill)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovering = hovering
        }
        .accessibilityLabel(accessibilityLabel)
        .help(helpText)
    }

    private var iconColor: AnyShapeStyle {
        if isSelectedRow {
            return AnyShapeStyle(Color.white)
        }
        return isHovering ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary)
    }

    private var hoverFill: Color {
        guard isHovering else { return .clear }
        return isSelectedRow ? Color.white.opacity(0.2) : Color.primary.opacity(0.08)
    }
}
