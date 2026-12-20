import Foundation

/// SMB destination backend: mounts a private mount point with `mount_smbfs` and delegates
/// all file operations to a `LocalBackend` rooted at `<mount>/<subpath>`.
public final class SMBBackend: SyncBackend, CancellableTransferBackend, BackendMetadataProviding, @unchecked Sendable {
    public let config: SMBConfig
    public let baseDirectory: URL
    public var kind: DestinationKind { .smb }
    public var displayPath: String { Destination(kind: .smb, smb: config).displayPath }

    var cancellationCheck: (@Sendable () -> Bool)?
    /// Used instead of the Keychain entry, e.g. to browse a share before the job is saved.
    public var passwordOverride: String?

    private let stateQueue = DispatchQueue(label: "com.syncfoldr.smbbackend.state")
    private var didMount = false
    private var localBackend: LocalBackend?

    public var mountPoint: URL {
        AppPaths.mountPoint(for: config, in: baseDirectory)
    }

    public init(config: SMBConfig, baseDirectory: URL = AppPaths.defaultBaseDirectory) {
        self.config = config
        self.baseDirectory = baseDirectory
    }

    // MARK: - Connection

    public func connect() async throws {
        let mountURL = mountPoint
        let mounted = SMBBackend.isMounted(mountPoint: mountURL, commandRunner: { args in
            guard let first = args.first else { return nil }
            return ProcessRunner.runSyncTimed(executable: first, arguments: [], timeout: 5)?.stdoutText
        })
        if !mounted {
            let account = Keychain.smbAccount(config)
            let password: String
            do {
                // No stored password means guest access (common on older NAS boxes).
                password = try passwordOverride ?? Keychain.password(service: Keychain.smbService, account: account) ?? ""
            } catch {
                throw BackendError.keychain(error.localizedDescription)
            }

            try? FileManager.default.createDirectory(at: mountURL, withIntermediateDirectories: true)
            try? FileManager.default.createDirectory(at: AppPaths.mountsDirectory(in: baseDirectory),
                                                     withIntermediateDirectories: true)

            // mount_smbfs //user:password@host/share <mount>; URL-encode credentials so
            // special characters (@, :, /, space) do not break URL parsing.
            let encodedUser = SMBBackend.encodeCredential(config.username)
            let encodedPassword = SMBBackend.encodeCredential(password)
            let authPart = password.isEmpty ? encodedUser : "\(encodedUser):\(encodedPassword)"
            let shareURL = "//\(authPart)@\(config.host)/\(config.share)"

            do {
                let result = try await ProcessRunner.run(
                    executable: "/sbin/mount_smbfs",
                    // -N: never prompt for a password (we have no tty); guest mounts need it.
                    arguments: (password.isEmpty ? ["-N"] : []) + [shareURL, mountURL.path]
                )
                if result.status != 0 {
                    let stderr = SMBBackend.redact(result.stderrText, secret: password)
                    throw BackendError.smbMountFailed(stderr.trimmingCharacters(in: .whitespacesAndNewlines))
                }
            } catch let error as BackendError {
                throw error
            } catch {
                let message = SMBBackend.redact(error.localizedDescription, secret: password)
                throw BackendError.smbMountFailed(message)
            }
            stateQueue.sync { didMount = true }
        } else {
            stateQueue.sync { didMount = false }
        }

        var rootURL = mountURL
        let sub = config.subpath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if !sub.isEmpty {
            // Validate subpath components (no traversal).
            guard PathValidator.isSafeRelativePath(sub) else {
                throw BackendError.invalidRelativePath(config.subpath)
            }
            rootURL = try PathValidator.resolve(relativePath: sub, under: mountURL)
            try? FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        }
        let backend = LocalBackend(root: rootURL)
        backend.cancellationCheck = cancellationCheck
        try await backend.connect()
        stateQueue.sync { localBackend = backend }
    }

    func statEntry(for relativePath: String) async -> FileEntry? {
        guard let url = try? PathValidator.resolve(relativePath: relativePath, under: try rootURLForStat()) else { return nil }
        guard let info = FSUtility.lstatInfo(atPath: url.path), !info.isDirectory else { return nil }
        return FileEntry(relativePath: relativePath, isDirectory: false, isSymlink: false,
                         size: info.size, modified: info.modified)
    }

    private func rootURLForStat() throws -> URL {
        let backend = try backend()
        return backend.root
    }

    public func disconnect() async {
        let backend = stateQueue.sync { localBackend }
        await backend?.disconnect()
        let shouldUnmount = stateQueue.sync { () -> Bool in
            let value = didMount
            didMount = false
            localBackend = nil
            return value
        }
        guard shouldUnmount else { return }
        let mountPath = mountPoint.path
        if let umount = SMBBackend.umountPath() {
            let result = try? await ProcessRunner.run(executable: umount, arguments: [mountPath])
            // Ignore "not mounted" and similar errors.
            _ = result
        }
        try? FileManager.default.removeItem(at: mountPoint)
    }

    // MARK: - Delegation

    private func backend() throws -> LocalBackend {
        guard let backend = stateQueue.sync(execute: { localBackend }) else {
            throw BackendError.notConnected
        }
        return backend
    }

    public func listTree() async throws -> [FileEntry] {
        try await backend().listTree()
    }

    public func diskSpace() async throws -> DiskSpace {
        try await backend().diskSpace()
    }

    public func partialPath(for relativePath: String) -> String {
        FileHasher.partialRelativePath(for: relativePath)
    }

    public func partialSize(for relativePath: String) -> Int64 {
        guard let backend = stateQueue.sync(execute: { localBackend }) else { return 0 }
        return backend.partialSize(for: relativePath)
    }

    public func upload(_ localURL: URL, to relativePath: String, resumeOffset: Int64,
                       progress: @escaping @Sendable (Int64) -> Void) async throws {
        try await backend().upload(localURL, to: relativePath, resumeOffset: resumeOffset, progress: progress)
    }

    public func download(_ relativePath: String, to localTempURL: URL, resumeOffset: Int64,
                         progress: @escaping @Sendable (Int64) -> Void) async throws {
        try await backend().download(relativePath, to: localTempURL, resumeOffset: resumeOffset, progress: progress)
    }

    public func sha256(partialFor relativePath: String) async throws -> String {
        try await backend().sha256(partialFor: relativePath)
    }

    public func sha256(of relativePath: String) async throws -> String {
        try await backend().sha256(of: relativePath)
    }

    public func commitPartial(_ relativePath: String) async throws {
        try await backend().commitPartial(relativePath)
    }

    public func moveItem(from: String, to: String) async throws {
        try await backend().moveItem(from: from, to: to)
    }

    public func removeItem(_ relativePath: String) async throws {
        try await backend().removeItem(relativePath)
    }

    public func createDirectory(_ relativePath: String) async throws {
        try await backend().createDirectory(relativePath)
    }

    public func removeDirectory(_ relativePath: String) async throws {
        try await backend().removeDirectory(relativePath)
    }

    // MARK: - Helpers

    static func encodeCredential(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    static func redact(_ text: String, secret: String) -> String {
        guard !secret.isEmpty else { return text }
        var result = text.replacingOccurrences(of: secret, with: "••••")
        if let encoded = secret.addingPercentEncoding(withAllowedCharacters: .alphanumerics), encoded != secret {
            result = result.replacingOccurrences(of: encoded, with: "••••")
        }
        return result
    }

    static func isMounted(mountPoint: URL, commandRunner: ([String]) -> String?) -> Bool {
        guard let output = commandRunner(["/sbin/mount"]) ?? commandRunner(["/usr/sbin/mount"]) else {
            return false
        }
        return parseIsMounted(mountOutput: output, mountPoint: mountPoint.path)
    }

    static func parseIsMounted(mountOutput: String, mountPoint: String) -> Bool {
        let target = " on \(mountPoint) ("
        return mountOutput.contains(target)
    }

    static func umountPath() -> String? {
        let candidates = ["/sbin/umount", "/usr/sbin/umount", "/usr/bin/umount"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}
