import Foundation

/// Pure two-way diff planner. Base = manifest from the last successful sync.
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

        for path in allPaths {
            let src = sourceMap[path]
            let dst = destMap[path]
            let baseSource = manifest.source[path]
            let baseDest = manifest.destination[path]

            switch (src, dst) {
            case let (src?, nil):
                // In source only.
                let base = baseSource ?? baseDest
                if let base, !isChanged(src, from: base, currentHash: sourceHashes[path], timeTolerance: timeTolerance) {
                    // Source unchanged since last sync, destination missing: deletion on the other side.
                    actions.append(SyncAction(kind: .deleteOnSource, relativePath: path, byteSize: 0,
                                              reason: "Deleted on destination"))
                } else {
                    actions.append(SyncAction(kind: .copyToDestination, relativePath: path, byteSize: src.size,
                                              reason: base == nil ? "New file on this Mac" : "Changed on this Mac"))
                }

            case let (nil, dst?):
                // In destination only.
                let base = baseDest ?? baseSource
                if let base, !isChanged(dst, from: base, currentHash: destinationHashes[path], timeTolerance: timeTolerance) {
                    actions.append(SyncAction(kind: .deleteOnDestination, relativePath: path, byteSize: 0,
                                              reason: "Deleted on this Mac"))
                } else {
                    actions.append(SyncAction(kind: .copyToSource, relativePath: path, byteSize: dst.size,
                                              reason: base == nil ? "New file on destination" : "Changed on destination"))
                }

            case let (src?, dst?):
                // Exists on both sides.
                let inBase = baseSource != nil || baseDest != nil
                if !inBase {
                    if isSame(src, dst, sourceHash: sourceHashes[path], destinationHash: destinationHashes[path],
                              timeTolerance: timeTolerance) {
                        // First run identical files: record baseline, no transfer.
                        continue
                    }
                    actions.append(SyncAction(kind: .conflict, relativePath: path,
                                              byteSize: max(src.size, dst.size),
                                              reason: "Both sides changed before first sync"))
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
                    actions.append(SyncAction(kind: .copyToSource, relativePath: path, byteSize: dst.size,
                                              reason: "Changed on destination"))
                case (false, false):
                    continue
                case (true, true):
                    actions.append(SyncAction(kind: .conflict, relativePath: path,
                                              byteSize: max(src.size, dst.size),
                                              reason: "Changed on both sides"))
                }

            case (nil, nil):
                continue
            }
        }

        let totalBytes = actions.reduce(Int64(0)) { $0 + max(0, $1.byteSize) }
        return SyncPlan(jobID: jobID, actions: actions, totalBytes: totalBytes, warning: nil)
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
