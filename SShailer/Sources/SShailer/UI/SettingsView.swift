import Core
import SwiftUI

/// Preferences window (⌘,). `knownHostsPath` applies at the next launch.
struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        TabView {
            Form {
                Toggle("Reopen tabs at launch", isOn: $settings.value.reopenTabs)
                TextField("Default username", text: $settings.value.defaultUsername)
                TextField("known_hosts path", text: $settings.value.knownHostsPath)
                    .textFieldStyle(.roundedBorder)
                Section("Safety") {
                    Toggle("Command Guard: confirm destructive commands", isOn: $settings.value.guardCommands)
                    Toggle("Paste Guardian: review multi-line or risky pastes", isOn: $settings.value.guardPastes)
                    Toggle("Secret Masker: mask secrets in the timeline and Copilot", isOn: $settings.value.maskSecrets)
                }
                Section {
                    Toggle("Host Radar: probe saved hosts for reachability", isOn: $settings.value.hostRadar)
                        .onChange(of: settings.value.hostRadar) { _, _ in model.refreshForwards() }
                } footer: {
                    Text("Radar opens a TCP connection to every saved host every 30 seconds.")
                }
                UpdateSection()
            }
            .formStyle(.grouped)
            .tabItem { Label("General", systemImage: "gearshape") }

            Form {
                TextField("Font name", text: $settings.value.fontName, prompt: Text("Menlo"))
                    .textFieldStyle(.roundedBorder)
                Stepper(value: $settings.value.fontSize, in: 8...24, step: 1) {
                    Text("Font size \(Int(settings.value.fontSize))")
                }
                Picker("Theme", selection: $settings.value.theme) {
                    ForEach(TerminalTheme.all) { Text($0.name).tag($0.name) }
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("Terminal", systemImage: "terminal") }

            AISettingsTab()
                .tabItem { Label("AI", systemImage: "sparkles") }

            ImportSettingsTab()
                .tabItem { Label("Import", systemImage: "tray.and.arrow.down") }
        }
        .frame(width: 520, height: 540)
    }
}
