import AppKit
import SwiftUI

/// Transparent AppKit background view placed behind custom top bars so dragging empty top-bar space
/// moves the window and double-clicking performs the standard macOS titlebar action (Zoom/Fill or Minimize).
struct TitlebarInteractionView: NSViewRepresentable {
    func makeNSView(context: Context) -> TitlebarDragNSView {
        TitlebarDragNSView()
    }

    func updateNSView(_ nsView: TitlebarDragNSView, context: Context) {}
}

final class TitlebarDragNSView: NSView {
    override func mouseDown(with event: NSEvent) {
        guard let window else {
            super.mouseDown(with: event)
            return
        }

        if event.clickCount == 2 {
            let action = UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") ?? "Maximize"
            switch action {
            case "Minimize":
                window.performMiniaturize(nil)
            case "None":
                break
            default:
                window.performZoom(nil)
            }
            return
        }

        window.performDrag(with: event)
    }
}
