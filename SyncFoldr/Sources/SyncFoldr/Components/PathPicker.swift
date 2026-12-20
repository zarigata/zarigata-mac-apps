import AppKit
import UniformTypeIdentifiers

/// Native folder picker helpers used by the job sheet.
@MainActor
enum PathPicker {
    static func chooseFolder(title: String, prompt: String, initialDirectory: String? = nil) -> String? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.prompt = prompt
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = true
        panel.showsHiddenFiles = false
        if let initialDirectory, !initialDirectory.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: initialDirectory, isDirectory: true)
        }
        return panel.runModal() == .OK ? panel.url?.path : nil
    }

    static func chooseFile(title: String, prompt: String, initialDirectory: String? = nil) -> String? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.prompt = prompt
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        if let initialDirectory, !initialDirectory.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: initialDirectory, isDirectory: true)
        }
        return panel.runModal() == .OK ? panel.url?.path : nil
    }
}
