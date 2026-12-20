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
        stateQueue.sync { _connected = true }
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
                                     progress: scanProgress)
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
        try FSUtility.ensureParentDirectory(forFileAt: partialURL)

        let sourceHandle = try FileHandle(forReadingFrom: localURL)
        defer { try? sourceHandle.close() }

        let destSizeBefore = FSUtility.regularFileSize(atPath: partialURL.path) ?? 0
        let startOffset: Int64
        let truncate: Bool
        if resumeOffset > 0 && destSizeBefore > 0 {
            // Resume; never trust bytes beyond resumeOffset.
            startOffset = min(resumeOffset, destSizeBefore)
            truncate = destSizeBefore != startOffset
        } else {
            startOffset = 0
            truncate = true
        }

        let fm = FileManager.default
        if truncate && fm.fileExists(atPath: partialURL.path) {
            try fm.removeItem(at: partialURL)
        }
        if !fm.fileExists(atPath: partialURL.path) {
            fm.createFile(atPath: partialURL.path, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: partialURL)
        var closed = false
        defer {
            if !closed { try? handle.close() }
        }
        if startOffset > 0 {
            try handle.seek(toOffset: UInt64(startOffset))
            try sourceHandle.seek(toOffset: UInt64(startOffset))
        } else {
            try handle.truncate(atOffset: 0)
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
        try FSUtility.fsyncDescriptor(handle.fileDescriptor)
        try handle.close()
        closed = true
        // Preserve the source's modification date on the partial so commits carry it to the final file.
        if let sourceModified = FSUtility.modificationDate(atPath: localURL.path) {
            FSUtility.setModificationDate(sourceModified, atPath: partialURL.path)
        }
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
        guard FileManager.default.fileExists(atPath: partialURL.path) else {
            throw BackendError.missingPartial(relativePath)
        }
        try FSUtility.fsyncFile(path: partialURL.path)
        try FSUtility.ensureParentDirectory(forFileAt: finalURL)
        do {
            try FSUtility.atomicRename(from: partialURL.path, to: finalURL.path)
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
        guard FileManager.default.fileExists(atPath: fromURL.path) else {
            throw BackendError.missingFile(from)
        }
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
        try FileManager.default.removeItem(at: dir)
    }
}
