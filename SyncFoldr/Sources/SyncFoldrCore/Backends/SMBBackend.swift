import Foundation

/// SMB destination backend: mounts a private mount point with `mount_smbfs` and delegates
/// all file operations to a `LocalBackend` rooted at `<mount>/<subpath>`.
public final class SMBBackend: SyncBackend, CancellableTransferBackend, BackendMetadataProviding, @unchecked Sendable {
    public let config: SMBConfig
    public let baseDirectory: URL
    public var kind: DestinationKind { .smb }
    public var displayPath: String { Destination(kind: .smb, smb: config).displayPath }

    var cancellationCheck: (@Sendable () -> Bool)?
    var scanProgress: (@Sendable (Int) -> Void)?
    var scanShouldStop: (@Sendable () -> Bool)?
    /// Used instead of the Keychain entry, e.g. to browse a share before the job is saved.
    public var passwordOverride: String?

    private let stateQueue = DispatchQueue(label: "com.syncfoldr.smbbackend.state")
    private var registered = false

    /// In-process users per private mount point. The last one out unmounts, so a preview, a
    /// Browse and a sync can share a mount, and a mount left by a crash is cleaned up.
    private static let usersLock = NSLock()
    private static var users: [String: Int] = [:]

    /// Adds a user; returns the count before this one.
    static func addUser(_ path: String) -> Int {
        usersLock.lock(); defer { usersLock.unlock() }
        let before = users[path, default: 0]
        users[path] = before + 1
        return before
    }

    /// Removes a user; returns true when it was the last.
    static func removeUser(_ path: String) -> Bool {
        usersLock.lock(); defer { usersLock.unlock() }
        let left = max(0, users[path, default: 0] - 1)
        users[path] = left == 0 ? nil : left
        return left == 0
    }
    private var localBackend: LocalBackend?

    public var mountPoint: URL {
        AppPaths.mountPoint(for: config, in: baseDirectory)
    }

    /// Where the share is reachable: our private mount, or the user's own mount (Finder) when
    /// macOS refuses to mount the same share twice. We never unmount the user's.
    public var activeMountPoint: URL {
        stateQueue.sync { borrowedMount } ?? mountPoint
    }
    private var borrowedMount: URL?

    public init(config: SMBConfig, baseDirectory: URL = AppPaths.defaultBaseDirectory) {
        self.config = config
        self.baseDirectory = baseDirectory
    }

    // MARK: - Connection

    public func connect() async throws {
        let mountURL = mountPoint
        let isFirstUser = SMBBackend.addUser(mountURL.path) == 0
        stateQueue.sync { registered = true }
        do {
            try await mountAndOpen(mountURL: mountURL, isFirstUser: isFirstUser)
        } catch {
            await disconnect()
            throw error
        }
    }

    private func mountAndOpen(mountURL: URL, isFirstUser: Bool) async throws {
        var mounted = SMBBackend.mountedNow(mountURL)
        if mounted && isFirstUser {
            // Left over from a crash or an older build (maybe a hard mount): start fresh.
            if let umount = SMBBackend.umountPath() {
                _ = try? await ProcessRunner.run(executable: umount, arguments: [mountURL.path], timeout: 15)
            }
            mounted = SMBBackend.mountedNow(mountURL)
        }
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
                    // soft: fail I/O on timeout instead of hanging in the kernel when the NAS drops.
                    // nostreams: skip per-file NTFS stream lookups, costly on old SMB1 servers.
                    arguments: (password.isEmpty ? ["-N"] : []) +
                        ["-o", "soft,nostreams,nobrowse", shareURL, mountURL.path],
                    timeout: 60
                )
                if result.status != 0 && !SMBBackend.mountedNow(mountURL) {  // a parallel connect may have won
                    let stderr = SMBBackend.redact(result.stderrText, secret: password)
                    if stderr.contains("File exists"),
                       let output = ProcessRunner.runSyncTimed(executable: "/sbin/mount", arguments: [], timeout: 5)?.stdoutText,
                       let existing = SMBBackend.existingMount(host: config.host, share: config.share, mountOutput: output) {
                        stateQueue.sync { borrowedMount = URL(fileURLWithPath: existing) }
                    } else {
                        throw BackendError.smbMountFailed(stderr.trimmingCharacters(in: .whitespacesAndNewlines))
                    }
                }
            } catch let error as BackendError {
                throw error
            } catch {
                let message = SMBBackend.redact(error.localizedDescription, secret: password)
                throw BackendError.smbMountFailed(message)
            }
        }

        let mountURL = activeMountPoint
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
        backend.scanProgress = scanProgress
        backend.scanShouldStop = scanShouldStop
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
        let wasRegistered = stateQueue.sync { () -> Bool in
            let value = registered
            registered = false
            localBackend = nil
            borrowedMount = nil
            return value
        }
        guard wasRegistered, SMBBackend.removeUser(mountPoint.path) else { return }
        let mountPath = mountPoint.path
        if let umount = SMBBackend.umountPath() {
            let result = try? await ProcessRunner.run(executable: umount, arguments: [mountPath], timeout: 30)
            // Ignore "not mounted" and similar errors.
            _ = result
        }
        // rmdir, never removeItem: if the unmount failed, removeItem would delete the NAS files
        // through the live mount. rmdir only removes an empty mount point.
        rmdir(mountPath)
    }

    // MARK: - Delegation

    private func backend() throws -> LocalBackend {
        guard let backend = stateQueue.sync(execute: { localBackend }) else {
            throw BackendError.notConnected
        }
        return backend
    }

    public func listTree(excluding patterns: [String]) async throws -> [FileEntry] {
        try await backend().listTree(excluding: patterns)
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

    static func mountedNow(_ mountURL: URL) -> Bool {
        isMounted(mountPoint: mountURL, commandRunner: { args in
            guard let first = args.first else { return nil }
            return ProcessRunner.runSyncTimed(executable: first, arguments: [], timeout: 5)?.stdoutText
        })
    }

    static func isMounted(mountPoint: URL, commandRunner: ([String]) -> String?) -> Bool {
        guard let output = commandRunner(["/sbin/mount"]) ?? commandRunner(["/usr/sbin/mount"]) else {
            return false
        }
        return parseIsMounted(mountOutput: output, mountPoint: mountPoint.path)
    }

    /// The mount point of `//…@host/share` in `mount` output, e.g. Finder's /Volumes/DRIVE2.
    static func existingMount(host: String, share: String, mountOutput: String) -> String? {
        for line in mountOutput.split(separator: "\n") {
            guard line.contains("(smbfs"), let on = line.range(of: " on "),
                  let paren = line.range(of: " (", range: on.upperBound..<line.endIndex) else { continue }
            let source = line[..<on.lowerBound].lowercased()
            let wanted = "@\(host)/\(share)".lowercased()
            let encoded = "@\(host)/\(share.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? share)".lowercased()
            if source.hasSuffix(wanted) || source.hasSuffix(encoded) {
                return String(line[on.upperBound..<paren.lowerBound])
            }
        }
        return nil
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
