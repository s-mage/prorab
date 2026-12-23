import AppKit

/// Opens a standard macOS Finder file-chooser dialog for selecting one or more Procfiles.
/// Note: we intentionally do NOT set `allowedContentTypes`, because Procfiles are usually
/// extensionless ("Procfile", "Procfile.dev") and Finder would otherwise dim them.
/// https://developer.apple.com/documentation/appkit/nsopenpanel
@MainActor
enum ProcfilePicker {
    static func pickFiles() -> [URL] {
        let panel = NSOpenPanel()
        panel.title = "Add Procfile"
        panel.prompt = "Add"
        panel.message = "Choose one or more Procfile files (e.g. Procfile, Procfile.dev)."
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = false
        panel.resolvesAliases = true

        guard panel.runModal() == .OK else {
            return []
        }
        return panel.urls
    }
}
