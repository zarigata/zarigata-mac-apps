import Foundation

struct DuplicateNameError: Error {}

public enum LocalScanner {

    /// `scan` off the main thread (nonisolated async), in the caller's task so cancel reaches it.
    /// Also returns the paths that could not be read, so a backup can say what it is missing.
    public static func scanInBackground(root: URL, excludedPatterns: [String],
                                        shouldStop: @Sendable () -> Bool = { false },
                                        progress: (@Sendable (Int) -> Void)? = nil)
        async throws -> (entries: [FileEntry], unreadable: [String]) {
        var unreadable: [String] = []
        let entries = try scan(root: root, excludedPatterns: excludedPatterns,
                               shouldStop: { Task.isCancelled || shouldStop() }, progress: progress,
                               onUnreadable: { path, _ in unreadable.append(path) })
        return (entries, unreadable)
    }

    /// Recursive scan of files under root (skips directories, symlinks flagged). Applies exclude patterns.
    /// Checks `shouldStop` and reports the running entry count once per directory, so a slow
    /// network tree can be cancelled and shows progress instead of looking frozen.
    /// `onUnreadable` may throw to abort; by default unreadable entries are skipped.
    public static func scan(root: URL, excludedPatterns: [String],
                            shouldStop: () -> Bool = { Task.isCancelled },
                            progress: ((Int) -> Void)? = nil,
                            onUnreadable: (String, Error) throws -> Void = { _, _ in }) throws -> [FileEntry] {
        let matcher = ExcludeMatcher(patterns: excludedPatterns)
        return try scanInternal(root: root, matcher: matcher, applyPatterns: true,
                                shouldStop: shouldStop, progress: progress, onUnreadable: onUnreadable)
    }

    /// Same for a single tree without excludes, used by LocalBackend.
    /// Always-excluded artifacts (partials, AppleDouble files, probe folder) are still skipped.
    public static func scanTree(root: URL) throws -> [FileEntry] {
        try scanInternal(root: root, matcher: ExcludeMatcher(patterns: []), applyPatterns: false,
                         shouldStop: { Task.isCancelled }, progress: nil, onUnreadable: { _, _ in })
    }

    private static func scanInternal(root: URL, matcher: ExcludeMatcher, applyPatterns: Bool,
                                     shouldStop: () -> Bool, progress: ((Int) -> Void)?,
                                     onUnreadable: (String, Error) throws -> Void) throws -> [FileEntry] {
        let fm = FileManager.default
        let rootURL = root.standardizedFileURL
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: rootURL.path, isDirectory: &isDir) else {
            // A not-yet-created tree is simply empty (destination roots may be created lazily).
            return []
        }
        guard isDir.boolValue else {
            throw POSIXError(.ENOTDIR)
        }

        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        var results: [FileEntry] = []
        var stack: [(url: URL, relative: String)] = [(rootURL, "")]
        var seen = 0
        while let current = stack.popLast() {
            if shouldStop() { throw SyncCancelledError() }
            // Attributes come with the listing: one lstat per file took most of a large scan.
            let children: [URL]
            do {
                children = try fm.contentsOfDirectory(at: current.url, includingPropertiesForKeys: Array(keys))
            } catch {
                if current.relative.isEmpty { throw error }
                try onUnreadable(current.relative, error)
                continue
            }
            seen += children.count
            progress?(seen)
            for childURL in children {
                let name = childURL.lastPathComponent
                if name.isEmpty { continue }
                if name.hasPrefix("._") { continue }
                if name == ".syncfoldr-probe" || Trash.isOwnFolder(name) { continue }
                let relative = current.relative.isEmpty ? name : current.relative + "/" + name
                if name.hasSuffix(".syncfoldr-part") || relative.hasSuffix(".syncfoldr-part") { continue }
                if applyPatterns {
                    if matcher.isExcludedComponent(name) { continue }
                } else if matcher.isExcluded(relativePath: relative) {
                    continue
                }
                let info: URLResourceValues
                do {
                    info = try childURL.resourceValues(forKeys: keys)
                } catch {
                    if !FSUtility.isMissing(atPath: childURL.path) { try onUnreadable(relative, error) }
                    continue
                }
                // Flag symlinks; do not descend into them.
                let isSymlink = info.isSymbolicLink == true
                if info.isDirectory == true && !isSymlink {
                    stack.append((childURL, relative))
                    continue
                }
                results.append(FileEntry(relativePath: relative, isDirectory: false, isSymlink: isSymlink,
                                         size: Int64(info.fileSize ?? 0),
                                         modified: info.contentModificationDate ?? .distantPast))
            }
        }
        results.sort { $0.relativePath < $1.relativePath }
        // A damaged volume can list a name twice, and two spellings of an accent compare equal.
        // Callers key by path, so keep one and report the other.
        var unique: [FileEntry] = []
        unique.reserveCapacity(results.count)
        for entry in results {
            if entry.relativePath == unique.last?.relativePath {
                try onUnreadable(entry.relativePath, DuplicateNameError())
            } else {
                unique.append(entry)
            }
        }
        return unique
    }
}
