import Foundation

/// Local-filesystem destination backend rooted at an absolute folder path.
public final class LocalBackend: SyncBackend, CancellableTransferBackend {
    public let root: URL
    public var kind: DestinationKind { .local }
    public var displayPath: String { root.path }

    var cancellationCheck: (@Sendable () -> Bool)?
    var scanProgress: (@Sendable (Int) -> Void)?
    var scanShouldStop: (@Sendable () -> Bool)?

    private let stateQueue = DispatchQueue(label: "com.syncfoldr.localbackend.state")
    private var _connected = false
    /// Volume the root was on at connect.
    private var rootDevice: dev_t?
    /// Folders known to exist. Each mkdir check is a network round trip on a NAS mount.
    private var knownDirectories: Set<String> = []

    private func ensureParent(of url: URL) throws {
        let dir = url.deletingLastPathComponent().path
        if stateQueue.sync(execute: { knownDirectories.contains(dir) }) { return }
        try checkSameVolume()
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        stateQueue.sync { _ = knownDirectories.insert(dir) }
    }

    /// When a share drops, its mount point becomes a plain local folder: writing there would
    /// "back up" files onto this same Mac. Refuse unless the root is still on the same volume.
    private func checkSameVolume() throws {
        guard let expected = stateQueue.sync(execute: { rootDevice }) else { throw BackendError.notConnected }
        guard Self.device(of: root) == expected else { throw BackendError.notConnected }
    }

    private static func device(of url: URL) -> dev_t? {
        var st = stat()
        return stat(url.path, &st) == 0 ? st.st_dev : nil
    }

    /// Anything removed or moved may have been a cached folder.
    private func forgetDirectories() {
        stateQueue.sync { knownDirectories.removeAll() }
    }

    public init(root: URL) {
        self.root = root.standardizedFileURL
    }

    // MARK: - Connection

    public func connect() async throws {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: root.path, isDirectory: &isDir) {
            guard isDir.boolValue else { throw PathValidationError.destinationNotDirectory(root.path) }
        } else {
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
        }
        guard let device = Self.device(of: root) else { throw BackendError.notConnected }
        // Reconnecting after an external volume vanished: its path may now be a folder on this Mac's own disk.
        let own = Self.device(of: URL(fileURLWithPath: NSHomeDirectory()))
        if let before = stateQueue.sync(execute: { rootDevice }), before != own, device == own {
            throw BackendError.notConnected
        }
        stateQueue.sync { _connected = true; rootDevice = device; knownDirectories.removeAll() }
    }

    public func disconnect() async {
        stateQueue.sync { _connected = false }
    }

    // MARK: - Paths

    private func isConnected() -> Bool {
        stateQueue.sync { _connected }
    }

    private func url(for relativePath: String) throws -> URL {
        guard PathValidator.isSafeRelativePath(relativePath) else {
            throw BackendError.invalidRelativePath(relativePath)
        }
        return try PathValidator.resolve(relativePath: relativePath, under: root)
    }

    public func partialPath(for relativePath: String) -> String {
        FileHasher.partialRelativePath(for: relativePath)
    }

    public func partialSize(for relativePath: String) -> Int64 {
        let partialRel = partialPath(for: relativePath)
        guard let url = try? url(for: partialRel),
              let info = FSUtility.lstatInfo(atPath: url.path), !info.isDirectory else {
            return 0
        }
        return info.size
    }

    // MARK: - Listing / disk

    public func listTree(excluding patterns: [String]) async throws -> [FileEntry] {
        guard isConnected() else { throw BackendError.notConnected }
        let stop = scanShouldStop
        return try LocalScanner.scan(root: root, excludedPatterns: patterns,
                                     shouldStop: { Task.isCancelled || stop?() == true },
                                     progress: scanProgress,
                                     onUnreadable: { _, error in
                                         // A folder we may not open is skipped; any other failure means the
                                         // listing is incomplete, so stop rather than act on half a tree.
                                         let ns = error as NSError
                                         let denied = ns.code == CocoaError.fileReadNoPermission.rawValue
                                             || (ns.domain == NSPOSIXErrorDomain && [EACCES, EPERM].contains(Int32(ns.code)))
                                         if !denied && !(error is DuplicateNameError) { throw error }
                                     })
    }

    public func diskSpace() async throws -> DiskSpace {
        guard isConnected() else { throw BackendError.notConnected }
        guard let space = FSUtility.diskSpace(atPath: root.path) else {
            throw POSIXError(.EIO)
        }
        return space
    }

    // MARK: - Upload / download

    public func upload(_ localURL: URL, to relativePath: String, resumeOffset: Int64,
                       progress: @escaping @Sendable (Int64) -> Void) async throws {
        guard isConnected() else { throw BackendError.notConnected }
        let destFinal = try url(for: relativePath)
        let partialRel = partialPath(for: relativePath)
        let partialURL = try url(for: partialRel)
        try ensureParent(of: partialURL)

        let sourceHandle = try FileHandle(forReadingFrom: localURL)
        defer { try? sourceHandle.close() }

        // One open per file: every extra exists/create/reopen/truncate is a round trip on a NAS.
        var startOffset: Int64 = 0
        if resumeOffset > 0, let existing = FSUtility.regularFileSize(atPath: partialURL.path), existing > 0 {
            startOffset = min(resumeOffset, existing)  // never trust bytes beyond resumeOffset
        }
        let flags = startOffset > 0 ? O_WRONLY : (O_WRONLY | O_CREAT | O_TRUNC)
        var fd = open(partialURL.path, flags, 0o644)
        if fd < 0, errno == ENOENT {
            // The folder vanished since it was cached (deleted on the NAS): make it again.
            forgetDirectories()
            try ensureParent(of: partialURL)
            fd = open(partialURL.path, flags, 0o644)
        }
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        var closed = false
        defer {
            if !closed { try? handle.close() }
        }
        if startOffset > 0 {
            try handle.truncate(atOffset: UInt64(startOffset))
            try handle.seek(toOffset: UInt64(startOffset))
            try sourceHandle.seek(toOffset: UInt64(startOffset))
        }

        var written = startOffset
        progress(written)
        let chunkSize = 512 * 1024
        while true {
            if cancellationCheck?() == true { throw SyncCancelledError() }
            let data = try sourceHandle.read(upToCount: chunkSize) ?? Data()
            if data.isEmpty { break }
            try handle.write(contentsOf: data)
            written += Int64(data.count)
            progress(written)
        }
        // Source modification date on the open partial (the rename carries it to the final file),
        // set before fsync so one flush covers data and date.
        if let sourceModified = FSUtility.modificationDate(atPath: localURL.path) {
            var times = [timeval](repeating: timeval(), count: 2)
            let seconds = sourceModified.timeIntervalSince1970
            times[0] = timeval(tv_sec: Int(seconds), tv_usec: Int32((seconds - floor(seconds)) * 1_000_000))
            times[1] = times[0]
            _ = futimes(fd, times)
        }
        try FSUtility.fsyncDescriptor(fd)
        try handle.close()
        closed = true
        _ = destFinal
    }

    public func download(_ relativePath: String, to localTempURL: URL, resumeOffset: Int64,
                         progress: @escaping @Sendable (Int64) -> Void) async throws {
        guard isConnected() else { throw BackendError.notConnected }
        let sourceURL = try url(for: relativePath)
        guard let sourceInfo = FSUtility.lstatInfo(atPath: sourceURL.path), !sourceInfo.isDirectory else {
            throw BackendError.missingFile(relativePath)
        }
        try FSUtility.ensureParentDirectory(forFileAt: localTempURL)

        let tempSizeBefore = FSUtility.regularFileSize(atPath: localTempURL.path) ?? 0
        var startOffset: Int64 = 0
        if resumeOffset > 0 && tempSizeBefore > 0 {
            startOffset = min(resumeOffset, tempSizeBefore, sourceInfo.size)
        }
        if startOffset == 0 {
            try? FileManager.default.removeItem(at: localTempURL)
        }

        let sourceHandle = try FileHandle(forReadingFrom: sourceURL)
        defer { try? sourceHandle.close() }
        if !FileManager.default.fileExists(atPath: localTempURL.path) {
            FileManager.default.createFile(atPath: localTempURL.path, contents: nil)
        }
        let tempHandle = try FileHandle(forWritingTo: localTempURL)
        var closed = false
        defer { if !closed { try? tempHandle.close() } }

        if startOffset > 0 {
            try tempHandle.seek(toOffset: UInt64(startOffset))
            try sourceHandle.seek(toOffset: UInt64(startOffset))
        } else {
            try tempHandle.truncate(atOffset: 0)
            try sourceHandle.seek(toOffset: 0)
        }

        var written = startOffset
        progress(written)
        let chunkSize = 512 * 1024
        while true {
            if cancellationCheck?() == true { throw SyncCancelledError() }
            let data = try sourceHandle.read(upToCount: chunkSize) ?? Data()
            if data.isEmpty { break }
            try tempHandle.write(contentsOf: data)
            written += Int64(data.count)
            progress(written)
        }
        try FSUtility.fsyncDescriptor(tempHandle.fileDescriptor)
        try tempHandle.close()
        closed = true
        _ = sourceInfo
    }

    // MARK: - Hashing

    public func sha256(partialFor relativePath: String) async throws -> String {
        guard isConnected() else { throw BackendError.notConnected }
        let partialURL = try url(for: partialPath(for: relativePath))
        guard FileManager.default.fileExists(atPath: partialURL.path) else {
            throw BackendError.missingPartial(relativePath)
        }
        return try FileHasher.sha256(of: partialURL)
    }

    public func sha256(of relativePath: String) async throws -> String {
        guard isConnected() else { throw BackendError.notConnected }
        let fileURL = try url(for: relativePath)
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            throw BackendError.missingFile(relativePath)
        }
        return try FileHasher.sha256(of: fileURL)
    }

    // MARK: - Mutations

    public func commitPartial(_ relativePath: String) async throws {
        guard isConnected() else { throw BackendError.notConnected }
        let partialURL = try url(for: partialPath(for: relativePath))
        let finalURL = try url(for: relativePath)
        // No second fsync: upload() flushed the partial before closing it.
        try checkSameVolume()
        try ensureParent(of: finalURL)
        do {
            try FSUtility.atomicRename(from: partialURL.path, to: finalURL.path)
        } catch let error as POSIXError where error.code == .ENOENT {
            throw BackendError.missingPartial(relativePath)
        } catch {
            // Fall back to FileManager replacement for cross-device or unusual cases.
            if FileManager.default.fileExists(atPath: finalURL.path) {
                _ = try FileManager.default.replaceItemAt(finalURL, withItemAt: partialURL)
            } else {
                try FileManager.default.moveItem(at: partialURL, to: finalURL)
            }
        }
    }

    public func moveItem(from: String, to: String) async throws {
        guard isConnected() else { throw BackendError.notConnected }
        let fromURL = try url(for: from)
        let toURL = try url(for: to)
        try checkSameVolume()
        // Only a definite "not there" is missingFile: callers overwrite on it, so a timeout must not pass for one.
        var st = stat()
        guard lstat(fromURL.path, &st) == 0 else {
            let code = POSIXErrorCode(rawValue: errno) ?? .EIO
            throw code == .ENOENT ? BackendError.missingFile(from) : POSIXError(code)
        }
        forgetDirectories()
        try FSUtility.ensureParentDirectory(forFileAt: toURL)
        if FileManager.default.fileExists(atPath: toURL.path) {
            try FileManager.default.removeItem(at: toURL)
        }
        do {
            try FileManager.default.moveItem(at: fromURL, to: toURL)
        } catch {
            try FileManager.default.copyItem(at: fromURL, to: toURL)
            try FileManager.default.removeItem(at: fromURL)
        }
    }

    public func removeItem(_ relativePath: String) async throws {
        guard isConnected() else { throw BackendError.notConnected }
        let fileURL = try url(for: relativePath)
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        forgetDirectories()
        try FileManager.default.removeItem(at: fileURL)
    }

    public func createDirectory(_ relativePath: String) async throws {
        guard isConnected() else { throw BackendError.notConnected }
        guard !relativePath.isEmpty else { return }
        let dir = try url(for: relativePath)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    public func removeDirectory(_ relativePath: String) async throws {
        guard isConnected() else { throw BackendError.notConnected }
        guard !relativePath.isEmpty else { return }
        let dir = try url(for: relativePath)
        guard FileManager.default.fileExists(atPath: dir.path) else { return }
        forgetDirectories()
        try FileManager.default.removeItem(at: dir)
    }
}
