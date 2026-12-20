import AppKit
import Core
import SwiftUI
import UniformTypeIdentifiers

/// Settings → Import: hosts from `~/.ssh/config` and from PuTTY sessions (a Windows `.reg` export).
struct ImportSettingsTab: View {
    @Environment(AppModel.self) private var model
    @State private var status = ""

    var body: some View {
        Form {
            Section {
                Button("Import ~/.ssh/config") { importSSHConfig() }
                Text("Host blocks with wildcards and `Match` lines are skipped; `ProxyJump` is noted on the host.")
            } header: {
                Text("OpenSSH")
            }
            Section {
                Button("Import PuTTY sessions…") { importPuTTY() }
                Text("Choose the `.reg` file PuTTY exports on Windows (Registry → HKEY_CURRENT_USER\\Software\\SimonTatham\\PuTTY). Import `.ppk` keys from the Keys window.")
            } header: {
                Text("PuTTY")
            }
            Section {
                Text("Hosts that are already saved (same host, port and user) are left alone.")
                    .foregroundStyle(.secondary)
                if !status.isEmpty {
                    Text(status).textSelection(.enabled)
                }
            }
        }
        .formStyle(.grouped)
    }

    private func importSSHConfig() {
        let url = URL(fileURLWithPath: ("~/.ssh/config" as NSString).expandingTildeInPath)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            status = "No ~/.ssh/config found."
            return
        }
        apply(HostImport.sshConfig(text))
    }

    private func importPuTTY() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [UTType(filenameExtension: "reg") ?? .data]
        guard panel.runModal() == .OK, let url = panel.url,
              let data = try? Data(contentsOf: url) else { return }
        // PuTTY writes UTF-16LE with a BOM; TextEdit and others write UTF-8.
        let text = String(data: data, encoding: .utf16) ?? String(decoding: data, as: UTF8.self)
        apply(HostImport.puttyRegistry(text))
    }

    private func apply(_ result: HostImport.Result) {
        let added = result.hosts.filter { model.hosts.add($0) }.count
        var lines = ["Added \(added) of \(result.hosts.count) hosts."]
        if !result.skipped.isEmpty { lines += result.skipped.map { "Skipped: \($0)" } }
        status = lines.joined(separator: "\n")
        model.refreshForwards()
    }
}
