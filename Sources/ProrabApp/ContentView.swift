import SwiftUI
import ProrabCore

/// Shared height for the top bar across both the sidebar title strip (`● ● ● Prorab`) and
/// the top row of terminal pane headers so they align vertically with the traffic lights (center y = 16 pt)
/// and their bottom dividers form one continuous horizontal line.
enum ProrabChrome {
    static let topBarHeight: CGFloat = 32
    static let trafficLightInset: CGFloat = 78
}

/// Uses HSplitView extending into the full-size content area (with `.windowStyle(.hiddenTitleBar)`).
/// `.ignoresSafeArea(.all, edges: .top)` is applied directly to each split pane because HSplitView
/// propagates the 32 pt titlebar safe-area inset into its child NSHostingViews independently.
/// https://developer.apple.com/documentation/swiftui/hsplitview
struct ContentView: View {
    var workspace: WorkspaceState
    @Binding var isSidebarVisible: Bool
    @Environment(\.colorScheme) private var colorScheme

    private var surfaceBackground: Color {
        ProrabPalette.surfaceBackground(for: colorScheme)
    }

    var body: some View {
        Group {
            if workspace.projects.isEmpty {
                WelcomeEmptyView(workspace: workspace)
                    .ignoresSafeArea(.all, edges: .top)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(surfaceBackground)
            } else {
                HSplitView {
                    if isSidebarVisible {
                        SidebarView(workspace: workspace)
                            .ignoresSafeArea(.all, edges: .top)
                            .frame(minWidth: 230, idealWidth: 270, maxWidth: 420)
                            .background(surfaceBackground)
                    }

                    ProcessDetailView(workspace: workspace, isSidebarVisible: isSidebarVisible)
                        .ignoresSafeArea(.all, edges: .top)
                        .frame(minWidth: 460, maxWidth: .infinity, maxHeight: .infinity)
                        .background(surfaceBackground)
                }
            }
        }
        .onAppear {
            syncColorScheme(colorScheme)
        }
        .onChange(of: colorScheme) { _, newScheme in
            syncColorScheme(newScheme)
        }
    }

    private func syncColorScheme(_ scheme: ColorScheme) {
        workspace.setColorScheme(scheme == .dark ? .dark : .light)
    }
}

/// Clean single-pane welcome state shown when no Procfiles have been registered yet.
private struct WelcomeEmptyView: View {
    var workspace: WorkspaceState
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 0) {
            TitlebarInteractionView()
                .frame(height: ProrabChrome.topBarHeight)

            if let storageError = workspace.storageError {
                HStack(spacing: 6) {
                    ProrabIcon(glyph: .statusWarning, size: 12)
                        .foregroundStyle(.orange)
                    Text(storageError)
                        .font(.system(size: 12))
                        .foregroundStyle(.primary)
                    Spacer(minLength: 8)
                    Button {
                        workspace.storageError = nil
                    } label: {
                        ProrabIcon(glyph: .close, size: 10)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss error")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.orange.opacity(0.14))
            }

            Spacer(minLength: 0)

            VStack(spacing: 20) {
                ProrabLogoView(variant: .header, height: 56)

                VStack(spacing: 8) {
                    Button {
                        workspace.addProjects(urls: ProcfilePicker.pickFiles())
                    } label: {
                        HStack(spacing: 6) {
                            ProrabIcon(glyph: .plus, size: 12, gridStrokeWidth: 1.8)
                            Text("Add Procfile…")
                                .font(.system(size: 13, weight: .medium))
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(ProrabPalette.vermilion)
                    .controlSize(.large)

                    Text("or press ⌘O")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(24)

            Spacer(minLength: 0)

            if let removed = workspace.lastRemovedProject {
                Divider()
                HStack(spacing: 8) {
                    Text("Removed \(removed.project.displayName)")
                        .font(.system(size: 12))
                        .foregroundStyle(.primary)
                    Spacer(minLength: 8)
                    Button("Undo") {
                        workspace.undoLastRemoval()
                    }
                    .buttonStyle(.borderless)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(ProrabPalette.vermilionText(for: colorScheme))
                    Button {
                        workspace.dismissUndoBanner()
                    } label: {
                        ProrabIcon(glyph: .close, size: 10)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss undo notice")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            }
        }
    }
}
