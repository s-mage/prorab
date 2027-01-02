import AppKit
import SwiftUI
import ProrabCore

/// Dense sidebar designed to fit 30+ processes across ~6 projects using proximity and typography
/// (internal spacing 1–4 pt <= external spacing 16 pt) without bordered cards or hover-hidden controls.
/// https://developer.apple.com/documentation/swiftui/lazyvstack
struct SidebarView: View {
    var workspace: WorkspaceState

    var body: some View {
        VStack(spacing: 0) {
            // Top bar aligned with the macOS traffic lights and the detail pane header bar.
            HStack(spacing: 6) {
                ProrabLogoView(variant: .header, height: ProrabChrome.topBarHeight)
                Spacer(minLength: 0)
            }
            .padding(.leading, ProrabChrome.trafficLightInset)
            .padding(.trailing, 10)
            .frame(height: ProrabChrome.topBarHeight)
            .background(TitlebarInteractionView())

            Divider()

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
                    HStack(spacing: 5) {
                        ProrabIcon(glyph: .plus, size: 11)
                        Text("Add Procfile…")
                    }
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.primary)

                Spacer(minLength: 4)

                if !workspace.allProjectsRunning {
                    Button {
                        workspace.runAllProjects()
                    } label: {
                        HStack(spacing: 5) {
                            ProrabIcon(glyph: .play, size: 11)
                            Text("Start All")
                        }
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(workspace.projects.isEmpty ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.primary))
                    .disabled(workspace.projects.isEmpty)
                }

                if workspace.hasAnyRunningProcess {
                    Button {
                        workspace.stopAllProjects()
                    } label: {
                        HStack(spacing: 5) {
                            ProrabIcon(glyph: .stop, size: 11)
                            Text("Stop All")
                        }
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
            ProrabIcon(glyph: .statusWarning, size: 11)
                .foregroundStyle(.orange)
            Text(message)
                .font(.system(size: 11))
                .foregroundStyle(.primary)
                .lineLimit(2)
            Spacer(minLength: 4)
            Button {
                workspace.storageError = nil
            } label: {
                ProrabIcon(glyph: .close, size: 10)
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
                ProrabIcon(glyph: .close, size: 10)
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

    @State private var lastHeaderClickTime: Date?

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

    private var allRunning: Bool {
        workspace.allProcessesRunning(in: project.id)
    }

    private var hasActivePane: Bool {
        workspace.hasActivePane(in: project.id)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            headerRow

            if let loadError {
                HStack(alignment: .top, spacing: 5) {
                    ProrabIcon(glyph: .statusFailed, size: 10)
                        .foregroundStyle(.red)
                        .padding(.top, 1)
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
                            isFocused: workspace.focusedProcess == selection,
                            isActive: workspace.isPaneActive(selection),
                            onSelect: { additive in
                                workspace.activateProcess(selection, additive: additive)
                            },
                            onDeactivate: {
                                workspace.deactivateProcess(selection)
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
                            ProrabIcon(glyph: .statusWarning, size: 10)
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
        HStack(spacing: 0) {
            // Instant single-click (no double-click wait): toggles showing/hiding all panes of this project
            // (Cmd+Click appends). A second click within NSEvent.doubleClickInterval starts all processes
            // and opens their panes.
            Button {
                let now = Date()
                let isDoubleClick = lastHeaderClickTime.map {
                    now.timeIntervalSince($0) <= NSEvent.doubleClickInterval
                } ?? false

                if isDoubleClick {
                    lastHeaderClickTime = nil
                    workspace.runProject(id: project.id)
                    workspace.activateProject(id: project.id, additive: false)
                } else {
                    lastHeaderClickTime = now
                    let additive = NSEvent.modifierFlags.contains(.command)
                    workspace.toggleProjectPanes(id: project.id, additive: additive)
                }
            } label: {
                HStack(spacing: 4) {
                    if !project.fileExists {
                        ProrabIcon(glyph: .statusWarning, size: 10)
                            .foregroundStyle(.orange)
                    }

                    // Align process count directly on the project name's typographic baseline.
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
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
                    }

                    Spacer(minLength: 4)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Click to show/hide all panes · Double-click to start all")

            // Exact same trailing button geometry (20pt width, 2pt spacing, 4pt trailing padding)
            // as ProcessTabRow so Play, Stop, and Restart icons align on one vertical axis.
            HStack(spacing: 2) {
                if hasRunning {
                    SidebarActionIconButton(
                        glyph: .stop,
                        accessibilityLabel: "Stop \(project.displayName)",
                        helpText: "Stop Project",
                        isSelectedRow: false,
                        isPrimaryTone: true,
                        action: { workspace.stopProject(id: project.id) }
                    )

                    SidebarActionIconButton(
                        glyph: .reload,
                        accessibilityLabel: "Reload and restart \(project.displayName)",
                        helpText: "Reload & Restart Project",
                        isSelectedRow: false,
                        isPrimaryTone: true,
                        action: { workspace.restartProject(id: project.id) }
                    )
                } else {
                    SidebarActionIconButton(
                        glyph: .play,
                        accessibilityLabel: "Run \(project.displayName)",
                        helpText: "Run Project",
                        isSelectedRow: false,
                        isPrimaryTone: true,
                        action: { workspace.runProject(id: project.id) }
                    )
                }
            }
        }
        .padding(.leading, 6)
        .padding(.trailing, 4)
        .frame(height: 24)
        .contextMenu {
            // Fixed item order across all states; unavailable commands stay dimmed rather than disappearing.
            Button("Open All Panes") {
                workspace.activateProject(id: project.id, additive: false)
            }
            .disabled(entries.isEmpty)
            Button("Append All Panes") {
                workspace.activateProject(id: project.id, additive: true)
            }
            .disabled(entries.isEmpty)
            Button("Hide Project Panes") {
                workspace.deactivateProject(id: project.id)
            }
            .disabled(!hasActivePane)
            Divider()
            Button("Run Project") {
                workspace.runProject(id: project.id)
            }
            .disabled(allRunning)
            Button("Stop Project") {
                workspace.stopProject(id: project.id)
            }
            .disabled(!hasRunning)
            Button("Reload & Restart Project") {
                workspace.restartProject(id: project.id)
            }
            .disabled(entries.isEmpty && !hasRunning)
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

private struct ProcessTabRow: View {
    let entry: ProcfileEntry
    let session: ProcessSession?
    let isFocused: Bool
    let isActive: Bool
    let onSelect: (_ additive: Bool) -> Void
    let onDeactivate: () -> Void
    let onStop: () -> Void
    let onRestart: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    private var status: ProcessStatus {
        session?.status ?? .stopped
    }

    private var hasWarning: Bool {
        session?.hasWarning ?? false
    }

    private var isStarting: Bool {
        session?.isStarting ?? false
    }

    private var programStatus: ProgramStatusRecord? {
        session?.programStatus
    }

    private var terminalProgress: TerminalProgress? {
        session?.terminalProgress
    }

    private var portsText: String? {
        guard status.isRunning, let ports = session?.detectedPorts, !ports.isEmpty else {
            return nil
        }
        return ports.map { ":\($0)" }.joined(separator: " ")
    }

    var body: some View {
        HStack(spacing: 0) {
            Button {
                let additive = NSEvent.modifierFlags.contains(.command)
                onSelect(additive)
            } label: {
                HStack(spacing: 5) {
                    statusGlyph
                        .frame(width: 12, alignment: .center)

                    HStack(alignment: .firstTextBaseline, spacing: 0) {
                        Text(entry.name)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(isFocused ? Color.white : Color.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)

                        if let portsText {
                            Text(portsText)
                                .font(.system(size: 12))
                                .monospacedDigit()
                                .foregroundStyle(isFocused ? Color.white.opacity(0.75) : Color.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }

                    Spacer(minLength: 4)

                    statusBadge
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // Same 20pt button width and 2pt spacing as project headers for razor-sharp right alignment.
            HStack(spacing: 2) {
                if status.isActiveOrStopping {
                    SidebarActionIconButton(
                        glyph: .stop,
                        accessibilityLabel: "Stop \(entry.name)",
                        helpText: status == .stopping ? "Stopping…" : "Stop",
                        isSelectedRow: isFocused,
                        isPrimaryTone: false,
                        isDisabled: status == .stopping,
                        action: onStop
                    )

                    SidebarActionIconButton(
                        glyph: .reload,
                        accessibilityLabel: "Restart \(entry.name)",
                        helpText: "Restart",
                        isSelectedRow: isFocused,
                        isPrimaryTone: false,
                        isDisabled: status == .stopping,
                        action: onRestart
                    )
                } else {
                    SidebarActionIconButton(
                        glyph: .play,
                        accessibilityLabel: "Start \(entry.name)",
                        helpText: "Start",
                        isSelectedRow: isFocused,
                        isPrimaryTone: false,
                        isDisabled: false,
                        action: onRestart
                    )
                }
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
        .contextMenu {
            // Fixed item order across all states; unavailable commands stay dimmed rather than disappearing.
            Button("Open in Split") {
                onSelect(true)
            }
            .disabled(isActive)
            Button("Hide Pane") {
                onDeactivate()
            }
            .disabled(!isActive)
            Divider()
            Button("Start") {
                onRestart()
            }
            .disabled(status.isActiveOrStopping)
            Button("Stop") {
                onStop()
            }
            .disabled(!status.isRunning)
            Button("Restart") {
                onRestart()
            }
            .disabled(status == .stopping)
            Divider()
            Button("Copy Last Error") {
                if let excerpt = session?.lastErrorExcerpt, !excerpt.isEmpty {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(excerpt, forType: .string)
                }
            }
            .disabled((session?.lastErrorExcerpt ?? "").isEmpty)
            Button("Copy Log Path") {
                if let logURL = session?.logFileURL {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(logURL.path, forType: .string)
                }
            }
            .disabled(session?.logFileURL == nil)
        }
    }

    @ViewBuilder
    private var statusGlyph: some View {
        switch status {
        case .running:
            if hasWarning {
                ProrabIcon(glyph: .statusWarning, size: 11)
                    .foregroundStyle(isFocused ? Color.white : Color.orange)
            } else if isStarting {
                ProrabIcon(glyph: .statusRunning, size: 12)
                    .foregroundStyle(isFocused ? Color.white.opacity(0.6) : Color.secondary)
            } else {
                ProrabIcon(glyph: .statusRunning, size: 12)
                    .foregroundStyle(isFocused ? Color.white : Color.green)
            }
        case .needsAttention:
            ProrabIcon(glyph: .statusAttention, size: 12)
                .foregroundStyle(isFocused ? Color.white : Color.orange)
        case .programError:
            ProrabIcon(glyph: .statusError, size: 12)
                .foregroundStyle(isFocused ? Color.white : Color.red)
        case .stopping:
            ProrabIcon(glyph: .statusStopping, size: 11)
                .foregroundStyle(isFocused ? Color.white.opacity(0.8) : Color.secondary)
        case .buildError:
            ProrabIcon(glyph: .statusError, size: 12)
                .foregroundStyle(isFocused ? Color.white : Color.red)
        case let .exited(code):
            if code != 0 {
                ProrabIcon(glyph: .statusError, size: 12)
                    .foregroundStyle(isFocused ? Color.white : Color.red)
            } else {
                ProrabIcon(glyph: .statusDone, size: 11, gridStrokeWidth: 1.7)
                    .foregroundStyle(isFocused ? Color.white.opacity(0.85) : Color.secondary)
            }
        case .stopped:
            ProrabIcon(glyph: .statusStopped, size: 11, gridStrokeWidth: 1.5)
                .foregroundStyle(isFocused ? Color.white.opacity(0.8) : Color.secondary)
        }
    }

    @ViewBuilder
    private var statusBadge: some View {
        switch status {
        case let .needsAttention(kind):
            if programStatus?.state != .blocked, let tp = terminalProgress, tp.state == .pause {
                Text(tp.progress.map { "PAUSE \($0)%" } ?? "PAUSE")
                    .font(.system(size: 10, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(isFocused ? Color.white : Color.orange)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            } else {
                Text(kind.sidebarLabel)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(isFocused ? Color.white : Color.orange)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
        case .programError:
            if programStatus?.state != .error, let tp = terminalProgress, tp.state == .error, let pct = tp.progress {
                Text("ERR \(pct)%")
                    .font(.system(size: 10, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(isFocused ? Color.white : Color.red)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            } else {
                Text("ERR")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(isFocused ? Color.white : Color.red)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
        case let .buildError(count):
            Text("ERR[\(count)]")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(isFocused ? Color.white : Color.red)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        case let .exited(code):
            Text("EXITED[\(code)]")
                .font(.system(size: 10, weight: code == 0 ? .regular : .semibold))
                .foregroundStyle(isFocused ? Color.white : (code == 0 ? Color.secondary : Color.red))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        case .running:
            if programStatus?.state == .working, let progress = programStatus?.progress {
                Text("\(progress)%")
                    .font(.system(size: 10))
                    .monospacedDigit()
                    .foregroundStyle(isFocused ? Color.white : Color.secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            } else if let tp = terminalProgress {
                terminalProgressBadge(tp)
            } else {
                EmptyView()
            }
        case .stopping, .stopped:
            EmptyView()
        }
    }

    @ViewBuilder
    private func terminalProgressBadge(_ tp: TerminalProgress) -> some View {
        let color: Color = isFocused ? .white : .secondary
        if let pct = tp.progress {
            Text("\(pct)%")
                .font(.system(size: 10))
                .monospacedDigit()
                .foregroundStyle(color)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        } else if tp.state == .indeterminate {
            Text("…")
                .font(.system(size: 10))
                .foregroundStyle(color)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    private var backgroundColor: Color {
        if isFocused {
            return Color.accentColor
        }
        if isActive {
            return Color.accentColor.opacity(colorScheme == .dark ? 0.22 : 0.14)
        }
        return Color.clear
    }
}

private struct SidebarActionIconButton: View {
    let glyph: ProrabGlyph
    let accessibilityLabel: String
    let helpText: String
    let isSelectedRow: Bool
    let isPrimaryTone: Bool
    var isDisabled: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ProrabIcon(glyph: glyph, size: isPrimaryTone ? 13 : 12)
                .foregroundStyle(iconColor)
                .frame(width: 20, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .accessibilityLabel(accessibilityLabel)
        .help(helpText)
    }

    private var iconColor: AnyShapeStyle {
        if isSelectedRow {
            return isDisabled
                ? AnyShapeStyle(Color.white.opacity(0.4))
                : AnyShapeStyle(Color.white)
        }
        if isDisabled {
            return AnyShapeStyle(.quaternary)
        }
        return isPrimaryTone ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary)
    }
}
