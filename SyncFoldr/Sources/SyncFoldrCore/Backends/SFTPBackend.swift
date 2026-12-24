import Foundation

/// Pure command/quoting builders for the SFTP/SSH backend. Separated for unit testing.
public enum SFTPCommandBuilder {
    public static let sshPath = "/usr/bin/ssh"
    public static let sftpPath = "/usr/bin/sftp"

    /// POSIX single-quote a string for a remote shell (`'` becomes `'\''`).
    public static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Double-quote a remote path for an sftp batch command (escapes `\` and `"`).
    public static func sftpQuote(_ value: String) -> String {
        var escaped = ""
        for ch in value {
            switch ch {
            case "\\": escaped += "\\\\"
            case "\"": escaped += "\\\""
            default: escaped.append(ch)
            }
        }
        return "\"\(escaped)\""
    }

    public static func commonOptions(port: Int, identityFile: String?) -> [String] {
        var args = ["-o", "BatchMode=yes", "-o", "ConnectTimeout=10"]
        if port != 22 { args += ["-p", String(port)] }
        if let identityFile, !identityFile.isEmpty { args += ["-i", identityFile] }
        return args
    }

    public static func sshArguments(config: SFTPConfig, remoteCommand: String) -> [String] {
        var args = commonOptions(port: config.port, identityFile: config.identityFile)
        args.append("\(config.username)@\(config.host)")
        args.append(remoteCommand)
        return args
    }

    public static func sftpArguments(config: SFTPConfig) -> [String] {
        var args = ["-o", "BatchMode=yes", "-o", "ConnectTimeout=10"]
        if config.port != 22 { args += ["-P", String(config.port)] }
        if let identityFile = config.identityFile, !identityFile.isEmpty { args += ["-i", identityFile] }
        args += ["-b", "-"]
        args.append("\(config.username)@\(config.host)")
        return args
    }

    /// Joins the remote root and a validated relative path into an absolute remote POSIX path.
    public static func remotePath(root: String, relativePath: String) -> String {
        let base = root.hasSuffix("/") ? String(root.dropLast()) : root
        return base + "/" + relativePath
    }

    public static func mkdirCommand(directory: String) -> String {
        "mkdir -p -- \(shellQuote(directory))"
    }

    public static func rmCommand(path: String) -> String {
        "rm -f -- \(shellQuote(path))"
    }

    public static func rmdirCommand(path: String) -> String {
        "rm -rf -- \(shellQuote(path))"
    }

    public static func mvCommand(from source: String, to destination: String) -> String {
        "mkdir -p -- \(shellQuote((destination as NSString).deletingLastPathComponent)) && " +
        "mv -f -- \(shellQuote(source)) \(shellQuote(destination))"
    }

    public static func shasumCommand(path: String) -> String {
        let quoted = shellQuote(path)
        return "(/usr/bin/shasum -a 256 -- \(quoted) 2>/dev/null || sha256sum -- \(quoted) 2>/dev/null || shasum -a 256 -- \(quoted))"
    }

    public static func partialStatCommand(path: String) -> String {
        // Prints the size of a file, or 0 if it does not exist. Works on BSD and GNU userlands.
        let quoted = shellQuote(path)
        return "if [ -f \(quoted) ]; then wc -c < \(quoted) | tr -d ' '; else echo 0; fi"
    }

    public static func touchProbeCommand(path: String) -> String {
        "printf 'syncfoldr' > \(shellQuote(path))"
    }

    public static func listScript(root: String) -> String {
        let quoted = shellQuote(root)
        return """
        root=\(quoted)
        [ -d "$root" ] || exit 0
        if stat -f '%z' / >/dev/null 2>&1; then
          find "$root" -type f -exec stat -f '%z|%m|%N' {} +
        else
          find "$root" -type f -exec stat -c '%s|%Y|%n' {} +
        fi
        """
    }

    public static func dfCommand(path: String) -> String {
        "df -kP -- \(shellQuote(path))"
    }

    public static func latencyCommand(probePath: String) -> String {
        let q = shellQuote(probePath)
        return "printf 'x' > \(q) && cat \(q) >/dev/null && rm -f \(q)"
    }

    /// Batch script lines for an upload (`reput`) plus parent-directory creation.
    public static func uploadBatch(remotePartialPath: String, localSourcePath: String) -> String {
        var lines: [String] = []
        lines.append("-mkdir \(sftpQuote((remotePartialPath as NSString).deletingLastPathComponent))")
        lines.append("reput \(sftpQuote(localSourcePath)) \(sftpQuote(remotePartialPath))")
        return lines.joined(separator: "\n") + "\n"
    }

    /// Batch script lines for a download (`reget`) into a local temp file.
    public static func downloadBatch(remotePath: String, localTempPath: String) -> String {
        "reget \(sftpQuote(remotePath)) \(sftpQuote(localTempPath))\n"
    }

    /// Batch script lines for committing a partial over the final path via `rename`.
    public static func commitBatch(remotePartialPath: String, remoteFinalPath: String) -> String {
        "rename \(sftpQuote(remotePartialPath)) \(sftpQuote(remoteFinalPath))\n"
    }

    public static func parseShasum(_ output: String) -> String? {
        let token = output.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" })
            .first
        guard let token else { return nil }
        let hex = String(token).lowercased()
        guard hex.count == 64, hex.allSatisfy({ $0.isHexDigit }) else { return nil }
        return hex
    }

    public static func parseListOutput(_ output: String, root: String) -> [FileEntry] {
        let base = root.hasSuffix("/") ? String(root.dropLast()) : root
        let prefix = base + "/"
        var entries: [FileEntry] = []
        for line in output.split(separator: "\n", omittingEmptySubsequences: true) {
            let parts = line.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3,
                  let size = Int64(parts[0].trimmingCharacters(in: .whitespaces)),
                  let mtime = Double(parts[1].trimmingCharacters(in: .whitespaces)) else { continue }
            var path = parts[2]
            if path.hasPrefix(prefix) {
                path = String(path.dropFirst(prefix.count))
            } else if path.hasPrefix(base) {
                path = String(path.dropFirst(base.count)).drop(while: { $0 == "/" }).description
            }
            guard !path.isEmpty else { continue }
            entries.append(FileEntry(relativePath: path, isDirectory: false, isSymlink: false,
                                     size: size, modified: Date(timeIntervalSince1970: mtime)))
        }
        entries.sort { $0.relativePath < $1.relativePath }
        return entries
    }

    public static func parseDFOutput(_ output: String) -> DiskSpace? {
        let lines = output.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        guard lines.count >= 2 else { return nil }
        let fields = lines[1].split(whereSeparator: { $0 == " " || $0 == "\t" })
        guard fields.count >= 4,
              let totalKB = Int64(fields[1]),
              let availKB = Int64(fields[3]) else { return nil }
        return DiskSpace(freeBytes: max(0, availKB * 1024), totalBytes: max(0, totalKB * 1024))
    }

    public static func isAuthFailure(_ stderr: String) -> Bool {
        let lower = stderr.lowercased()
        return lower.contains("permission denied") || lower.contains("batchmode") ||
            lower.contains("host key verification failed") || lower.contains("connection refused") ||
            lower.contains("could not resolve hostname") || lower.contains("no route to host")
    }
}

/// SFTP destination backend using the system `/usr/bin/ssh` and `/usr/bin/sftp` tools.
/// Authentication is SSH keys / ssh-agent only (BatchMode); password auth is not supported.
public final class SFTPBackend: SyncBackend, CancellableTransferBackend, AsyncPartialSizing {
    public let config: SFTPConfig
    public var kind: DestinationKind { .sftp }
    public var displayPath: String { Destination(kind: .sftp, sftp: config).displayPath }

    var cancellationCheck: (@Sendable () -> Bool)?
    var scanProgress: (@Sendable (Int) -> Void)?
    var scanShouldStop: (@Sendable () -> Bool)?

    private let stateQueue = DispatchQueue(label: "com.syncfoldr.sftpbackend.state")
    private var _connected = false

    public init(config: SFTPConfig) {
        self.config = config
    }

    var isConnected: Bool { stateQueue.sync { _connected } }

    func remoteURL(relativePath: String) throws -> String {
        guard PathValidator.isSafeRelativePath(relativePath) else {
            throw BackendError.invalidRelativePath(relativePath)
        }
        return SFTPCommandBuilder.remotePath(root: config.remotePath, relativePath: relativePath)
    }

    // MARK: - Connection

    public func connect() async throws {
        let result: ProcessResult
        do {
            result = try await runSSH(remoteCommand: "echo syncfoldr-ok")
        } catch {
            throw BackendError.sftpAuth("Could not run ssh: \(error.localizedDescription)")
        }
        guard result.status == 0, result.stdoutText.contains("syncfoldr-ok") else {
            let stderr = result.stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
            if SFTPCommandBuilder.isAuthFailure(stderr) {
                throw BackendError.sftpAuth(
                    "SSH key authentication failed for \(config.username)@\(config.host). " +
                    "Password authentication is not supported; configure SSH keys or ssh-agent. (\(stderr))"
                )
            }
            throw BackendError.sftpAuth(stderr.isEmpty ? "SSH connection failed (status \(result.status))." : stderr)
        }
        // Ensure the remote root exists.
        let mkdirResult = try await runSSH(remoteCommand: SFTPCommandBuilder.mkdirCommand(directory: config.remotePath))
        if mkdirResult.status != 0 {
            let stderr = mkdirResult.stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
            throw BackendError.processFailed(command: "mkdir", status: mkdirResult.status, stderr: stderr)
        }
        stateQueue.sync { _connected = true }
    }

    public func disconnect() async {
        stateQueue.sync { _connected = false }
    }

    // MARK: - Process helpers

    func runSSH(remoteCommand: String, stdin: Data? = nil, timeout: TimeInterval? = nil) async throws -> ProcessResult {
        let args = SFTPCommandBuilder.sshArguments(config: config, remoteCommand: remoteCommand)
        return try await ProcessRunner.run(executable: SFTPCommandBuilder.sshPath,
                                           arguments: args,
                                           stdin: stdin,
                                           timeout: timeout,
                                           cancelCheck: cancellationCheck)
    }

    private func runSFTP(batch: String, timeout: TimeInterval? = nil) async throws -> ProcessResult {
        let args = SFTPCommandBuilder.sftpArguments(config: config)
        return try await ProcessRunner.run(executable: SFTPCommandBuilder.sftpPath,
                                           arguments: args,
                                           stdin: Data(batch.utf8),
                                           timeout: timeout,
                                           cancelCheck: cancellationCheck)
    }

    private func requireConnected() throws {
        guard isConnected else { throw BackendError.notConnected }
    }

    // MARK: - Listing / disk

    public func listTree(excluding patterns: [String]) async throws -> [FileEntry] {
        try requireConnected()
        let script = SFTPCommandBuilder.listScript(root: config.remotePath)
        let result = try await runSSH(remoteCommand: script, timeout: 3600)  // a big tree on a slow disk
        guard result.status == 0 else {
            // A missing remote root yields an empty tree.
            if result.status == 0 { return [] }
            throw BackendError.processFailed(command: "find", status: result.status,
                                             stderr: result.stderrText.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let matcher = ExcludeMatcher(patterns: patterns)
        return SFTPCommandBuilder.parseListOutput(result.stdoutText, root: config.remotePath)
            .filter { !matcher.isExcluded(relativePath: $0.relativePath) }
    }

    public func diskSpace() async throws -> DiskSpace {
        try requireConnected()
        let result = try await runSSH(remoteCommand: SFTPCommandBuilder.dfCommand(path: config.remotePath), timeout: 15)
        guard result.status == 0, let space = SFTPCommandBuilder.parseDFOutput(result.stdoutText) else {
            throw BackendError.processFailed(command: "df", status: result.status,
                                             stderr: result.stderrText.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return space
    }

    // MARK: - Partials

    public func partialPath(for relativePath: String) -> String {
        FileHasher.partialRelativePath(for: relativePath, length: 8)
    }

    public func partialSize(for relativePath: String) -> Int64 {
        guard let partialRemote = try? remoteURL(relativePath: partialPath(for: relativePath)) else { return 0 }
        let result = ProcessRunner.runSyncTimed(
            executable: SFTPCommandBuilder.sshPath,
            arguments: SFTPCommandBuilder.sshArguments(config: config,
                                                       remoteCommand: SFTPCommandBuilder.partialStatCommand(path: partialRemote)),
            timeout: 8
        )
        guard let result, result.status == 0 else { return 0 }
        return Int64(result.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
    }

    func partialSizeAsync(for relativePath: String) async -> Int64 {
        guard isConnected,
              let partialRemote = try? remoteURL(relativePath: partialPath(for: relativePath)) else { return 0 }
        guard let result = try? await runSSH(remoteCommand: SFTPCommandBuilder.partialStatCommand(path: partialRemote),
                                             timeout: 10),
              result.status == 0 else { return 0 }
        return Int64(result.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
    }

    // MARK: - Upload / download

    public func upload(_ localURL: URL, to relativePath: String, resumeOffset: Int64,
                       progress: @escaping @Sendable (Int64) -> Void) async throws {
        try requireConnected()
        let finalRemote = try remoteURL(relativePath: relativePath)
        let partialRemote = try remoteURL(relativePath: partialPath(for: relativePath))
        let parentRemote = (partialRemote as NSString).deletingLastPathComponent
        if !parentRemote.isEmpty {
            let mk = try await runSSH(remoteCommand: SFTPCommandBuilder.mkdirCommand(directory: parentRemote), timeout: 20)
            if mk.status != 0 {
                throw BackendError.processFailed(command: "mkdir", status: mk.status,
                                                 stderr: mk.stderrText.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }

        let totalSize = (try? FileManager.default.attributesOfItem(atPath: localURL.path)[.size] as? Int64) ?? 0
        let existing = await partialSizeAsync(for: relativePath)
        if resumeOffset <= 0 || existing == 0 {
            // Start over: remove any stale partial so reput transfers the whole file.
            if existing > 0 {
                _ = try? await runSSH(remoteCommand: SFTPCommandBuilder.rmCommand(path: partialRemote), timeout: 15)
            }
        }

        progress(resumeOffset > 0 ? min(resumeOffset, existing) : 0)
        let batch = SFTPCommandBuilder.uploadBatch(remotePartialPath: partialRemote, localSourcePath: localURL.path)

        // Poll remote partial size while sftp runs so progress callbacks are emitted.
        let pollTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 400_000_000)
                if Task.isCancelled { break }
                let size = await self.partialSizeAsync(for: relativePath)
                if size > 0 { progress(size) }
            }
        }
        defer { pollTask.cancel() }

        let result = try await runSFTP(batch: batch, timeout: nil)
        if result.status != 0 {
            let stderr = result.stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
            if SFTPCommandBuilder.isAuthFailure(stderr) {
                throw BackendError.sftpAuth("SSH key authentication failed. Password authentication is not supported. (\(stderr))")
            }
            throw BackendError.processFailed(command: "sftp reput", status: result.status, stderr: stderr)
        }
        let finalSize = await partialSizeAsync(for: relativePath)
        progress(max(finalSize, totalSize > 0 ? min(finalSize, totalSize) : finalSize))
        _ = finalRemote
    }

    public func download(_ relativePath: String, to localTempURL: URL, resumeOffset: Int64,
                         progress: @escaping @Sendable (Int64) -> Void) async throws {
        try requireConnected()
        let remoteFile = try remoteURL(relativePath: relativePath)
        try FSUtility.ensureParentDirectory(forFileAt: localTempURL)

        let tempSize = FSUtility.regularFileSize(atPath: localTempURL.path) ?? 0
        if resumeOffset <= 0 || tempSize == 0 {
            try? FileManager.default.removeItem(at: localTempURL)
        }
        progress(resumeOffset > 0 ? min(resumeOffset, tempSize) : 0)

        let batch = SFTPCommandBuilder.downloadBatch(remotePath: remoteFile, localTempPath: localTempURL.path)
        let pollTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 200_000_000)
                if Task.isCancelled { break }
                let size = FSUtility.regularFileSize(atPath: localTempURL.path) ?? 0
                if size > 0 { progress(size) }
            }
        }
        defer { pollTask.cancel() }

        let result = try await runSFTP(batch: batch)
        if result.status != 0 {
            let stderr = result.stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
            if SFTPCommandBuilder.isAuthFailure(stderr) {
                throw BackendError.sftpAuth("SSH key authentication failed. Password authentication is not supported. (\(stderr))")
            }
            throw BackendError.processFailed(command: "sftp reget", status: result.status, stderr: stderr)
        }
        let finalSize = FSUtility.regularFileSize(atPath: localTempURL.path) ?? 0
        progress(finalSize)
    }

    // MARK: - Hashing

    public func sha256(partialFor relativePath: String) async throws -> String {
        try requireConnected()
        let partialRemote = try remoteURL(relativePath: partialPath(for: relativePath))
        let result = try await runSSH(remoteCommand: SFTPCommandBuilder.shasumCommand(path: partialRemote), timeout: 3600)
        guard result.status == 0, let hash = SFTPCommandBuilder.parseShasum(result.stdoutText) else {
            let stderr = result.stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
            if stderr.lowercased().contains("no such file") {
                throw BackendError.missingPartial(relativePath)
            }
            throw BackendError.processFailed(command: "shasum", status: result.status, stderr: stderr)
        }
        return hash
    }

    public func sha256(of relativePath: String) async throws -> String {
        try requireConnected()
        let remoteFile = try remoteURL(relativePath: relativePath)
        let result = try await runSSH(remoteCommand: SFTPCommandBuilder.shasumCommand(path: remoteFile), timeout: 3600)
        guard result.status == 0, let hash = SFTPCommandBuilder.parseShasum(result.stdoutText) else {
            let stderr = result.stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
            if stderr.lowercased().contains("no such file") {
                throw BackendError.missingFile(relativePath)
            }
            throw BackendError.processFailed(command: "shasum", status: result.status, stderr: stderr)
        }
        return hash
    }

    // MARK: - Mutations

    public func commitPartial(_ relativePath: String) async throws {
        try requireConnected()
        let partialRemote = try remoteURL(relativePath: partialPath(for: relativePath))
        let finalRemote = try remoteURL(relativePath: relativePath)

        // Preferred: sftp rename (atomic rename extension where available).
        let batch = SFTPCommandBuilder.commitBatch(remotePartialPath: partialRemote, remoteFinalPath: finalRemote)
        let renameResult = try? await runSFTP(batch: batch, timeout: 60)
        if let renameResult, renameResult.status == 0 {
            return
        }
        // Fallback: remote `mv -f`, which atomically replaces the final path.
        let mvResult = try await runSSH(remoteCommand: SFTPCommandBuilder.mvCommand(from: partialRemote, to: finalRemote),
                                        timeout: 60)
        guard mvResult.status == 0 else {
            throw BackendError.processFailed(command: "rename", status: mvResult.status,
                                             stderr: mvResult.stderrText.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    public func moveItem(from: String, to: String) async throws {
        try requireConnected()
        let fromRemote = try remoteURL(relativePath: from)
        let toRemote = try remoteURL(relativePath: to)
        let missing = "syncfoldr-missing"
        let quoted = SFTPCommandBuilder.shellQuote(fromRemote)
        let result = try await runSSH(remoteCommand: "if [ ! -e \(quoted) ] && [ ! -L \(quoted) ]; then echo \(missing); else " +
                                      SFTPCommandBuilder.mvCommand(from: fromRemote, to: toRemote) + "; fi", timeout: 60)
        if result.status == 0, result.stdoutText.contains(missing) { throw BackendError.missingFile(from) }
        guard result.status == 0 else {
            throw BackendError.processFailed(command: "mv", status: result.status,
                                             stderr: result.stderrText.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    public func removeItem(_ relativePath: String) async throws {
        try requireConnected()
        let remote = try remoteURL(relativePath: relativePath)
        let result = try await runSSH(remoteCommand: SFTPCommandBuilder.rmCommand(path: remote), timeout: 30)
        guard result.status == 0 else {
            throw BackendError.processFailed(command: "rm", status: result.status,
                                             stderr: result.stderrText.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    public func createDirectory(_ relativePath: String) async throws {
        try requireConnected()
        guard !relativePath.isEmpty else { return }
        let remote = try remoteURL(relativePath: relativePath)
        let result = try await runSSH(remoteCommand: SFTPCommandBuilder.mkdirCommand(directory: remote), timeout: 20)
        guard result.status == 0 else {
            throw BackendError.processFailed(command: "mkdir", status: result.status,
                                             stderr: result.stderrText.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    public func removeDirectory(_ relativePath: String) async throws {
        try requireConnected()
        guard !relativePath.isEmpty else { return }
        let remote = try remoteURL(relativePath: relativePath)
        let result = try await runSSH(remoteCommand: SFTPCommandBuilder.rmdirCommand(path: remote), timeout: 30)
        guard result.status == 0 else {
            throw BackendError.processFailed(command: "rm -rf", status: result.status,
                                             stderr: result.stderrText.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }
}
