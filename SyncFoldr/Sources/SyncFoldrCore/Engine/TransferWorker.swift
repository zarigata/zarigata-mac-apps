import Foundation

/// Result metadata of a single verified transfer.
public struct TransferOutcome: Sendable, Equatable {
    public var sha256: String
    public var size: Int64
    public var modified: Date

    public init(sha256: String, size: Int64, modified: Date) {
        self.sha256 = sha256
        self.size = size
        self.modified = modified
    }
}

/// Internal capability allowing the worker to read final file metadata from a backend
/// without changing the `SyncBackend` contract.
protocol BackendMetadataProviding: AnyObject {
    func statEntry(for relativePath: String) async -> FileEntry?
}

extension LocalBackend: BackendMetadataProviding {
    func statEntry(for relativePath: String) async -> FileEntry? {
        guard let url = try? PathValidator.resolve(relativePath: relativePath, under: root),
              let info = FSUtility.lstatInfo(atPath: url.path), !info.isDirectory else { return nil }
        return FileEntry(relativePath: relativePath, isDirectory: false, isSymlink: false,
                         size: info.size, modified: info.modified)
    }
}

extension SFTPBackend: BackendMetadataProviding {
    func statEntry(for relativePath: String) async -> FileEntry? {
        guard isConnected, let remote = try? remoteURL(relativePath: relativePath) else { return nil }
        let command = "stat -f '%z|%m' -- \(SFTPCommandBuilder.shellQuote(remote)) 2>/dev/null || stat -c '%s|%Y' -- \(SFTPCommandBuilder.shellQuote(remote))"
        guard let result = try? await runSSH(remoteCommand: command, timeout: 15),
              result.status == 0 else { return nil }
        let parts = result.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: "|").map(String.init)
        guard parts.count == 2, let size = Int64(parts[0]), let mtime = Double(parts[1]) else { return nil }
        return FileEntry(relativePath: relativePath, isDirectory: false, isSymlink: false,
                         size: size, modified: Date(timeIntervalSince1970: mtime))
    }
}

/// Performs verified, resumable, retried single-file transfers.
public final class TransferWorker {
    public static let defaultMaxRetries = 2
    private let backend: SyncBackend
    private let sourceRoot: URL
    private let control: RunControl
    private let verifyChecksums: Bool
    private let maxRetries: Int

    public init(backend: SyncBackend,
                sourceRoot: URL,
                control: RunControl,
                verifyChecksums: Bool = true,
                maxRetries: Int = TransferWorker.defaultMaxRetries) {
        self.backend = backend
        self.sourceRoot = sourceRoot.standardizedFileURL
        self.control = control
        self.verifyChecksums = verifyChecksums
        self.maxRetries = maxRetries
    }

    // MARK: - Upload (source -> destination)

    /// Transfers a local source file to the backend: partial upload (resumed) -> hash verify -> commit.
    /// `archiveTo` is where a version already at `relativePath` is moved just before the new one lands.
    @discardableResult
    public func upload(relativePath: String,
                       archiveTo: String,
                       progress: (@Sendable (Int64) -> Void)? = nil) async throws -> TransferOutcome {
        guard PathValidator.isSafeRelativePath(relativePath) else {
            throw BackendError.invalidRelativePath(relativePath)
        }
        let localURL = try PathValidator.resolve(relativePath: relativePath, under: sourceRoot)
        guard let info = FSUtility.lstatInfo(atPath: localURL.path), !info.isDirectory else {
            throw BackendError.missingFile(relativePath)
        }
        let localSize = info.size
        let localModified = info.modified
        let localHash = try FileHasher.sha256(of: localURL)

        try await control.checkpoint()

        var attempt = 0
        var lastError: Error?

        while attempt <= maxRetries {
            if attempt > 0 {
                // Backoff between retries; cancellable via checkpoint.
                try? await Task.sleep(nanoseconds: UInt64(150_000_000 * attempt))
            }
            try await control.checkpoint()
            do {
                let existing = await partialSize(for: relativePath)
                var resumeOffset: Int64 = 0
                if existing > 0 && existing <= localSize {
                    resumeOffset = existing
                } else if existing > localSize {
                    // A stale/larger partial cannot be resumed; discard it.
                    try? await backend.removeItem(backend.partialPath(for: relativePath))
                }

                try await backend.upload(localURL, to: relativePath, resumeOffset: resumeOffset) { written in
                    progress?(written)
                }

                if verifyChecksums {
                    let remotePartialHash = try await backend.sha256(partialFor: relativePath)
                    guard remotePartialHash.lowercased() == localHash.lowercased() else {
                        // Checksum mismatch: discard partial and retry from scratch.
                        try? await backend.removeItem(backend.partialPath(for: relativePath))
                        throw TransferVerificationError.checksumMismatch(
                            path: relativePath,
                            expected: localHash,
                            actual: remotePartialHash
                        )
                    }
                }

                do {
                    try await backend.moveItem(from: relativePath, to: archiveTo)
                } catch BackendError.missingFile {
                    // Nothing there yet.
                }
                try await backend.commitPartial(relativePath)

                var finalModified = localModified
                if let provider = backend as? BackendMetadataProviding,
                   let stat = await provider.statEntry(for: relativePath) {
                    finalModified = stat.modified
                }
                progress?(localSize)
                return TransferOutcome(sha256: localHash, size: localSize, modified: finalModified)
            } catch let error as SyncCancelledError {
                throw error
            } catch let error as TransferVerificationError {
                lastError = error
                attempt += 1
                if attempt > maxRetries { throw error }
            } catch {
                if control.shouldInterrupt() { throw SyncCancelledError() }
                lastError = error
                attempt += 1
                if attempt > maxRetries { throw error }
            }
        }
        throw lastError ?? BackendError.missingFile(relativePath)
    }

    // MARK: - Download (destination -> source)

    /// Transfers a backend file into the local source tree: verify remote hash, download into a
    /// local temp partial (resumed), verify local hash, then atomically rename over the final path.
    @discardableResult
    public func download(_ relativePath: String,
                         expected: FileEntry,
                         keepOldVersion: (URL) throws -> Void,
                         progress: (@Sendable (Int64) -> Void)? = nil) async throws -> TransferOutcome {
        guard PathValidator.isSafeRelativePath(relativePath) else {
            throw BackendError.invalidRelativePath(relativePath)
        }
        let finalURL = try PathValidator.resolve(relativePath: relativePath, under: sourceRoot)
        let tempURL = tempPartialURL(for: relativePath, finalURL: finalURL)
        try FSUtility.ensureParentDirectory(forFileAt: finalURL)

        // Hash of the destination's final file (also serves as the manifest hash).
        let expectedHash = try await backend.sha256(of: relativePath)

        try await control.checkpoint()

        var attempt = 0
        var lastError: Error?

        while attempt <= maxRetries {
            if attempt > 0 {
                try? await Task.sleep(nanoseconds: UInt64(150_000_000 * attempt))
            }
            try await control.checkpoint()
            do {
                let existingTemp = FSUtility.regularFileSize(atPath: tempURL.path) ?? 0
                var resumeOffset: Int64 = 0
                if existingTemp > 0 && existingTemp <= expected.size {
                    resumeOffset = existingTemp
                } else if existingTemp > expected.size {
                    try? FileManager.default.removeItem(at: tempURL)
                }

                try await backend.download(relativePath, to: tempURL, resumeOffset: resumeOffset) { written in
                    progress?(written)
                }

                guard FileManager.default.fileExists(atPath: tempURL.path) else {
                    throw BackendError.missingFile(relativePath)
                }

                if verifyChecksums {
                    let localHash = try FileHasher.sha256(of: tempURL)
                    guard localHash.lowercased() == expectedHash.lowercased() else {
                        try? FileManager.default.removeItem(at: tempURL)
                        throw TransferVerificationError.checksumMismatch(
                            path: relativePath,
                            expected: expectedHash,
                            actual: localHash
                        )
                    }
                }

                if FileManager.default.fileExists(atPath: finalURL.path) { try keepOldVersion(finalURL) }

                // Atomic rename over the final source path, preserving the destination mtime so
                // subsequent scans compare equal against the manifest.
                do {
                    try FSUtility.atomicRename(from: tempURL.path, to: finalURL.path)
                } catch {
                    try FSUtility.fsyncFile(path: tempURL.path)
                    _ = try FileManager.default.replaceItemAt(finalURL, withItemAt: tempURL)
                }
                FSUtility.setModificationDate(expected.modified, atPath: finalURL.path)

                let finalSize = FSUtility.regularFileSize(atPath: finalURL.path) ?? expected.size
                progress?(finalSize)
                return TransferOutcome(sha256: expectedHash, size: finalSize, modified: expected.modified)
            } catch let error as SyncCancelledError {
                throw error
            } catch let error as TransferVerificationError {
                lastError = error
                attempt += 1
                if attempt > maxRetries { throw error }
            } catch {
                if control.shouldInterrupt() { throw SyncCancelledError() }
                lastError = error
                attempt += 1
                if attempt > maxRetries { throw error }
            }
        }
        throw lastError ?? BackendError.missingFile(relativePath)
    }

    // MARK: - Helpers

    /// True when the local file still has this content (only its date changed).
    func localContentMatches(_ relativePath: String, sha256: String) async -> Bool {
        guard let url = try? PathValidator.resolve(relativePath: relativePath, under: sourceRoot) else { return false }
        return (try? FileHasher.sha256(of: url)) == sha256
    }

    func tempPartialURL(for relativePath: String, finalURL: URL) -> URL {
        // `.<name>.syncfoldr-part` next to the final file; excluded from scans by suffix.
        let name = finalURL.lastPathComponent
        return finalURL.deletingLastPathComponent().appendingPathComponent(".\(name).syncfoldr-part")
    }

    private func partialSize(for relativePath: String) async -> Int64 {
        if let asyncSizer = backend as? AsyncPartialSizing {
            return await asyncSizer.partialSizeAsync(for: relativePath)
        }
        return backend.partialSize(for: relativePath)
    }
}

public enum TransferVerificationError: Error, LocalizedError, Equatable, Sendable {
    case checksumMismatch(path: String, expected: String, actual: String)

    public var errorDescription: String? {
        switch self {
        case let .checksumMismatch(path, expected, actual):
            return "Checksum mismatch for \(path): expected \(expected), got \(actual)."
        }
    }
}
