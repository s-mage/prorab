import SwiftUI
import VilicusCore

/// Shared height for the top bar across both the sidebar title strip (`● ● ● Vilicus`) and
/// the top row of terminal pane headers so they align vertically with the traffic lights (center y = 16 pt)
/// and their bottom dividers form one continuous horizontal line.
enum VilicusChrome {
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

    var body: some View {
        HSplitView {
            if isSidebarVisible {
                SidebarView(workspace: workspace)
                    .ignoresSafeArea(.all, edges: .top)
                    .frame(minWidth: 230, idealWidth: 270, maxWidth: 420)
                    .background(Color(nsColor: .windowBackgroundColor))
            }

            ProcessDetailView(workspace: workspace, isSidebarVisible: isSidebarVisible)
                .ignoresSafeArea(.all, edges: .top)
                .frame(minWidth: 460, maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .textBackgroundColor))
        }
    }
}
