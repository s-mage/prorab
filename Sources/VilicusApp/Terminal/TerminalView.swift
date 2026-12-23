import AppKit
import SwiftUI
import VilicusCore

/// SwiftUI bridge hosting `TerminalNSView` for a live `ProcessSession`.
/// https://developer.apple.com/documentation/swiftui/nsviewrepresentable
struct TerminalView: NSViewRepresentable {
    let session: ProcessSession
    let fontSize: CGFloat
    let isFocusedPane: Bool
    let onDidFocus: () -> Void
    let onKeyboardFocusChanged: (Bool) -> Void
    let onRestartRequested: () -> Void

    func makeNSView(context: Context) -> TerminalNSView {
        let view = TerminalNSView(fontSize: fontSize)
        view.attach(
            session: session,
            isFocusedPane: isFocusedPane,
            onDidFocus: onDidFocus,
            onKeyboardFocusChanged: onKeyboardFocusChanged,
            onRestartRequested: onRestartRequested
        )
        return view
    }

    func updateNSView(_ nsView: TerminalNSView, context: Context) {
        nsView.updateFontSize(fontSize)
        nsView.attach(
            session: session,
            isFocusedPane: isFocusedPane,
            onDidFocus: onDidFocus,
            onKeyboardFocusChanged: onKeyboardFocusChanged,
            onRestartRequested: onRestartRequested
        )
    }
}
