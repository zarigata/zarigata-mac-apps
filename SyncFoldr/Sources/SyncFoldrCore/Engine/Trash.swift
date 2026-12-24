import Foundation

/// Old versions. A file about to be replaced is kept here first, on both sides.
/// shortcut: versions are never pruned, add a retention setting if they fill the destination.
public enum Trash {
    public static let destinationFolderName = "_SyncFoldr Versions"
    /// Written by releases that propagated deletions; still kept out of scans.
    static let legacyDestinationFolderName = "_SyncFoldr Trash"

    static func isOwnFolder<S: StringProtocol>(_ name: S) -> Bool {
        name == destinationFolderName || name == legacyDestinationFolderName
    }

    /// Timestamp used in trash/conflict folder names: `YYYY-MM-DD HH-mm-ss`.
    public static func timestampString(_ date: Date = Date(), timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH-mm-ss"
        return formatter.string(from: date)
    }

    public static func sanitizeJobName(_ name: String) -> String {
        var result = ""
        for ch in name {
            if ch == "/" || ch == ":" || ch == "\0" || ch == "\n" {
                result.append("-")
            } else {
                result.append(ch)
            }
        }
        result = result.trimmingCharacters(in: .whitespacesAndNewlines)
        if result.isEmpty || result == "." || result == ".." { return "Sync" }
        return result
    }

    /// Destination-side old-version path:
    /// `_SyncFoldr Versions/<job name>/<YYYY-MM-DD HH-mm-ss>/<relPath>`
    public static func destinationTrashRelativePath(jobName: String, timestamp: String, relativePath: String) -> String {
        let job = sanitizeJobName(jobName)
        return "\(destinationFolderName)/\(job)/\(timestamp)/\(relativePath)"
    }

    /// Source-side trash URL:
    /// `~/Library/Application Support/SyncFoldr/trash/<jobID>/<timestamp>/<relPath>`
    public static func sourceTrashURL(baseDirectory: URL = AppPaths.defaultBaseDirectory,
                                      jobID: UUID,
                                      timestamp: String,
                                      relativePath: String) -> URL {
        baseDirectory
            .appendingPathComponent("trash", isDirectory: true)
            .appendingPathComponent(jobID.uuidString, isDirectory: true)
            .appendingPathComponent(timestamp, isDirectory: true)
            .appendingPathComponent(relativePath)
    }

    /// Copies a local file into the app's version store before it is replaced. The original stays
    /// in place, so a crash in between loses nothing. Returns the copy's URL.
    @discardableResult
    public static func keepLocalVersion(of sourceURL: URL,
                                        baseDirectory: URL = AppPaths.defaultBaseDirectory,
                                        jobID: UUID,
                                        timestamp: String,
                                        relativePath: String) throws -> URL {
        guard PathValidator.isSafeRelativePath(relativePath) else {
            throw PathValidationError.invalidRelativePath(relativePath)
        }
        var destination = sourceTrashURL(baseDirectory: baseDirectory, jobID: jobID,
                                         timestamp: timestamp, relativePath: relativePath)
        let fm = FileManager.default
        var suffix = 2
        while fm.fileExists(atPath: destination.path) {
            let ext = destination.pathExtension
            let stem = destination.deletingPathExtension().lastPathComponent
            let parent = destination.deletingLastPathComponent()
            let newName = ext.isEmpty ? "\(stem) \(suffix)" : "\(stem) \(suffix).\(ext)"
            destination = parent.appendingPathComponent(newName)
            suffix += 1
            if suffix > 1000 { break }
        }
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: sourceURL, to: destination)
        return destination
    }
}
