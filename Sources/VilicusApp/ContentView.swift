import SwiftUI
import VilicusCore

/// Uses HSplitView directly under the standard macOS title bar instead of NavigationSplitView.
/// On macOS 27, NavigationSplitView injects a sidebar safe-area toolbar offset that left empty
/// space above the first group, created a toolbar seam, and shifted SwiftUI ScrollView hover
/// tracking coordinates. Both panes use opaque semantic system backgrounds so enabled text
/// stays crisp and never reads as disabled.
/// https://developer.apple.com/documentation/swiftui/hsplitview
struct ContentView: View {
    var workspace: WorkspaceState
    @Binding var isSidebarVisible: Bool

    var body: some View {
        HSplitView {
            if isSidebarVisible {
                SidebarView(workspace: workspace)
                    .frame(minWidth: 230, idealWidth: 270, maxWidth: 420)
                    .background(Color(nsColor: .windowBackgroundColor))
            }

            ProcessDetailView(workspace: workspace)
                .frame(minWidth: 460, maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .textBackgroundColor))
        }
    }
}
