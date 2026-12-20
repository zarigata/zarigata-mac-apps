import Foundation
import CryptoKit

public enum BackendError: Error, LocalizedError, Equatable, Sendable {
    case notConnected
    case invalidRelativePath(String)
    case missingLocalPath
    case missingSMBConfig
    case missingSFTPConfig
    case missingPartial(String)
    case missingFile(String)
    case processFailed(command: String, status: Int32, stderr: String)
    case keychain(String)
    case smbMountFailed(String)
    case sftpAuth(String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .notConnected:
            return "Backend is not connected."
        case let .invalidRelativePath(path):
            return "Invalid relative path: \(path)"
        case .missingLocalPath:
            return "Local destination path is missing."
        case .missingSMBConfig:
            return "SMB configuration is missing."
        case .missingSFTPConfig:
            return "SFTP configuration is missing."
        case let .missingPartial(path):
            return "Partial file does not exist for \(path)."
        case let .missingFile(path):
            return "File does not exist: \(path)."
        case let .processFailed(command, status, stderr):
            let trimmed = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty
                ? "\(command) failed with status \(status)."
                : "\(command) failed (\(status)): \(trimmed)"
        case let .keychain(message):
            return "Keychain error: \(message)"
        case let .smbMountFailed(message):
            return "SMB mount failed: \(message)"
        case let .sftpAuth(message):
            return "SFTP connection failed: \(message)"
        case .cancelled:
            return "Transfer cancelled."
        }
    }
}

public protocol SyncBackend: AnyObject {
    var kind: DestinationKind { get }
    var displayPath: String { get }
    func connect() async throws
    func disconnect() async
    /// Recursive file list (files only, relative paths). Entries matching `patterns` are skipped
    /// while walking, so excluded folders are never listed over the network.
    func listTree(excluding patterns: [String]) async throws -> [FileEntry]
    func diskSpace() async throws -> DiskSpace
    /// Partial path for relativePath, e.g. "dir/.<hash>.syncfoldr-part".
    func partialPath(for relativePath: String) -> String
    /// Size in bytes of an existing partial file, 0 if none.
    func partialSize(for relativePath: String) -> Int64
    /// Stream localURL into the backend partial file for relativePath. If a partial exists and
    /// resumeOffset > 0, append starting at resumeOffset; otherwise start over. Calls progress
    /// with cumulative bytes written. Does NOT rename to the final path.
    func upload(_ localURL: URL, to relativePath: String, resumeOffset: Int64,
                progress: @escaping @Sendable (Int64) -> Void) async throws
    /// Stream backend file relativePath into localTempURL (partial local file). Resume at resumeOffset
    /// (append) when > 0, else overwrite. Calls progress with cumulative bytes written.
    /// Does NOT move the temp file into the source folder.
    func download(_ relativePath: String, to localTempURL: URL, resumeOffset: Int64,
                  progress: @escaping @Sendable (Int64) -> Void) async throws
    /// SHA-256 hex of the backend PARTIAL file for relativePath. Throws if the partial does not exist.
    func sha256(partialFor relativePath: String) async throws -> String
    /// SHA-256 hex of the final backend file at relativePath. Throws if it does not exist.
    func sha256(of relativePath: String) async throws -> String
    /// fsync/close and atomically rename the partial file over the final relativePath.
    func commitPartial(_ relativePath: String) async throws
    func moveItem(from: String, to: String) async throws
    func removeItem(_ relativePath: String) async throws
    func createDirectory(_ relativePath: String) async throws
    func removeDirectory(_ relativePath: String) async throws
}

public extension SyncBackend {
    func listTree() async throws -> [FileEntry] { try await listTree(excluding: []) }
}
