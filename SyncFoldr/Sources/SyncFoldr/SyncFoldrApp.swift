import SwiftUI
import SyncFoldrCore

@main
struct SyncFoldrApp: App {
    @StateObject private var model: AppModel
    @Environment(\.openWindow) private var openWindow

    init() {
        let state = AppModel.shared
        _model = StateObject(wrappedValue: state)
    }

    var body: some Scene {
        WindowGroup("SyncFoldr", id: "main") {
            RootView()
                .environmentObject(model)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1120, height: 740)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Add backup") {
                    model.openMainWindow(openWindow)
                    model.requestAddJob()
                }
                .keyboardShortcut("n", modifiers: .command)
            }
            CommandGroup(after: .newItem) {
                Button("Back up now") {
                    model.openMainWindow(openWindow)
                    model.syncNowSelected()
                }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(model.selectedJob == nil)
            }
        }

        MenuBarExtra {
            MenuBarContentView()
                .environmentObject(model)
        } label: {
            MenuBarStatusIcon(model: model)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environmentObject(model)
                .frame(width: 640, height: 520)
        }
    }
}
