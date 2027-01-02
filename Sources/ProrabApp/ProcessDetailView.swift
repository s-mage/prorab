import AppKit
import SwiftUI
import ProrabCore

/// Adaptive multi-pane terminal grid hosting all currently active (visible) processes.
/// Top-row pane headers share `ProrabChrome.topBarHeight` so they align cleanly with `● ● ● Prorab`.
/// Uses crisp hairline dividers instead of bordered cards (per AGENTS.md).
struct ProcessDetailView: View {
    var workspace: WorkspaceState
    var isSidebarVisible: Bool

    var body: some View {
        let active = workspace.activeProcesses

        if active.isEmpty {
            VStack(spacing: 0) {
                TitlebarInteractionView()
                    .frame(height: ProrabChrome.topBarHeight)
                Divider()
                emptyState
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            GeometryReader { geometry in
                let layout = TerminalGridLayout.compute(
                    paneCount: active.count,
                    availableWidth: max(1, geometry.size.width),
                    availableHeight: max(1, geometry.size.height)
                )

                if layout.needsVerticalScroll {
                    ScrollView(.vertical) {
                        gridContent(active: active, layout: layout)
                    }
                } else {
                    gridContent(active: active, layout: layout)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                }
            }
        }
    }

    private func gridContent(active: [ProcessSelection], layout: TerminalGridLayout) -> some View {
        let isMultiPane = active.count > 1
        let showProjectPrefix = !isMultiPane || !workspace.allActivePanesShareOneProject

        return VStack(spacing: 0) {
            ForEach(Array(layout.rows.enumerated()), id: \.offset) { rowOffset, paneIndices in
                if rowOffset > 0 {
                    Divider()
                }

                HStack(spacing: 0) {
                    ForEach(Array(paneIndices.enumerated()), id: \.element) { colOffset, paneIndex in
                        if colOffset > 0 {
                            Divider()
                        }

                        let selection = active[paneIndex]
                        let needsTrafficLightInset = !isSidebarVisible && rowOffset == 0 && colOffset == 0
                        TerminalPaneView(
                            workspace: workspace,
                            selection: selection,
                            isMultiPane: isMultiPane,
                            showProjectPrefix: showProjectPrefix,
                            isFocused: workspace.focusedProcess == selection,
                            isTopRow: rowOffset == 0,
                            needsTrafficLightInset: needsTrafficLightInset
                        )
                        .id(selection)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()
                    }
                }
                .frame(height: layout.needsVerticalScroll ? layout.rowHeight : nil)
                .frame(maxHeight: layout.needsVerticalScroll ? nil : .infinity)
            }
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        VStack(spacing: 14) {
            ProrabLogoView(variant: .header, height: 42)

            if workspace.projects.isEmpty {
                Text("Click “Add Procfile…” to register a project.")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            } else {
                Text("Click a process tab to view it, Cmd+Click to open alongside, or click a project name to show/hide all its tabs.")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }
        }
        .padding(24)
    }
}

private struct TerminalPaneView: View {
    var workspace: WorkspaceState
    let selection: ProcessSelection
    let isMultiPane: Bool
    let showProjectPrefix: Bool
    let isFocused: Bool
    let isTopRow: Bool
    let needsTrafficLightInset: Bool

    @State private var copiedFeedback: String?
    @State private var isKeyboardFocused = false
    @State private var terminalRefocusToken: UInt64 = 0

    var body: some View {
        if let details = workspace.details(for: selection) {
            let project = details.project
            let entry = details.entry
            let session = workspace.session(for: selection)
            let issues = workspace.parseIssues[project.id] ?? []

            VStack(alignment: .leading, spacing: 0) {
                paneHeader(project: project, entry: entry, session: session)

                // Accent line appears only when this terminal actually has keyboard focus.
                if isMultiPane && isKeyboardFocused {
                    Rectangle()
                        .fill(Color.accentColor)
                        .frame(height: 2)
                } else {
                    Divider()
                }

                if !isMultiPane && !issues.isEmpty {
                    issuesBanner(issues)
                    Divider()
                }

                if let session, session.isSearchVisible {
                    TerminalFindBar(
                        session: session,
                        onClose: {
                            session.closeSearch()
                            terminalRefocusToken &+= 1
                        }
                    )
                    Divider()
                }

                if let session {
                    TerminalView(
                        session: session,
                        fontSize: CGFloat(workspace.terminalFontSize),
                        isFocusedPane: isFocused,
                        refocusToken: terminalRefocusToken &+ (isFocused ? workspace.focusRequestToken : 0),
                        onDidFocus: {
                            if workspace.focusedProcess != selection {
                                workspace.focusProcess(selection)
                            }
                        },
                        onKeyboardFocusChanged: { focused in
                            isKeyboardFocused = focused
                        },
                        onRestartRequested: {
                            workspace.restartProcess(selection: selection)
                        }
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView(
                        "Not Running",
                        systemImage: "terminal",
                        description: Text("Click Start to launch \(entry.name).")
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        workspace.focusProcess(selection)
                    }
                }
            }
        }
    }

    private func paneHeader(
        project: ProjectEntry,
        entry: ProcfileEntry,
        session: ProcessSession?
    ) -> some View {
        let status = session?.status ?? .stopped
        let leadingPadding: CGFloat = needsTrafficLightInset ? ProrabChrome.trafficLightInset : (isMultiPane ? 10 : 12)
        let trailingPadding: CGFloat = isMultiPane ? 8 : 10

        return HStack(spacing: isMultiPane ? 6 : 10) {
            // Unified 12pt typography: bold process name, monospace command, green Running, normal rest.
            // Omits repeated project prefix in multi-pane mode when all visible panes share one project.
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                if showProjectPrefix {
                    Text(project.displayName)
                        .foregroundStyle(isFocused || !isMultiPane ? .primary : .secondary)
                        .lineLimit(1)
                    Text("/")
                        .foregroundStyle(.secondary)
                }

                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    Text(entry.name)
                        .fontWeight(.semibold)
                        .foregroundStyle(isFocused || !isMultiPane ? .primary : .secondary)
                        .lineLimit(1)

                    if status.isRunning, let ports = session?.detectedPorts, !ports.isEmpty {
                        Text(ports.map { ":\($0)" }.joined(separator: " "))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            .contentShape(Rectangle())
            .onTapGesture {
                workspace.focusProcess(selection)
            }

            statusLabel(
                status: status,
                isStarting: session?.isStarting ?? false,
                hasWarning: session?.hasWarning ?? false,
                programStatus: session?.programStatus,
                terminalProgress: session?.terminalProgress,
                sdNotifyState: session?.sdNotifyState
            )
            .fixedSize(horizontal: true, vertical: false)

            if let summary = session?.programStatus?.displaySummary, !summary.isEmpty {
                Text(summary)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            } else if !isMultiPane {
                Text(entry.command)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }

            Spacer(minLength: 4)

            if let copiedFeedback {
                Text(copiedFeedback)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            // Icon-only actions in all states (single-pane and multi-pane), no hover boxes.
            // Stop/start/restart live on sidebar tabs and Process menu shortcuts.
            HStack(spacing: 4) {
                if let excerpt = session?.lastErrorExcerpt, !excerpt.isEmpty {
                    PaneActionButton(
                        glyph: .copyError,
                        helpText: "Copy Last Error",
                        tint: .red,
                        action: { copyToPasteboard(excerpt, feedback: "Copied error") }
                    )
                }

                if let logURL = session?.logFileURL {
                    PaneActionButton(
                        glyph: .copyLog,
                        helpText: "Copy Log Path",
                        action: { copyToPasteboard(logURL.path, feedback: "Copied log path") }
                    )
                }

                PaneActionButton(
                    glyph: .close,
                    helpText: "Hide Pane (keeps process running)",
                    action: { workspace.deactivateProcess(selection) }
                )
            }
        }
        .font(.system(size: 12))
        .padding(.leading, leadingPadding)
        .padding(.trailing, trailingPadding)
        .frame(height: isTopRow ? ProrabChrome.topBarHeight : 28)
        .background {
            if isTopRow {
                TitlebarInteractionView()
            }
        }
    }

    @ViewBuilder
    private func statusLabel(
        status: ProcessStatus,
        isStarting: Bool,
        hasWarning: Bool,
        programStatus: ProgramStatusRecord?,
        terminalProgress: TerminalProgress?,
        sdNotifyState: SdNotifyLifecycle?
    ) -> some View {
        switch status {
        case .running:
            if programStatus?.state == .working, let progress = programStatus?.progress {
                Text("Running \(progress)%")
                    .monospacedDigit()
                    .foregroundStyle(.green)
            } else if programStatus?.state == .done {
                Text("Done")
                    .foregroundStyle(.green)
            } else if sdNotifyState == .reloading {
                Text("Reloading…")
                    .foregroundStyle(.green)
            } else if isStarting {
                Text("Starting…")
                    .foregroundStyle(.secondary)
            } else if let tp = terminalProgress {
                switch tp.state {
                case .set:
                    if let pct = tp.progress {
                        Text("Running \(pct)%")
                            .monospacedDigit()
                            .foregroundStyle(.green)
                    } else {
                        Text("Running")
                            .foregroundStyle(.green)
                    }
                case .indeterminate:
                    Text("Working…")
                        .foregroundStyle(.green)
                case .pause, .error:
                    Text("Running")
                        .foregroundStyle(.green)
                }
            } else if hasWarning {
                Text(isMultiPane ? "Warning" : "Running (warning)")
                    .foregroundStyle(.orange)
            } else {
                Text("Running")
                    .foregroundStyle(.green)
            }
        case let .needsAttention(kind):
            if programStatus?.state != .blocked, let tp = terminalProgress, tp.state == .pause {
                if let pct = tp.progress {
                    Text("Paused \(pct)%")
                        .monospacedDigit()
                        .foregroundStyle(.orange)
                } else {
                    Text("Paused")
                        .foregroundStyle(.orange)
                }
            } else if let progress = programStatus?.progress {
                Text("\(kind.headerLabel) \(progress)%")
                    .monospacedDigit()
                    .foregroundStyle(.orange)
            } else {
                Text(kind.headerLabel)
                    .foregroundStyle(.orange)
            }
        case .programError:
            if programStatus?.state != .error, let tp = terminalProgress, tp.state == .error, let pct = tp.progress {
                Text("Error \(pct)%")
                    .monospacedDigit()
                    .foregroundStyle(.red)
            } else {
                Text("Error")
                    .foregroundStyle(.red)
            }
        case .stopping:
            Text("Stopping…")
                .foregroundStyle(.secondary)
        case let .buildError(count):
            Text("ERR[\(count)]")
                .foregroundStyle(.red)
        case let .exited(code):
            Text("EXITED[\(code)]")
                .foregroundStyle(code == 0 ? Color.secondary : Color.red)
        case .stopped:
            Text("Stopped")
                .foregroundStyle(.secondary)
        }
    }

    private func issuesBanner(_ issues: [ProcfileIssue]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(issues) { issue in
                HStack(spacing: 6) {
                    ProrabIcon(glyph: .statusWarning, size: 10)
                        .foregroundStyle(.orange)
                    Text("Procfile line \(issue.lineNumber): \(issue.message)")
                        .font(.system(size: 11))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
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

private struct TerminalFindBar: View {
    var session: ProcessSession
    let onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var isFieldFocused: Bool

    private var queryBinding: Binding<String> {
        Binding(
            get: { session.searchQuery },
            set: { session.updateSearchQuery($0) }
        )
    }

    private var matchCounterText: String {
        guard !session.searchQuery.isEmpty else { return "" }
        if session.searchTotalMatches == 0 {
            return "No matches"
        }
        if let index = session.searchSelectedIndex {
            return "\(index + 1) / \(session.searchTotalMatches)"
        }
        return "\(session.searchTotalMatches)"
    }

    var body: some View {
        HStack(spacing: 6) {
            ProrabIcon(glyph: .search, size: 12)
                .foregroundStyle(.secondary)

            TextField("Find in output…", text: queryBinding)
                .textFieldStyle(.plain)
                .font(.system(size: 12, design: .monospaced))
                .focused($isFieldFocused)
                .onSubmit {
                    if NSEvent.modifierFlags.contains(.shift) {
                        session.findPreviousMatch()
                    } else {
                        session.findNextMatch()
                    }
                }
                .onKeyPress(.escape) {
                    onClose()
                    return .handled
                }

            if !matchCounterText.isEmpty {
                Text(matchCounterText)
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(
                        session.searchTotalMatches == 0
                            ? ProrabPalette.vermilionText(for: colorScheme)
                            : Color.secondary
                    )
                    .fixedSize(horizontal: true, vertical: false)
            }

            HStack(spacing: 2) {
                PaneActionButton(
                    glyph: .chevronUp,
                    helpText: "Find Next (older match, ⌘G)",
                    isDisabled: session.searchTotalMatches == 0,
                    action: { session.findNextMatch() }
                )

                PaneActionButton(
                    glyph: .chevronDown,
                    helpText: "Find Previous (newer match, ⇧⌘G)",
                    isDisabled: session.searchTotalMatches == 0,
                    action: { session.findPreviousMatch() }
                )

                PaneActionButton(
                    glyph: .close,
                    helpText: "Close Find (Esc)",
                    action: onClose
                )
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(ProrabPalette.surfaceBackground(for: colorScheme))
        .onAppear {
            isFieldFocused = true
        }
        .onChange(of: session.searchFocusTrigger) {
            isFieldFocused = true
        }
    }
}

private struct PaneActionButton: View {
    let glyph: ProrabGlyph
    let helpText: String
    var tint: Color = .primary
    var isDisabled: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ProrabIcon(glyph: glyph, size: 13)
                .foregroundStyle(isDisabled ? AnyShapeStyle(.quaternary) : AnyShapeStyle(tint))
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .accessibilityLabel(helpText)
        .help(helpText)
    }
}
