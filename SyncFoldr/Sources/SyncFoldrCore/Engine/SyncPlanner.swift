import Foundation

/// Pure backup planner. Base = manifest of what was already copied.
/// It never plans a deletion: a file missing on one side is copied there or left alone.
/// Without `pullDestinationEdits` it only ever plans copies to the destination.
/// Comparison uses size + modified date with a 1s tolerance; when precomputed SHA-256
/// hashes are supplied and equal, a size/mtime difference is treated as unchanged.
public enum SyncPlanner {
    public static let defaultTimeTolerance: TimeInterval = 1.0

    public static func plan(jobID: UUID,
                            source: [FileEntry],
                            destination: [FileEntry],
                            manifest: SyncManifest,
                            options: JobOptions,
                            sourceHashes: [String: String] = [:],
                            destinationHashes: [String: String] = [:],
                            sourcePath: String? = nil,
                            destinationPath: String? = nil,
                            timeTolerance: TimeInterval = defaultTimeTolerance) -> SyncPlan {
        if let sourcePath, let destinationPath {
            let s = standardizedPath(sourcePath)
            let d = standardizedPath(destinationPath)
            if s == d {
                return SyncPlan(jobID: jobID, actions: [], totalBytes: 0,
                                warning: "Source and destination are the same folder; nothing to sync.")
            }
        }

        let matcher = ExcludeMatcher(patterns: options.excludedPatterns)
        var sourceMap: [String: FileEntry] = [:]
        for entry in source where !entry.isDirectory && !entry.isSymlink {
            if matcher.isExcluded(relativePath: entry.relativePath) { continue }
            sourceMap[entry.relativePath] = entry
        }
        var destMap: [String: FileEntry] = [:]
        for entry in destination where !entry.isDirectory && !entry.isSymlink {
            if matcher.isExcluded(relativePath: entry.relativePath) { continue }
            destMap[entry.relativePath] = entry
        }

        let allPaths = Set(sourceMap.keys).union(destMap.keys).sorted()
        var actions: [SyncAction] = []
        let pull = options.pullDestinationEdits ?? false

        for path in allPaths {
            let src = sourceMap[path]
            let dst = destMap[path]
            let baseSource = manifest.source[path]
            let baseDest = manifest.destination[path]

            switch (src, dst) {
            case let (src?, nil):
                // In source only: new, or gone from the destination. Either way it needs a copy there.
                actions.append(SyncAction(kind: .copyToDestination, relativePath: path, byteSize: src.size,
                                          reason: baseSource == nil && baseDest == nil
                                              ? "New file on this Mac" : "Missing on destination"))

            case let (nil, dst?):
                // In destination only: deleted on this Mac (the backup keeps it), or made over there.
                guard pull else { continue }
                let base = baseDest ?? baseSource
                if let base, !isChanged(dst, from: base, currentHash: destinationHashes[path], timeTolerance: timeTolerance) {
                    continue
                }
                actions.append(SyncAction(kind: .copyToSource, relativePath: path, byteSize: dst.size,
                                          reason: base == nil ? "New file on destination" : "Changed on destination"))

            case let (src?, dst?):
                // Exists on both sides.
                let inBase = baseSource != nil || baseDest != nil
                if !inBase {
                    if isSame(src, dst, sourceHash: sourceHashes[path], destinationHash: destinationHashes[path],
                              timeTolerance: timeTolerance) {
                        // First run identical files: record baseline, no transfer.
                        continue
                    }
                    actions.append(differing(path, src, dst, pull, "Both sides changed before first sync"))
                    continue
                }

                let sourceChanged: Bool
                if let baseSource {
                    sourceChanged = isChanged(src, from: baseSource, currentHash: sourceHashes[path],
                                              timeTolerance: timeTolerance)
                } else {
                    sourceChanged = true
                }
                let destChanged: Bool
                if let baseDest {
                    destChanged = isChanged(dst, from: baseDest, currentHash: destinationHashes[path],
                                            timeTolerance: timeTolerance)
                } else {
                    destChanged = true
                }

                switch (sourceChanged, destChanged) {
                case (true, false):
                    actions.append(SyncAction(kind: .copyToDestination, relativePath: path, byteSize: src.size,
                                              reason: "Changed on this Mac"))
                case (false, true):
                    guard pull else { continue }  // an edit made on the backup stays there
                    actions.append(SyncAction(kind: .copyToSource, relativePath: path, byteSize: dst.size,
                                              reason: "Changed on destination"))
                case (false, false):
                    continue
                case (true, true):
                    actions.append(differing(path, src, dst, pull, "Changed on both sides"))
                }

            case (nil, nil):
                continue
            }
        }

        let totalBytes = actions.reduce(Int64(0)) { $0 + max(0, $1.byteSize) }
        return SyncPlan(jobID: jobID, actions: actions, totalBytes: totalBytes, warning: nil)
    }

    /// Two-way: a conflict to resolve. Backup: this Mac's version goes up, the other is kept as an old version.
    private static func differing(_ path: String, _ src: FileEntry, _ dst: FileEntry, _ pull: Bool,
                                  _ reason: String) -> SyncAction {
        pull ? SyncAction(kind: .conflict, relativePath: path, byteSize: max(src.size, dst.size), reason: reason)
             : SyncAction(kind: .copyToDestination, relativePath: path, byteSize: src.size,
                          reason: "Differs on destination, old version kept")
    }

    // MARK: - Comparison helpers

    /// True when `entry` differs from the base manifest entry in size or mtime (beyond tolerance),
    /// unless the current hash matches the recorded base hash.
    public static func isChanged(_ entry: FileEntry,
                                 from base: ManifestEntry,
                                 currentHash: String? = nil,
                                 timeTolerance: TimeInterval = defaultTimeTolerance) -> Bool {
        if entry.size == base.size {
            if abs(entry.modified.timeIntervalSince(base.modified)) <= timeTolerance {
                return false
            }
            if let currentHash, !currentHash.isEmpty, !base.sha256.isEmpty, currentHash == base.sha256 {
                return false
            }
            return true
        }
        return true
    }

    /// True when both files are considered identical (size + mtime within tolerance, or equal hashes).
    public static func isSame(_ a: FileEntry,
                              _ b: FileEntry,
                              sourceHash: String? = nil,
                              destinationHash: String? = nil,
                              timeTolerance: TimeInterval = defaultTimeTolerance) -> Bool {
        guard a.size == b.size else { return false }
        if abs(a.modified.timeIntervalSince(b.modified)) <= timeTolerance { return true }
        if let sourceHash, let destinationHash, !sourceHash.isEmpty, !destinationHash.isEmpty,
           sourceHash == destinationHash {
            return true
        }
        return false
    }

    private static func standardizedPath(_ path: String) -> String {
        let expanded = (path as NSString).expandingTildeInPath
        var standardized = URL(fileURLWithPath: expanded).standardizedFileURL.path
        while standardized.count > 1 && standardized.hasSuffix("/") { standardized.removeLast() }
        return standardized
    }
}
