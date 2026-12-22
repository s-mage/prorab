import AppKit
import SwiftUI
import VilicusCore

/// SwiftUI bridge hosting `TerminalNSView` for a live `ProcessSession`.
/// https://developer.apple.com/documentation/swiftui/nsviewrepresentable
struct TerminalView: NSViewRepresentable {
    let session: ProcessSession
    let onRestartRequested: () -> Void

    func makeNSView(context: Context) -> TerminalNSView {
        let view = TerminalNSView()
        view.attach(session: session, onRestartRequested: onRestartRequested)
        return view
    }

    func updateNSView(_ nsView: TerminalNSView, context: Context) {
        nsView.attach(session: session, onRestartRequested: onRestartRequested)
    }
}
