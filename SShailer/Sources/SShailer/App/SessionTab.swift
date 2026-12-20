import AppKit
import Core
import Observation
import SSHCore
import SwiftTerm
import TerminalKit

/// One terminal tab bound to a saved host. Owns its `TerminalView` and the shell session; the SSH
/// connection itself is leased from the `ConnectionPool`.
@MainActor
@Observable
final class SessionTab: Identifiable {
    enum Phase: Equatable {
        case idle
        case connecting
        case connected
        /// The shell ended: the error, or nil for a clean exit.
        case ended(String?)
    }

    let id: UUID
    let host: HostProfile
    let terminal: GuardedTerminalView
    let session = SSHTerminalSession()
    /// Everything the session sent and received; the Session Timeline sheet reads it.
    let timeline = SessionTimeline()
    /// Secrets the Masker kept out of the timeline in this session.
    private(set) var maskedSecrets = 0
    private(set) var phase = Phase.idle
    private(set) var title: String
    /// Told once the connection is up (port forwards of this host may be waiting on its prompts).
    var onConnected: (() -> Void)?

    private let pool: ConnectionPool
    private let prompts: PromptCenter
    private let knownHosts: KnownHostsStore
    private let settings: SettingsStore
    private let secrets: (password: Secret?, passphrase: Secret?)
    private var connectTask: Task<Void, Never>?
    private var lease: ConnectionPool.Key?

    init(host: HostProfile, pool: ConnectionPool, prompts: PromptCenter, knownHosts: KnownHostsStore, settings: SettingsStore,
         font: NSFont, scrollbackLines: Int, secrets: (password: Secret?, passphrase: Secret?) = (nil, nil)) {
        id = UUID()
        self.host = host
        // Secrets from an unlocked vault (nil for ordinary hosts, which read the Keychain below).
        self.secrets = secrets
        self.pool = pool
        self.prompts = prompts
        self.knownHosts = knownHosts
        self.settings = settings
        title = host.displayName
        var options = TerminalOptions.default
        options.scrollback = scrollbackLines
        terminal = GuardedTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 500), font: font, options: options)
        terminal.terminalDelegate = session
        session.onTitleChange = { [weak self] newTitle in
            guard let self, !newTitle.isEmpty else { return }
            self.title = newTitle
        }
        session.onDisconnect = { [weak self] error in
            guard let self, self.phase == .connected else { return }
            self.phase = .ended(error.map(Self.describe))
            self.timeline.disconnected(error.map(Self.describe))
        }
        // Timeline and Secret Masker (settings are read per chunk, so a toggle applies at once).
        session.onOutput = { [weak self] data in
            guard let self else { return }
            self.maskedSecrets += self.timeline.recordOutput(data, mask: self.settings.value.maskSecrets)
        }
        session.onInput = { [weak self] data in self?.timeline.recordInput(data, mask: self?.settings.value.maskSecrets ?? false) }
        // Command Guard: the Return key waits for the answer.
        session.isCommandGuardEnabled = { [weak self] in self?.settings.value.guardCommands ?? false }
        session.confirmCommand = { [weak self] line, risk in
            guard let self else { return true }
            return await self.prompts.ask(title: "Run this command?", message: "\(line)\n\nThis command \(risk).",
                                          fields: [], confirmLabel: "Run Anyway") != nil
        }
        // Paste Guardian: multi-line, hidden or risky pastes are shown first.
        terminal.isPasteGuardEnabled = { [weak self] in self?.settings.value.guardPastes ?? true }
        terminal.reviewPaste = { [weak self] text, report in
            guard let self else { return true }
            return await self.prompts.ask(title: "Paste \(report.lines) lines?", message: Self.pasteWarning(text, report),
                                          fields: [], confirmLabel: "Paste") != nil
        }
    }

    /// What the Paste Guardian says about a paste: the findings, then the first lines.
    static func pasteWarning(_ text: String, _ report: InputGuard.PasteReport) -> String {
        var findings: [String] = []
        if report.lines > 1 { findings.append("\(report.lines) lines") }
        if report.controlCharacters > 0 { findings.append("\(report.controlCharacters) control characters") }
        if report.hiddenCharacters > 0 { findings.append("\(report.hiddenCharacters) invisible characters (zero-width or bidi)") }
        for risk in report.risks { findings.append("a command that \(risk)") }
        if report.runsImmediately, report.lines <= 1 { findings.append("a line break at the end, so it runs at once") }
        let preview = text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r" }).prefix(40).joined(separator: "\n")
        return "The paste contains " + findings.joined(separator: ", ") + ".\n\n" + preview
    }

    var isConnected: Bool { phase == .connected }

    /// Connects (or reconnects). Secrets are asked for only when the server demands them, so a host
    /// whose agent key works never shows a password prompt.
    func connect() {
        guard connectTask == nil else { return }
        phase = .connecting
        connectTask = Task {
            await self.establish()
            self.connectTask = nil
        }
    }

    /// Closes the shell and releases the connection lease. The tab and its scrollback stay.
    func disconnect() {
        connectTask?.cancel()
        connectTask = nil
        let lease = self.lease
        self.lease = nil
        Task {
            await session.close()
            if let lease { await pool.release(lease) }
            if phase != .idle { phase = .ended(nil) }
        }
    }

    // MARK: - Connection flow

    private func establish() async {
        // Saved secrets come from the vault (for vault hosts) or the Keychain; a wrong one still gets a prompt below.
        let keyPaths = HostAuth.keyPaths(of: host)
        let saved = HostAuth.secrets(for: host, overriding: .init(password: secrets.password, passphrase: secrets.passphrase))
        var password: Secret? = saved.password
        var passphrase: Secret? = saved.passphrase
        var askedPassword = false
        var askedPassphrase = false
        // shortcut: a password or passphrase needed mid-handshake costs a second connect (SSHCore takes
        // secrets before the handshake, not when the server rejects). Upgrade to a lazy AuthMethod in
        // SSHCore if the extra round trip ever matters (one local handshake, ~100 ms).
        for _ in 0..<3 {
            do {
                let key = ConnectionPool.Key(host: host.hostname, port: host.port, username: host.username)
                let connection = try await pool.acquire(key: key,
                                                       auth: HostAuth.methods(for: host, prompts: prompts,
                                                                            secrets: .init(password: password, passphrase: passphrase)),
                                                       verifier: HostAuth.verifier(prompts: prompts, knownHosts: knownHosts),
                                                       options: SSHOptions())
                if Task.isCancelled {
                    phase = .idle
                    await pool.release(key)
                    return
                }
                lease = key
                let dims = terminal.terminalDimensions
                let shell = try await connection.openShell(cols: dims.cols, rows: dims.rows)
                session.attach(shell, to: terminal)
                phase = .connected
                timeline.connected()
                onConnected?()
                return
            } catch is CancellationError {
                phase = .idle
                return
            } catch {
                guard let retry = await retryDecision(for: error, askedPassword: askedPassword, askedPassphrase: askedPassphrase) else {
                    phase = .ended(Self.describe(error))
                    return
                }
                switch retry {
                case .password(let secret, let remember):
                    askedPassword = true
                    password = secret
                    if remember { HostSecrets.set(secret, kind: .password, host: host) } else { HostSecrets.forget(.password, host: host) }
                case .passphrase(let secret, let remember):
                    askedPassphrase = true
                    passphrase = secret
                    if remember {
                        HostSecrets.set(secret, kind: .passphrase, host: host)
                        KeySecrets.remember(secret, keyPaths: keyPaths)
                    } else {
                        HostSecrets.forget(.passphrase, host: host)
                        KeySecrets.forget(keyPaths: keyPaths)
                    }
                }
            }
        }
        phase = .ended("Authentication failed.")
    }

    private enum Retry { case password(Secret, remember: Bool), passphrase(Secret, remember: Bool) }

    /// Asks for the one secret that may unblock a failed connect, or nil to give up.
    private func retryDecision(for error: Error, askedPassword: Bool, askedPassphrase: Bool) async -> Retry? {
        // An encrypted key file without a passphrase: libssh2 answers KEYFILE_AUTH_FAILED (-48).
        if case SSHError.libssh2(let code, _) = error, code == -48, !askedPassphrase {
            return await askSecret(title: "Private key passphrase", message: "The private key for \(host.displayName) is encrypted.",
                                   label: "Passphrase").map(Retry.passphrase)
        }
        guard case SSHError.authFailed(let available) = error, !askedPassword,
              host.auth.contains(.password), available.contains("password") else { return nil }
        return await askSecret(title: "Password", message: host.endpoint, label: "Password").map(Retry.password)
    }

    private func askSecret(title: String, message: String, label: String) async -> (secret: Secret, remember: Bool)? {
        await prompts.askSecret(title: title, message: message, label: label, rememberLabel: "Save in Keychain")
    }

    // MARK: - Errors

    static func describe(_ error: Error) -> String {
        if let sshError = error as? SSHError { return sshError.description }
        return error.localizedDescription
    }
}
