import Foundation
import CryptoKit

// MARK: - App paths

public enum AppPaths {
    /// `~/Library/Application Support/SyncFoldr`
    public static var defaultBaseDirectory: URL {
        let fm = FileManager.default
        if let url = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            return url.appendingPathComponent("SyncFoldr", isDirectory: true)
        }
        return URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Application Support/SyncFoldr", isDirectory: true)
    }

    public static func jobsFile(in base: URL = defaultBaseDirectory) -> URL {
        base.appendingPathComponent("jobs.json")
    }

    public static func manifestsDirectory(in base: URL = defaultBaseDirectory) -> URL {
        base.appendingPathComponent("manifests", isDirectory: true)
    }

    public static func manifestFile(for jobID: UUID, in base: URL = defaultBaseDirectory) -> URL {
        manifestsDirectory(in: base).appendingPathComponent("\(jobID.uuidString).json")
    }

    static func manifestJournal(for jobID: UUID, in base: URL = defaultBaseDirectory) -> URL {
        manifestsDirectory(in: base).appendingPathComponent("\(jobID.uuidString).journal")
    }

    public static func mountsDirectory(in base: URL = defaultBaseDirectory) -> URL {
        base.appendingPathComponent("mounts", isDirectory: true)
    }

    public static func trashDirectory(in base: URL = defaultBaseDirectory) -> URL {
        base.appendingPathComponent("trash", isDirectory: true)
    }

    /// Deterministic private mount point for an SMB configuration: `mounts/<sha256-prefix>`.
    public static func mountPoint(for config: SMBConfig, in base: URL = defaultBaseDirectory) -> URL {
        let key = "\(Keychain.smbAccount(config))|\(config.subpath)"
        let digest = FileHasher.sha256Hex(ofString: key)
        let prefix = String(digest.prefix(16))
        return mountsDirectory(in: base).appendingPathComponent(prefix, isDirectory: true)
    }
}

// MARK: - Hashing

public enum FileHasher {
    public static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public static func sha256Hex(ofString string: String) -> String {
        sha256Hex(Data(string.utf8))
    }

    /// Streaming SHA-256 of a file on disk, returned as lowercase hex.
    public static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        let chunkSize = 1024 * 1024
        while true {
            let data = try handle.read(upToCount: chunkSize) ?? Data()
            if data.isEmpty { break }
            hasher.update(data: data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Hex prefix used to name partial files.
    public static func partialStem(for relativePath: String, length: Int = 16) -> String {
        let digest = sha256Hex(ofString: relativePath)
        return String(digest.prefix(length))
    }

    /// POSIX partial path for a relative path: `dir/.<hash>.syncfoldr-part`.
    public static func partialRelativePath(for relativePath: String, length: Int = 16) -> String {
        let stem = ".\(partialStem(for: relativePath, length: length)).syncfoldr-part"
        let ns = relativePath as NSString
        let directory = ns.deletingLastPathComponent
        if directory.isEmpty || directory == "." {
            return stem
        }
        return (directory as NSString).appendingPathComponent(stem)
    }
}

// MARK: - Exclusions

public struct ExcludeMatcher: Sendable, Equatable {
    public let patterns: [String]

    public init(patterns: [String]) {
        self.patterns = patterns.filter { !$0.isEmpty }
    }

    /// Folders macOS keeps on every volume. `.fseventsd` changes all the time: syncing it would
    /// copy noise and, with a watcher, trigger syncs forever.
    static let volumeSystemFolders: Set<Substring> = [
        ".fseventsd", ".Spotlight-V100", ".Trashes", ".TemporaryItems", ".DocumentRevisions-V100"
    ]

    /// Always-excluded artifacts: partial files, AppleDouble files, profiler probes, volume system folders.
    public static func isAlwaysExcluded(relativePath: String) -> Bool {
        if relativePath.hasSuffix(".syncfoldr-part") { return true }
        for component in relativePath.split(separator: "/") {
            if component.hasPrefix("._") { return true }
            if component == ".syncfoldr-probe" { return true }
            if Trash.isOwnFolder(component) { return true }
            if volumeSystemFolders.contains(component) { return true }
        }
        return false
    }

    public func isExcluded(relativePath: String) -> Bool {
        if Self.isAlwaysExcluded(relativePath: relativePath) { return true }
        if patterns.isEmpty { return false }
        let components = relativePath.split(separator: "/").map(String.init)
        for pattern in patterns {
            if pattern.contains("/") {
                if fnmatch(pattern, relativePath, 0) == 0 { return true }
                if pattern.hasPrefix("/") && fnmatch(pattern, String(relativePath.drop(while: { $0 == "/" })), 0) == 0 {
                    return true
                }
            } else {
                for component in components where fnmatch(pattern, component, 0) == 0 {
                    return true
                }
            }
        }
        return false
    }

    public func isExcludedComponent(_ name: String) -> Bool {
        if name.hasPrefix("._") || name == ".syncfoldr-probe" || Trash.isOwnFolder(name) { return true }
        if Self.volumeSystemFolders.contains(Substring(name)) { return true }
        if name.hasSuffix(".syncfoldr-part") { return true }
        for pattern in patterns where !pattern.contains("/") {
            if fnmatch(pattern, name, 0) == 0 { return true }
        }
        return false
    }
}

// MARK: - File system helpers

enum FSUtility {
    static func lstatInfo(atPath path: String) -> (isDirectory: Bool, isSymlink: Bool, isRegular: Bool, size: Int64, modified: Date)? {
        var st = stat()
        let result = path.withCString { lstat($0, &st) }
        guard result == 0 else { return nil }
        let mode = st.st_mode & S_IFMT
        let isSymlink = mode == S_IFLNK
        let isDirectory = mode == S_IFDIR
        let isRegular = mode == S_IFREG
        let seconds = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1_000_000_000.0
        return (isDirectory, isSymlink, isRegular, Int64(st.st_size), Date(timeIntervalSince1970: seconds))
    }

    static func regularFileSize(atPath path: String) -> Int64? {
        guard let info = lstatInfo(atPath: path), !info.isDirectory else { return nil }
        return info.size
    }

    /// Definitely gone, as opposed to unreadable right now.
    static func isMissing(atPath path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) != 0 && errno == ENOENT
    }

    static func fileExists(atPath path: String) -> Bool {
        FileManager.default.fileExists(atPath: path)
    }

    static func fsyncFile(path: String) throws {
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { close(fd) }
        // Prefer F_FULLFSYNC on macOS; fall back to fsync.
        if fcntl(fd, F_FULLFSYNC) == -1 {
            if fsync(fd) != 0 {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
    }

    static func fsyncDescriptor(_ fd: Int32) throws {
        if fcntl(fd, F_FULLFSYNC) == -1 {
            if fsync(fd) != 0 {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
    }

    /// Atomic rename(2), overwriting the destination file if it exists.
    static func atomicRename(from source: String, to destination: String) throws {
        let result = source.withCString { src in
            destination.withCString { dst in
                Darwin.rename(src, dst)
            }
        }
        if result != 0 {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    static func setModificationDate(_ date: Date, atPath path: String) {
        try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: path)
    }

    static func modificationDate(atPath path: String) -> Date? {
        lstatInfo(atPath: path)?.modified
    }

    static func ensureParentDirectory(forFileAt url: URL) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    static func diskSpace(atPath path: String) -> DiskSpace? {
        var candidate = path
        let fm = FileManager.default
        while !fm.fileExists(atPath: candidate) {
            let parent = (candidate as NSString).deletingLastPathComponent
            if parent == candidate || parent.isEmpty { break }
            candidate = parent
        }
        var stats = statfs()
        let result = candidate.withCString { statfs($0, &stats) }
        guard result == 0 else { return nil }
        let blockSize = Int64(stats.f_bsize)
        let free = Int64(stats.f_bavail) * blockSize
        let total = Int64(stats.f_blocks) * blockSize
        return DiskSpace(freeBytes: max(0, free), totalBytes: max(0, total))
    }
}

// MARK: - Shared transfer cancellation

/// Error thrown when a transfer is interrupted by pause or cancel.
public struct SyncCancelledError: Error, LocalizedError, Equatable, Sendable {
    public let reason: String

    public init(reason: String = "Transfer interrupted") {
        self.reason = reason
    }

    public var errorDescription: String? { reason }
}

/// Internal hook implemented by the built-in backends so in-flight chunk loops can stop
/// cooperatively when the coordinator pauses or cancels.
protocol CancellableTransferBackend: AnyObject {
    var cancellationCheck: (@Sendable () -> Bool)? { get set }
    /// Called with the running entry count while listTree walks the destination.
    var scanProgress: (@Sendable (Int) -> Void)? { get set }
    /// Stops listTree. Cancel only: a paused run still finishes its scan.
    var scanShouldStop: (@Sendable () -> Bool)? { get set }
}
