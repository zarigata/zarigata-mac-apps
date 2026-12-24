import SwiftUI
import SyncFoldrCore

/// Add or edit a sync job. Used both as a sheet (edit) and as the inline
/// composer in the main window (create).
struct NewJobSheet: View {
    enum Mode {
        case createDraft
        case edit(SyncJob)
    }

    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    let mode: Mode
    @Binding private var draft: SyncJob
    private let isInline: Bool

    // Editable form state
    @State private var name: String
    @State private var sourcePath: String
    @State private var kind: DestinationKind
    @State private var localPath: String
    @State private var smbHost: String
    @State private var smbShare: String
    @State private var smbUsername: String
    @State private var smbPassword: String
    @State private var smbSubpath: String
    @State private var sftpHost: String
    @State private var sftpPort: String
    @State private var sftpUsername: String
    @State private var sftpRemotePath: String
    @State private var sftpIdentityFile: String
    @State private var conflictPolicy: ConflictPolicy
    @State private var pullEdits: Bool
    @State private var continuous: Bool
    @State private var debounce: String
    @State private var fallbackScan: String
    @State private var verifyChecksums: Bool
    @State private var excludes: String
    @State private var usesMaxConcurrency: Bool
    @State private var maxConcurrency: String

    @StateObject private var nearby = NearbyBrowser()
    @State private var smbShares: [String] = []
    @State private var isBrowsingShare = false
    @State private var isLoadingShares = false
    /// Result of the last Connect: nil before any, else a short status or error.
    @State private var shareStatus: String?
    @State private var shareStatusIsError = false

    @State private var validationMessage: String?
    @State private var saveError: String?
    @State private var previewJobID = UUID()

    init(mode: Mode, draft: Binding<SyncJob>? = nil, inline: Bool? = nil) {
        self.mode = mode
        switch mode {
        case .createDraft:
            self._draft = draft ?? .constant(SyncJob(name: "", sourcePath: "", destination: Destination(kind: .local)))
            self.isInline = inline ?? true
            self._name = State(initialValue: "")
            self._sourcePath = State(initialValue: "")
            self._kind = State(initialValue: .local)
            self._localPath = State(initialValue: "")
            self._smbHost = State(initialValue: "")
            self._smbShare = State(initialValue: "")
            self._smbUsername = State(initialValue: "")
            self._smbPassword = State(initialValue: "")
            self._smbSubpath = State(initialValue: "")
            self._sftpHost = State(initialValue: "")
            self._sftpPort = State(initialValue: "22")
            self._sftpUsername = State(initialValue: "")
            self._sftpRemotePath = State(initialValue: "")
            self._sftpIdentityFile = State(initialValue: "")
            self._conflictPolicy = State(initialValue: .newestWins)
            self._pullEdits = State(initialValue: false)
            self._continuous = State(initialValue: true)
            self._debounce = State(initialValue: "2")
            self._fallbackScan = State(initialValue: "300")
            self._verifyChecksums = State(initialValue: true)
            self._excludes = State(initialValue: JobOptions().excludedPatterns.joined(separator: ", "))
            self._usesMaxConcurrency = State(initialValue: false)
            self._maxConcurrency = State(initialValue: "4")
        case .edit(let job):
            self._draft = .constant(job)
            self.isInline = inline ?? false
            let options = job.options
            self._name = State(initialValue: job.name)
            self._sourcePath = State(initialValue: job.sourcePath)
            self._kind = State(initialValue: job.destination.kind)
            self._localPath = State(initialValue: job.destination.localPath ?? "")
            self._smbHost = State(initialValue: job.destination.smb?.host ?? "")
            self._smbShare = State(initialValue: job.destination.smb?.share ?? "")
            self._smbUsername = State(initialValue: job.destination.smb?.username ?? "")
            self._smbPassword = State(initialValue: "")
            self._smbSubpath = State(initialValue: job.destination.smb?.subpath ?? "")
            self._sftpHost = State(initialValue: job.destination.sftp?.host ?? "")
            self._sftpPort = State(initialValue: String(job.destination.sftp?.port ?? 22))
            self._sftpUsername = State(initialValue: job.destination.sftp?.username ?? "")
            self._sftpRemotePath = State(initialValue: job.destination.sftp?.remotePath ?? "")
            self._sftpIdentityFile = State(initialValue: job.destination.sftp?.identityFile ?? "")
            self._conflictPolicy = State(initialValue: options.conflictPolicy)
            self._pullEdits = State(initialValue: options.pullDestinationEdits ?? false)
            self._continuous = State(initialValue: options.continuous)
            self._debounce = State(initialValue: Fmt.editableSeconds(options.debounceSeconds))
            self._fallbackScan = State(initialValue: Fmt.editableSeconds(options.fallbackScanSeconds))
            self._verifyChecksums = State(initialValue: options.verifyChecksums)
            self._excludes = State(initialValue: options.excludedPatterns.joined(separator: ", "))
            self._usesMaxConcurrency = State(initialValue: options.maxConcurrency != nil)
            self._maxConcurrency = State(initialValue: String(options.maxConcurrency ?? 4))
        }
    }

    private var isEditing: Bool {
        if case .edit = mode { return true }
        return false
    }

    private var baseJob: SyncJob {
        if case .edit(let job) = mode { return job }
        return draft
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 28)
                .padding(.top, 24)
                .padding(.bottom, 16)

            Hairline()
                .padding(.horizontal, 28)

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 26) {
                    basics
                    destinationSection
                    optionsSection
                    excludesSection
                    previewSection
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 22)
                .frame(maxWidth: 860, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.automatic)

            Hairline()
                .padding(.horizontal, 28)

            footer
                .padding(.horizontal, 28)
                .padding(.vertical, 16)
        }
        .modifier(DialogFrameModifier(isDialog: !isInline))
        .background(Theme.bg)
        .preferredColorScheme(.dark)
        .onChange(of: kind) { _, _ in resetPreview() }
        .onChange(of: localPath) { _, _ in resetPreview() }
        .onChange(of: smbHost) { _, _ in resetPreview() }
        .onChange(of: smbShare) { _, _ in resetPreview() }
        .onChange(of: smbUsername) { _, _ in resetPreview() }
        .onChange(of: smbSubpath) { _, _ in resetPreview() }
        .onChange(of: sftpHost) { _, _ in resetPreview() }
        .onChange(of: sftpPort) { _, _ in resetPreview() }
        .onChange(of: sftpUsername) { _, _ in resetPreview() }
        .onChange(of: sftpRemotePath) { _, _ in resetPreview() }
        .onChange(of: sftpIdentityFile) { _, _ in resetPreview() }
        .onChange(of: sourcePath) { _, _ in resetPreview() }
        .onAppear { nearby.start() }
        .onDisappear {
            nearby.stop()
            model.clearSheetPlan()
        }
    }

    // MARK: Header and footer

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(isEditing ? "Edit job" : "New job")
                    .font(Theme.ui(17, .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Text(isEditing ? "Change the folder, destination or options" : "Choose a folder and where to keep the copy")
                    .font(Theme.ui(12))
                    .foregroundStyle(Theme.textMuted)
            }
            Spacer(minLength: 8)
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if isInline {
                Button("Cancel") {
                    cancel()
                }
                .buttonStyle(SecondaryButtonStyle())
            }
            if let message = validationMessage ?? saveError {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 11, weight: .regular))
                        .foregroundStyle(Theme.danger)
                    Text(message)
                        .font(Theme.ui(12))
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .transition(.opacity)
            }
            Spacer(minLength: 8)
            if !isInline {
                Button("Cancel") {
                    cancel()
                }
                .buttonStyle(SecondaryButtonStyle())
                .keyboardShortcut(.cancelAction)
            }
            Button(isEditing ? "Save changes" : "Save job") {
                save()
            }
            .buttonStyle(PrimaryButtonStyle())
            .keyboardShortcut(.defaultAction)
        }
        .animation(.easeOut(duration: 0.18), value: validationMessage)
        .animation(.easeOut(duration: 0.18), value: saveError)
    }

    // MARK: Basics

    private var basics: some View {
        FormGroup(title: "Basics") {
            FormRow(label: "Name") {
                TextField("e.g. Design archive", text: $name)
                    .textFieldStyle(.plain)
                    .font(Theme.ui(13))
                    .foregroundStyle(Theme.textPrimary)
                    .padding(.horizontal, 10)
                    .frame(height: 32)
                    .background(fieldBackground)
                    .onChange(of: name) { _, _ in clearValidation() }
            }

            FormRow(label: "This Mac folder") {
                HStack(spacing: 8) {
                    TextField("Source folder", text: $sourcePath)
                        .textFieldStyle(.plain)
                        .font(Theme.mono(12))
                        .foregroundStyle(Theme.textPrimary)
                        .padding(.horizontal, 10)
                        .frame(height: 32)
                        .background(fieldBackground)
                        .onChange(of: sourcePath) { _, _ in clearValidation() }
                    Button("Choose") {
                        if let path = PathPicker.chooseFolder(
                            title: "Choose the folder on this Mac",
                            prompt: "Choose",
                            initialDirectory: sourcePath.isEmpty ? nil : sourcePath
                        ) {
                            sourcePath = path
                        }
                    }
                    .buttonStyle(SecondaryButtonStyle())
                }
            }
        }
    }

    // MARK: Destination

    private var destinationSection: some View {
        FormGroup(title: "Destination") {
            FormRow(label: "Nearby", alignment: .top) {
                nearbyList
            }

            FormRow(label: "Kind") {
                Picker("Destination kind", selection: $kind) {
                    ForEach(DestinationKind.allCases, id: \.self) { kind in
                        Text(kind.segmentTitle).tag(kind)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 320)
            }

            switch kind {
            case .local:
                FormRow(label: "Folder") {
                    HStack(spacing: 8) {
                        TextField("Destination folder", text: $localPath)
                            .textFieldStyle(.plain)
                            .font(Theme.mono(12))
                            .foregroundStyle(Theme.textPrimary)
                            .padding(.horizontal, 10)
                            .frame(height: 32)
                            .background(fieldBackground)
                            .onChange(of: localPath) { _, _ in clearValidation() }
                        Button("Choose") {
                            if let path = PathPicker.chooseFolder(
                                title: "Choose the destination folder",
                                prompt: "Choose",
                                initialDirectory: localPath.isEmpty ? nil : localPath
                            ) {
                                localPath = path
                            }
                        }
                        .buttonStyle(SecondaryButtonStyle())
                    }
                }
            case .smb:
                // Order follows the server: where, who you are, then what it lets you see.
                FormRow(label: "Server") {
                    field("nas.local or 192.168.1.20", text: $smbHost)
                }
                FormRow(label: "Username") {
                    field("Leave empty to connect as guest", text: $smbUsername)
                }
                FormRow(label: "Password") {
                    SecureField("Stored in your Keychain", text: $smbPassword)
                        .textFieldStyle(.plain)
                        .font(Theme.ui(13))
                        .foregroundStyle(Theme.textPrimary)
                        .padding(.horizontal, 10)
                        .frame(height: 32)
                        .background(fieldBackground)
                        .onSubmit { loadShares() }
                }
                FormRow(label: "") {
                    HStack(spacing: 10) {
                        Button(isLoadingShares ? "Connecting" : "Connect") { loadShares() }
                            .buttonStyle(SecondaryButtonStyle())
                            .disabled(isLoadingShares || smbHost.trimmingCharacters(in: .whitespaces).isEmpty)
                            .help("Log in and list the shares this server offers")
                        if let shareStatus {
                            Text(shareStatus)
                                .font(Theme.ui(12))
                                .foregroundStyle(shareStatusIsError ? Theme.danger : Theme.textMuted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                FormRow(label: "Share", alignment: smbShares.isEmpty ? .center : .top) {
                    if smbShares.isEmpty {
                        field("Share name, or Connect to list them", text: $smbShare)
                    } else {
                        shareList
                    }
                }
                FormRow(label: "Folder") {
                    HStack(spacing: 8) {
                        field("Whole share, or a folder inside it", text: $smbSubpath)
                        Button(isBrowsingShare ? "Opening" : "Browse") { browseShare() }
                            .buttonStyle(SecondaryButtonStyle())
                            .disabled(isBrowsingShare || smbHost.isEmpty || smbShare.isEmpty)
                            .help("Open the share and pick a folder inside it")
                    }
                }
            case .sftp:
                FormRow(label: "Host") {
                    field("mac-mini.local or 192.168.1.30", text: $sftpHost)
                }
                FormRow(label: "Port") {
                    field("22", text: $sftpPort)
                        .frame(width: 88, alignment: .leading)
                }
                FormRow(label: "Username") {
                    field("Remote username", text: $sftpUsername)
                }
                FormRow(label: "Remote path") {
                    field("/Users/you/Sync/Folder", text: $sftpRemotePath)
                }
                FormRow(label: "Identity file") {
                    HStack(spacing: 8) {
                        TextField("Optional private key path", text: $sftpIdentityFile)
                            .textFieldStyle(.plain)
                            .font(Theme.mono(12))
                            .foregroundStyle(Theme.textPrimary)
                            .padding(.horizontal, 10)
                            .frame(height: 32)
                            .background(fieldBackground)
                            .onChange(of: sftpIdentityFile) { _, _ in clearValidation() }
                        Button("Choose") {
                            if let path = PathPicker.chooseFile(
                                title: "Choose an SSH private key",
                                prompt: "Choose",
                                initialDirectory: ("~/.ssh" as NSString).expandingTildeInPath
                            ) {
                                sftpIdentityFile = path
                            }
                        }
                        .buttonStyle(SecondaryButtonStyle())
                    }
                }
                Text("SFTP uses SSH keys or your ssh-agent. Password authentication is not supported.")
                    .font(Theme.ui(11))
                    .foregroundStyle(Theme.textMuted)
                    .padding(.leading, 164)
            }
        }
    }

    // MARK: Nearby

    private var nearbyList: some View {
        VStack(alignment: .leading, spacing: 2) {
            if nearby.places.isEmpty {
                Text("Looking for servers and disks on this network")
                    .font(Theme.ui(12))
                    .foregroundStyle(Theme.textMuted)
                    .frame(height: 32)
            }
            ForEach(nearby.places) { place in
                Button { pick(place) } label: {
                    HStack(spacing: 10) {
                        Image(systemName: place.symbol)
                            .font(.system(size: 13, weight: .regular))
                            .foregroundStyle(Theme.textSecondary)
                            .frame(width: 18)
                        Text(place.name)
                            .font(Theme.ui(13))
                            .foregroundStyle(Theme.textPrimary)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        Text(place.detail)
                            .font(Theme.mono(11))
                            .foregroundStyle(Theme.textMuted)
                    }
                }
                .buttonStyle(NearbyRowStyle(isSelected: isCurrent(place)))
                .help(place.address)
            }
        }
        .frame(maxWidth: 520, alignment: .leading)
    }

    private func isCurrent(_ place: NearbyPlace) -> Bool {
        switch place.kind {
        case .smb: return kind == .smb && smbHost == place.address
        case .sftp: return kind == .sftp && sftpHost == place.address
        case .volume: return kind == .local && localPath.hasPrefix(place.address)
        }
    }

    private func pick(_ place: NearbyPlace) {
        clearValidation()
        switch place.kind {
        case .smb:
            kind = .smb
            smbHost = place.address
            loadShares()
        case .sftp:
            kind = .sftp
            sftpHost = place.address
        case .volume:
            kind = .local
            localPath = PathPicker.chooseFolder(title: "Choose a folder on \(place.name)", prompt: "Choose",
                                                initialDirectory: place.address) ?? place.address
        }
    }

    /// Picking a share opens its folders right away: the next thing anyone does.
    private var shareList: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(smbShares, id: \.self) { share in
                Button {
                    smbShare = share
                    smbSubpath = ""
                    browseShare()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "externaldrive.connected.to.line.below")
                            .font(.system(size: 13, weight: .regular))
                            .foregroundStyle(Theme.textSecondary)
                            .frame(width: 18)
                        Text(share)
                            .font(Theme.ui(13))
                            .foregroundStyle(Theme.textPrimary)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        if smbShare == share {
                            Text("selected")
                                .font(Theme.mono(11))
                                .foregroundStyle(Theme.textMuted)
                        }
                    }
                }
                .buttonStyle(NearbyRowStyle(isSelected: smbShare == share))
            }
        }
        .frame(maxWidth: 520, alignment: .leading)
    }

    /// Logs in with the typed username and password (guest when both are empty; the saved
    /// Keychain password when editing) and lists the shares.
    private func loadShares() {
        let host = smbHost.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty else { return }
        let user = smbUsername.trimmingCharacters(in: .whitespaces)
        var password = smbPassword
        if password.isEmpty, !user.isEmpty, !smbShare.isEmpty {
            let account = Keychain.smbAccount(SMBConfig(host: host, share: smbShare, username: user))
            password = (try? Keychain.password(service: Keychain.smbService, account: account)) ?? ""
        }
        isLoadingShares = true
        shareStatus = nil
        Task {
            defer { isLoadingShares = false }
            do {
                let shares = try await SMBShares.list(host: host, username: user, password: password)
                guard smbHost.trimmingCharacters(in: .whitespaces) == host else { return }
                smbShares = shares
                shareStatusIsError = shares.isEmpty
                shareStatus = shares.isEmpty ? "Connected, but this login sees no shares."
                    : "Connected. Pick a share to choose a folder in it."
            } catch {
                guard smbHost.trimmingCharacters(in: .whitespaces) == host else { return }
                smbShares = []
                shareStatusIsError = true
                let asGuest = password.isEmpty && (user.isEmpty || user.lowercased() == "guest")
                shareStatus = (error as? SMBShares.Failure) == .loginRejected && asGuest
                    ? "This server needs a login. Enter a username and password, then Connect."
                    : error.localizedDescription
            }
        }
    }

    /// Mounts the share privately (typed password, else Keychain, else guest), lets the user pick
    /// a folder in it, and stores that folder relative to the share.
    private func browseShare() {
        let config = SMBConfig(host: smbHost.trimmingCharacters(in: .whitespaces),
                               share: smbShare.trimmingCharacters(in: .whitespaces),
                               username: smbUsername.isEmpty ? "guest" : smbUsername)
        let backend = SMBBackend(config: config)
        if !smbPassword.isEmpty { backend.passwordOverride = smbPassword }
        isBrowsingShare = true
        clearValidation()
        Task {
            defer { isBrowsingShare = false }
            do {
                try await backend.connect()
            } catch {
                saveError = "Could not open \(config.share) on \(config.host): \(error.localizedDescription)"
                return
            }
            let root = backend.activeMountPoint.standardizedFileURL.path
            let start = smbSubpath.isEmpty ? root : root + "/" + smbSubpath
            if let picked = PathPicker.chooseFolder(title: "Choose a folder in \(config.share)", prompt: "Choose",
                                                    initialDirectory: start) {
                let path = URL(fileURLWithPath: picked).standardizedFileURL.path
                if path == root {
                    smbSubpath = ""
                } else if path.hasPrefix(root + "/") {
                    smbSubpath = String(path.dropFirst(root.count + 1))
                } else {
                    saveError = "Pick a folder inside \(config.share)."
                }
            }
            await backend.disconnect()
        }
    }

    // MARK: Options

    private var optionsSection: some View {
        FormGroup(title: "Options") {
            FormRow(label: "Edits on destination", alignment: .top) {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle("Copy files edited or added there back to this Mac", isOn: $pullEdits)
                        .toggleStyle(.switch)
                        .tint(Theme.brass)
                        .font(Theme.ui(13))
                        .foregroundStyle(Theme.textPrimary)
                    if pullEdits {
                        HStack(spacing: 10) {
                            Text("If both sides changed")
                                .font(Theme.ui(12))
                                .foregroundStyle(Theme.textSecondary)
                            Picker("Conflict policy", selection: $conflictPolicy) {
                                ForEach(ConflictPolicy.allCases, id: \.self) { policy in
                                    Text(policy.displayName).tag(policy)
                                }
                            }
                            .labelsHidden()
                            .frame(maxWidth: 220)
                        }
                    }
                    Text("Files are never deleted on either side. Replaced files are kept as old versions.")
                        .font(Theme.ui(11))
                        .foregroundStyle(Theme.textMuted)
                }
            }

            FormRow(label: "Automatic") {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle("Back up changes as they happen", isOn: $continuous)
                        .toggleStyle(.switch)
                        .tint(Theme.brass)
                        .font(Theme.ui(13))
                        .foregroundStyle(Theme.textPrimary)
                    if continuous {
                        HStack(spacing: 16) {
                            HStack(spacing: 6) {
                                Text("Debounce")
                                    .font(Theme.ui(12))
                                    .foregroundStyle(Theme.textSecondary)
                                field("2", text: $debounce)
                                    .frame(width: 68)
                                Text("s")
                                    .font(Theme.mono(11))
                                    .foregroundStyle(Theme.textMuted)
                            }
                            HStack(spacing: 6) {
                                Text("Fallback scan")
                                    .font(Theme.ui(12))
                                    .foregroundStyle(Theme.textSecondary)
                                field("300", text: $fallbackScan)
                                    .frame(width: 76)
                                Text("s")
                                    .font(Theme.mono(11))
                                    .foregroundStyle(Theme.textMuted)
                            }
                        }
                        .padding(.leading, 2)
                    }
                }
            }

            FormRow(label: "Verification") {
                Toggle("Verify checksums after transfer", isOn: $verifyChecksums)
                    .toggleStyle(.switch)
                    .tint(Theme.brass)
                    .font(Theme.ui(13))
                    .foregroundStyle(Theme.textPrimary)
            }

            FormRow(label: "Concurrency") {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle("Limit parallel transfers", isOn: $usesMaxConcurrency)
                        .toggleStyle(.switch)
                        .tint(Theme.brass)
                        .font(Theme.ui(13))
                        .foregroundStyle(Theme.textPrimary)
                    if usesMaxConcurrency {
                        HStack(spacing: 6) {
                            field("4", text: $maxConcurrency)
                                .frame(width: 68)
                            Text("workers")
                                .font(Theme.mono(11))
                                .foregroundStyle(Theme.textMuted)
                        }
                        .padding(.leading, 2)
                    }
                }
            }
        }
    }

    private var excludesSection: some View {
        FormGroup(title: "Skip these") {
            FormRow(label: "Patterns", alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    TextEditor(text: $excludes)
                        .font(Theme.mono(12))
                        .foregroundStyle(Theme.textPrimary)
                        .scrollContentBackground(.hidden)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 6)
                        .frame(minHeight: 76, maxHeight: 104)
                        .background(fieldBackground)
                    HStack(spacing: 10) {
                        Text("Separate with commas or new lines. Use * and ? wildcards.")
                            .font(Theme.ui(11))
                            .foregroundStyle(Theme.textMuted)
                        Spacer(minLength: 8)
                        Button("Add rebuildable folders") {
                            let current = parsePatterns(excludes)
                            let missing = JobOptions.rebuildableFolders.filter { !current.contains($0) }
                            excludes = (current + missing).joined(separator: ", ")
                        }
                        .buttonStyle(SecondaryButtonStyle())
                        .help("Skip dependency and build folders that can be recreated: " +
                              JobOptions.rebuildableFolders.joined(separator: ", ") + ". Small files are slow on a NAS.")
                    }
                }
            }
        }
    }

    // MARK: Preview

    private var previewSection: some View {
        FormGroup(title: "Dry run") {
            HStack(spacing: 10) {
                Button {
                    if model.isPreviewingInSheet { model.clearSheetPlan() } else { runPreview() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: model.isPreviewingInSheet ? "stop" : "eye")
                            .font(.system(size: 12, weight: .regular))
                        Text(model.isPreviewingInSheet ? "Stop preview" : "Preview plan")
                    }
                }
                .buttonStyle(SecondaryButtonStyle())
                Spacer(minLength: 0)
            }
            PlanPreviewSummary(
                plan: model.sheetPlan,
                error: model.sheetPlanError,
                isPreviewing: model.isPreviewingInSheet,
                scanned: model.sheetPreviewJobID.flatMap { model.scanCount($0) }
            )
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous)
                    .fill(Theme.inset)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous)
                    .strokeBorder(Theme.hairlineSubtle, lineWidth: 1)
            )
        }
    }

    // MARK: Helpers

    private func field(_ placeholder: String, text: Binding<String>) -> some View {
        TextField(placeholder, text: text)
            .textFieldStyle(.plain)
            .font(Theme.ui(13))
            .foregroundStyle(Theme.textPrimary)
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(fieldBackground)
            .onChange(of: text.wrappedValue) { _, _ in clearValidation() }
    }

    private var fieldBackground: some View {
        RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
            .fill(Theme.inset)
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
                    .strokeBorder(Theme.hairline, lineWidth: 1)
            )
    }

    private func resetPreview() {
        model.clearSheetPlan()
    }

    private func clearValidation() {
        if validationMessage != nil { validationMessage = nil }
        if saveError != nil { saveError = nil }
    }

    private func cancel() {
        model.clearSheetPlan()
        if isInline {
            model.cancelNewJob()
        } else {
            model.closeEditor()
            dismiss()
        }
    }

    /// Builds a SyncJob from the current fields and validates it.
    private func composedJob() -> SyncJob? {
        guard let job = composedJobUnvalidated() else { return nil }
        do {
            try PathValidator.validate(sourcePath: job.sourcePath, destination: job.destination)
        } catch {
            validationMessage = error.localizedDescription
            return nil
        }
        return job
    }

    private func composedJobUnvalidated() -> SyncJob? {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            validationMessage = "Give this job a name."
            return nil
        }
        let source = sourcePath.trimmingCharacters(in: .whitespacesAndNewlines)
        let destination: Destination
        switch kind {
        case .local:
            let path = localPath.trimmingCharacters(in: .whitespacesAndNewlines)
            destination = Destination(kind: .local, localPath: path.isEmpty ? nil : path)
        case .smb:
            let host = smbHost.trimmingCharacters(in: .whitespacesAndNewlines)
            let share = smbShare.trimmingCharacters(in: .whitespacesAndNewlines)
            let user = smbUsername.trimmingCharacters(in: .whitespacesAndNewlines)
            var subpath = smbSubpath.trimmingCharacters(in: .whitespacesAndNewlines)
            while subpath.hasPrefix("/") { subpath.removeFirst() }
            while subpath.hasSuffix("/") { subpath.removeLast() }
            destination = Destination(
                kind: .smb,
                smb: SMBConfig(host: host, share: share, username: user.isEmpty ? "guest" : user, subpath: subpath)
            )
        case .sftp:
            let host = sftpHost.trimmingCharacters(in: .whitespacesAndNewlines)
            let user = sftpUsername.trimmingCharacters(in: .whitespacesAndNewlines)
            let remote = sftpRemotePath.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedIdentity = sftpIdentityFile.trimmingCharacters(in: .whitespacesAndNewlines)
            let port = Int(sftpPort.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 22
            guard (1...65535).contains(port) else {
                validationMessage = "Port must be between 1 and 65535."
                return nil
            }
            destination = Destination(
                kind: .sftp,
                sftp: SFTPConfig(
                    host: host,
                    port: port,
                    username: user,
                    remotePath: remote,
                    identityFile: trimmedIdentity.isEmpty ? nil : trimmedIdentity
                )
            )
        }

        var options = baseJob.options
        options.conflictPolicy = conflictPolicy
        options.pullDestinationEdits = pullEdits
        options.continuous = continuous
        options.verifyChecksums = verifyChecksums
        options.excludedPatterns = parsePatterns(excludes)
        if continuous {
            let debounceValue = Double(debounce.replacingOccurrences(of: ",", with: ".")) ?? 2
            let fallbackValue = Double(fallbackScan.replacingOccurrences(of: ",", with: ".")) ?? 300
            guard debounceValue >= 0.2, debounceValue <= 3600 else {
                validationMessage = "Debounce must be between 0.2 and 3600 seconds."
                return nil
            }
            guard fallbackValue >= 1, fallbackValue <= 86400 else {
                validationMessage = "Fallback scan must be between 1 and 86400 seconds."
                return nil
            }
            options.debounceSeconds = debounceValue
            options.fallbackScanSeconds = fallbackValue
        }
        if usesMaxConcurrency {
            let value = Int(maxConcurrency.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
            guard (1...64).contains(value) else {
                validationMessage = "Concurrency must be between 1 and 64."
                return nil
            }
            options.maxConcurrency = value
        } else {
            options.maxConcurrency = nil
        }

        // An unvalidated job is still useful for an SMB preview when the destination
        // folder does not exist yet (SMB/SFTP hosts are created on connect).
        var job = baseJob
        job.name = trimmedName
        job.sourcePath = source
        job.destination = destination
        job.options = options
        return job
    }

    private func parsePatterns(_ text: String) -> [String] {
        let separators = CharacterSet(charactersIn: ",\n\r")
        var seen = Set<String>()
        var result: [String] = []
        for raw in text.components(separatedBy: separators) {
            let pattern = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !pattern.isEmpty, !seen.contains(pattern) else { continue }
            seen.insert(pattern)
            result.append(pattern)
        }
        return result
    }

    private func runPreview() {
        clearValidation()
        guard var job = composedJobUnvalidated() else {
            model.clearSheetPlan()
            return
        }
        // Match the coordinator's normalization of the local source path so the
        // preview works with ~ and trailing slashes and stores nothing.
        job.sourcePath = (job.sourcePath as NSString).expandingTildeInPath
        if let local = job.destination.localPath, !local.isEmpty {
            job.destination.localPath = (local as NSString).expandingTildeInPath
        }
        model.previewPlanInSheet(job)
    }

    private func save() {
        clearValidation()
        guard let job = composedJob() else { return }

        // SMB password goes straight to Keychain; never stored in jobs.json.
        if kind == .smb {
            let trimmed = smbPassword
            if !trimmed.isEmpty {
                guard let config = job.destination.smb else { return }
                do {
                    try Keychain.setPassword(
                        trimmed,
                        service: Keychain.smbService,
                        account: Keychain.smbAccount(config)
                    )
                } catch {
                    saveError = "Could not save the SMB password to Keychain: \(error.localizedDescription)"
                    return
                }
            } else if isEditing {
                // Keep the existing Keychain entry when the field was left blank.
                if let existing = baseJob.destination.smb,
                   let config = job.destination.smb,
                   Keychain.smbAccount(existing) != Keychain.smbAccount(config) {
                    saveError = "Enter the SMB password again after changing the host, share or username."
                    return
                }
            }
        }

        if isInline {
            if model.saveDraft(job) {
                model.isComposingNewJob = false
                model.clearSheetPlan()
            } else {
                saveError = model.lastError
            }
        } else {
            if model.saveDraft(job) {
                model.closeEditor()
                model.clearSheetPlan()
                dismiss()
            } else {
                saveError = model.lastError
            }
        }
    }
}

/// Sizes the job editor as a fixed sheet when presented modally, and as a fluid
/// inline page when shown in the main window.
struct DialogFrameModifier: ViewModifier {
    let isDialog: Bool

    func body(content: Content) -> some View {
        if isDialog {
            content
                .frame(minWidth: 720, idealWidth: 800, minHeight: 620, idealHeight: 760)
                .frame(width: 800, height: 760)
        } else {
            content
                .frame(maxWidth: 1440, alignment: .leading)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }
}

/// One row in the Nearby list: quiet until hovered, a surface step when it is the current destination.
private struct NearbyRowStyle: ButtonStyle {
    let isSelected: Bool

    func makeBody(configuration: Configuration) -> some View {
        RowBody(configuration: configuration, isSelected: isSelected)
    }

    struct RowBody: View {
        let configuration: ButtonStyleConfiguration
        let isSelected: Bool
        @State private var hovering = false

        var body: some View {
            configuration.label
                .padding(.horizontal, 10)
                .frame(height: 32)
                .background(
                    RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
                        .fill(isSelected ? Theme.active : hovering ? Theme.hover : Color.clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
                        .strokeBorder(isSelected ? Theme.hairlineStrong : Color.clear, lineWidth: 1)
                )
                .contentShape(Rectangle())
                .opacity(configuration.isPressed ? 0.8 : 1)
                .onHover { hovering = $0 }
        }
    }
}
