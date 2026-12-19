import Foundation

public enum LocalScanner {

    /// Recursive scan of files under root (skips directories, symlinks flagged). Applies exclude patterns.
    public static func scan(root: URL, excludedPatterns: [String]) throws -> [FileEntry] {
        let matcher = ExcludeMatcher(patterns: excludedPatterns)
        return try scanInternal(root: root, matcher: matcher, applyPatterns: true)
    }

    /// Same for a single tree without excludes, used by LocalBackend.
    /// Always-excluded artifacts (partials, AppleDouble files, probe folder) are still skipped.
    public static func scanTree(root: URL) throws -> [FileEntry] {
        try scanInternal(root: root, matcher: ExcludeMatcher(patterns: []), applyPatterns: false)
    }

    private static func scanInternal(root: URL, matcher: ExcludeMatcher, applyPatterns: Bool) throws -> [FileEntry] {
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

        var results: [FileEntry] = []
        var stack: [(url: URL, relative: String)] = [(rootURL, "")]
        while let current = stack.popLast() {
            let names: [String]
            do {
                names = try fm.contentsOfDirectory(atPath: current.url.path)
            } catch {
                if current.relative.isEmpty { throw error }
                continue
            }
            for name in names {
                if name.isEmpty { continue }
                if name.hasPrefix("._") { continue }
                if name == ".syncfoldr-probe" || name == Trash.destinationFolderName { continue }
                let relative = current.relative.isEmpty ? name : current.relative + "/" + name
                if name.hasSuffix(".syncfoldr-part") || relative.hasSuffix(".syncfoldr-part") { continue }
                if applyPatterns {
                    if matcher.isExcludedComponent(name) { continue }
                } else if matcher.isExcluded(relativePath: relative) {
                    continue
                }
                let childURL = current.url.appendingPathComponent(name)
                guard let info = FSUtility.lstatInfo(atPath: childURL.path) else { continue }
                if info.isSymlink {
                    // Flag symlinks; do not descend into them.
                    results.append(FileEntry(relativePath: relative, isDirectory: false, isSymlink: true,
                                             size: info.size, modified: info.modified))
                    continue
                }
                if info.isDirectory {
                    stack.append((childURL, relative))
                    continue
                }
                // Regular file (or other non-directory entry).
                results.append(FileEntry(relativePath: relative, isDirectory: false, isSymlink: false,
                                         size: info.size, modified: info.modified))
            }
        }
        results.sort { $0.relativePath < $1.relativePath }
        return results
    }
}
