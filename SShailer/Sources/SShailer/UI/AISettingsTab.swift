import AIKit
import Core
import SwiftUI

/// The AI tab of Preferences: which local server, which model, how much terminal goes into a prompt.
struct AISettingsTab: View {
    @Environment(AppModel.self) private var model
    @State private var detecting = false
    @State private var detectionNote = ""

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            Section("Server") {
                Picker("Provider", selection: $settings.value.ai.provider) {
                    Text(AISettings.ollama).tag(AISettings.ollama)
                    Text("OpenAI-compatible (LM Studio, llama.cpp, vLLM…)").tag(AISettings.openAI)
                }
                .onChange(of: settings.value.ai.provider) { _, provider in
                    if provider == AISettings.ollama, settings.value.ai.baseURL.hasPrefix("http://127.0.0.1:1234") {
                        settings.value.ai.baseURL = AISettings().baseURL
                    }
                }
                TextField("Endpoint", text: $settings.value.ai.baseURL, prompt: Text("http://127.0.0.1:11434"))
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Button("Detect local servers") { detect() }
                        .disabled(detecting)
                    if detecting { ProgressView().controlSize(.small) }
                    Text(detectionNote)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Toggle("Local models only", isOn: $settings.value.ai.localOnly)
                Text("With it on, prompts are refused when the endpoint is not this Mac.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Model") {
                TextField("Model", text: $settings.value.ai.model, prompt: Text("first model the server lists"))
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Text("Temperature")
                    Slider(value: $settings.value.ai.temperature, in: 0...1.5, step: 0.1)
                    Text(String(format: "%.1f", settings.value.ai.temperature))
                        .monospacedDigit()
                        .frame(width: 28)
                }
                Stepper(value: $settings.value.ai.contextLines, in: 10...500, step: 10) {
                    Text("Context: last \(settings.value.ai.contextLines) lines")
                }
                Text("Terminal text is redacted (passwords, tokens, keys) before it is sent. Copilot history is kept in memory only.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func detect() {
        detecting = true
        detectionNote = "Probing ports 11434, 1234, 8080, 8000…"
        Task {
            let found = await Copilot.discover()
            detecting = false
            guard let first = found.first else {
                detectionNote = "Nothing found. Start Ollama or LM Studio."
                return
            }
            model.settings.value.ai.provider = first.provider
            model.settings.value.ai.baseURL = first.baseURL
            detectionNote = "Found: " + found.map { $0.baseURL }.joined(separator: ", ")
        }
    }
}
