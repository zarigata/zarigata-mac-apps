import SwiftUI
import Core
import SwiftTerm
import VaultCore

/// Main window: host sidebar on the left, terminal tabs on the right.
struct MainWindowView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @State private var selectedHostID: UUID?
    @State private var editingHost: HostProfile?
    @State private var showingKeys = false
    @State private var showingVaults = false
    @State private var showingTimeline = false
    @State private var deletingHost: HostProfile?
    @State private var search = ""
    @State private var quickConnect = ""
    @FocusState private var quickConnectFocused: Bool

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 420)
        } detail: {
            WorkspaceView()
                .inspector(isPresented: Binding(get: { model.showCopilot }, set: { model.showCopilot = $0 })) {
                    if let tab = model.selectedTab {
                        CopilotPanel(tab: tab)
                            .inspectorColumnWidth(min: 300, ideal: 360, max: 520)
                    } else {
                        ContentUnavailableView("No session", systemImage: "sparkles",
                                               description: Text("Open a session to ask its Copilot."))
                    }
                }
        }
        .sheet(item: $editingHost) { host in
            HostEditorView(host: host)
        }
        .sheet(isPresented: $showingKeys) { KeysView() }
        .sheet(isPresented: $showingVaults) { VaultsView() }
        .sheet(isPresented: $showingTimeline) {
            if let tab = model.selectedTab { SessionTimelineView(tab: tab) }
        }
        .sheet(isPresented: Binding(get: { model.showForwardsSheet }, set: { model.showForwardsSheet = $0 })) { ForwardsView() }
        .onReceive(NotificationCenter.default.publisher(for: .sshailerLockVault)) { _ in model.vaults.lock() }
        .sheet(item: model.prompts.presentation) { prompt in
            PromptSheet(prompt: prompt)
        }
        .confirmationDialog("Delete “\(deletingHost?.displayName ?? "")”?",
                            isPresented: Binding(get: { deletingHost != nil }, set: { if !$0 { deletingHost = nil } }),
                            titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let host = deletingHost {
                    HostSecrets.forgetAll(host: host)
                    model.hosts.delete(id: host.id)
                    model.refreshForwards()
                }
                deletingHost = nil
            }
        } message: {
            Text("The host is removed from the sidebar. Its entry in known_hosts stays.")
        }
        .onReceive(NotificationCenter.default.publisher(for: .sshailerFocusQuickConnect)) { _ in
            quickConnectFocused = true
        }
        .task {
            model.windowReady()
            model.refreshForwards()
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(spacing: 0) {
            TextField("Quick Connect: user@host:port", text: $quickConnect)
                .textFieldStyle(.roundedBorder)
                .focused($quickConnectFocused)
                .onSubmit {
                    model.quickConnect(quickConnect)
                    quickConnect = ""
                }
                .padding(8)

            List(selection: $selectedHostID) {
                if !model.vaultHosts.isEmpty {
                    Section("Vault") {
                        ForEach(model.vaultHosts, id: \.profile.id) { entry in
                            HostRow(host: entry.profile)
                                .onTapGesture(count: 2) { connect(entry) }
                                .contextMenu {
                                    Button("Connect") { connect(entry) }
                                    Button("SFTP…") { openWindow(id: "sftp", value: entry.profile.id) }
                                }
                        }
                    }
                }
                ForEach(model.hosts.groups, id: \.name) { group in
                    let hosts = filtered(group.hosts)
                    if !hosts.isEmpty {
                        Section(group.name) {
                            ForEach(hosts) { host in
                                HostRow(host: host)
                                    .tag(host.id)
                                    .onTapGesture(count: 2) { model.connect(to: host) }
                                    .contextMenu {
                                        Button("Connect") { model.connect(to: host) }
                                        Button("SFTP…") { openWindow(id: "sftp", value: host.id) }
                                        Button("Edit…") { editingHost = host }
                                        Divider()
                                        Button("Delete…", role: .destructive) { deletingHost = host }
                                    }
                            }
                        }
                    }
                }
                let keys = model.keys.keys
                if !keys.isEmpty {
                    Section("Keys") {
                        ForEach(keys) { key in
                            VStack(alignment: .leading, spacing: 1) {
                                Text(key.url.lastPathComponent)
                                Text("\(key.info.kind.rawValue) \(key.info.fingerprint)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 2)
                            .onTapGesture(count: 2) { showingKeys = true }
                        }
                    }
                }
            }
            .searchable(text: $search, placement: .sidebar, prompt: "Filter hosts")
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button { editingHost = HostProfile() } label: { Image(systemName: "plus") }
                    .help("Add host")
                    .accessibilityLabel("Add host")
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                Button { showingKeys = true } label: { Image(systemName: "key") }
                    .help("Keys")
                    .accessibilityLabel("Keys")
                Button { showingVaults = true } label: { Image(systemName: "lock") }
                    .help("Vaults")
                    .accessibilityLabel("Vaults")
                Button { model.showForwardsSheet = true } label: { Image(systemName: "arrow.triangle.branch") }
                    .help("Port forwards")
                    .accessibilityLabel("Port forwards")
                Button { model.showCopilot.toggle() } label: { Image(systemName: "sparkles") }
                    .help("Copilot")
                    .accessibilityLabel(model.showCopilot ? "Hide Copilot" : "Show Copilot")
                    .keyboardShortcut("a", modifiers: [.command, .option])
                Button { showingTimeline = true } label: { Image(systemName: "clock") }
                    .help("Session timeline")
                    .accessibilityLabel("Session timeline")
                    .keyboardShortcut("t", modifiers: [.command, .shift])
                    .disabled(model.selectedTab == nil)
                Button {
                    if let host = selectedHostID.flatMap({ model.hosts.host(with: $0) }) { model.connect(to: host) }
                } label: { Image(systemName: "bolt.horizontal") }
                .help("Connect")
                .accessibilityLabel("Connect")
                .disabled(selectedHostID == nil)
            }
        }
    }

    private func connect(_ entry: VaultHost) {
        model.connect(to: entry.profile, secrets: (entry.password, entry.keyPassphrase))
    }

    private func filtered(_ hosts: [HostProfile]) -> [HostProfile] {
        search.isEmpty ? hosts : model.hosts.search(search)
    }
}

struct HostRow: View {
    let host: HostProfile
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(host.displayName)
            HStack(spacing: 6) {
                Text(host.endpoint)
                if let result = model.radar.results[host.id] {
                    if result.reachable, let ms = result.latencyMS {
                        Text("\(ms) ms").foregroundStyle(.green)
                    } else {
                        Text("unreachable").foregroundStyle(.red)
                    }
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}
