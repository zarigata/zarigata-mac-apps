import Core
import SwiftUI

/// The Port forwards sheet: one line per rule (listening or not) and the `ssh_config` equivalent.
struct ForwardsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    private var rules: [ForwardRule] { model.hosts.hosts.flatMap(\.forwards) }

    var body: some View {
        NavigationStack {
            List(model.forwards.statuses) { status in
                HStack(spacing: 8) {
                    Circle()
                        .fill(status.isActive ? Color.green : Color.secondary.opacity(0.4))
                        .frame(width: 8, height: 8)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(status.host) — \(status.rule.summary)")
                        Text(status.detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .overlay {
                if model.forwards.statuses.isEmpty {
                    ContentUnavailableView("No port forwards", systemImage: "arrow.triangle.branch",
                                           description: Text("Add forwards in a host's editor (Edit… → Port forwards)."))
                }
            }
            .navigationTitle("Port forwards")
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button("Copy PAC") { copyToPasteboard(pac) }
                        .disabled(socksRules.isEmpty)
                    Button("Copy ssh_config") { copyToPasteboard(sshConfig) }
                        .disabled(rules.isEmpty)
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .frame(minWidth: 520, minHeight: 320)
    }

    /// Enabled dynamic forwards on a fixed port: the proxies a PAC file can name.
    private var socksRules: [ForwardRule] {
        rules.filter { $0.kind == .dynamic && $0.enabled && (1...65535).contains($0.localPort) }
    }

    /// A PAC file that sends everything but local names through the SOCKS5 forwards (first one
    /// first, the rest as fallbacks). An empty bind host means this Mac, as everywhere else.
    private var pac: String {
        let proxies = socksRules.map { "SOCKS5 \($0.bindHost.isEmpty ? "127.0.0.1" : $0.bindHost):\($0.localPort)" }
        return """
        function FindProxyForURL(url, host) {
          if (isPlainHostName(host) || shExpMatch(host, "*.local")) return "DIRECT";
          return "\(proxies.joined(separator: "; "))";
        }
        """
    }

    /// One `Host` block per host with forwards, the way OpenSSH would write them.
    private var sshConfig: String {
        var blocks: [String] = []
        for host in model.hosts.hosts where !host.forwards.isEmpty {
            let alias = host.displayName.split(whereSeparator: \.isWhitespace).joined(separator: "-")
            let lines = ["Host \(alias)", "  HostName \(host.hostname)", "  User \(host.username)", "  Port \(host.port)"]
                + host.forwards.map { "  \($0.configLine)" }
            blocks.append(lines.joined(separator: "\n"))
        }
        return blocks.joined(separator: "\n\n")
    }
}

/// The menu bar extra: every forward of every host as a toggle, plus the window and the lock.
struct ForwardMenu: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    private var rows: [(host: HostProfile, rule: ForwardRule)] {
        model.hosts.hosts.flatMap { host in host.forwards.map { (host, $0) } }
    }

    var body: some View {
        if rows.isEmpty {
            Text("No port forwards")
        }
        ForEach(rows, id: \.rule.id) { host, rule in
            let active = model.forwards.statuses.first { $0.id == rule.id }?.isActive == true
            Toggle(isOn: Binding(get: { rule.enabled }, set: { on in
                var updated = host
                if let index = updated.forwards.firstIndex(where: { $0.id == rule.id }) {
                    updated.forwards[index].enabled = on
                }
                model.hosts.upsert(updated)
                model.refreshForwards()
            })) {
                Text("\(active ? "● " : "")\(host.displayName): \(rule.summary)")
            }
        }
        if !rows.isEmpty { Divider() }
        Button("Port Forwards…") {
            openWindow(id: "main")
            model.showForwardsSheet = true
        }
        Divider()
        Button("Lock Vault") { model.vaults.lock() }
    }
}
