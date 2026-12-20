import Foundation

public enum ConflictSide: String, Codable, Sendable {
    case source, destination
}

/// Pure decision for how a conflict is resolved.
public struct ConflictDecision: Codable, Hashable, Sendable {
    /// Side whose version becomes the main file at relativePath (on both sides).
    public let mainSide: ConflictSide
    /// Relative path of the sibling conflict copy (if any), saved on both sides.
    public let conflictCopyRelativePath: String?
    /// The side whose version is saved as the conflict copy (if any).
    public let copySide: ConflictSide?
    public let resolutionLabel: String

    public init(mainSide: ConflictSide, conflictCopyRelativePath: String?, copySide: ConflictSide?, resolutionLabel: String) {
        self.mainSide = mainSide
        self.conflictCopyRelativePath = conflictCopyRelativePath
        self.copySide = copySide
        self.resolutionLabel = resolutionLabel
    }
}

public enum ConflictResolver {
    public static let keptBothLabel = "Kept both"
    public static let tookSourceLabel = "Took this Mac's version"
    public static let tookDestinationLabel = "Took destination's version"
    public static let newestWinsLabel = "Newer version wins"

    /// Sibling conflict-copy relative path:
    /// `<stem> (conflict YYYY-MM-DD HH-mm-ss).<ext>` (no trailing dot when there is no extension).
    /// Keeps the original parent directory. If `existingPaths` already contains the name, appends
    /// ` 2`, ` 3`, … before the extension.
    public static func conflictCopyPath(for relativePath: String,
                                        date: Date = Date(),
                                        timeZone: TimeZone = .current,
                                        existingPaths: Set<String> = []) -> String {
        let ns = relativePath as NSString
        let directory = ns.deletingLastPathComponent
        let fileName = ns.lastPathComponent
        let ext = (fileName as NSString).pathExtension
        let stem = (fileName as NSString).deletingPathExtension
        let stamp = Trash.timestampString(date, timeZone: timeZone)

        func compose(_ baseStem: String) -> String {
            let name: String
            if ext.isEmpty {
                name = "\(baseStem) (conflict \(stamp))"
            } else {
                name = "\(baseStem) (conflict \(stamp)).\(ext)"
            }
            return directory.isEmpty || directory == "." ? name : (directory as NSString).appendingPathComponent(name)
        }

        var candidate = compose(stem)
        var counter = 2
        while existingPaths.contains(candidate) && counter < 1000 {
            candidate = compose("\(stem) \(counter)")
            counter += 1
        }
        return candidate
    }

    /// Applies a `ConflictPolicy` to decide which version wins and whether a copy is kept.
    public static func decide(policy: ConflictPolicy,
                              relativePath: String,
                              sourceModified: Date,
                              destinationModified: Date,
                              date: Date = Date(),
                              timeZone: TimeZone = .current,
                              existingPaths: Set<String> = []) -> ConflictDecision {
        switch policy {
        case .keepBoth:
            let copy = conflictCopyPath(for: relativePath, date: date, timeZone: timeZone, existingPaths: existingPaths)
            return ConflictDecision(mainSide: .source, conflictCopyRelativePath: copy,
                                    copySide: .destination, resolutionLabel: keptBothLabel)

        case .preferSource:
            return ConflictDecision(mainSide: .source, conflictCopyRelativePath: nil, copySide: nil,
                                    resolutionLabel: tookSourceLabel)

        case .preferDestination:
            return ConflictDecision(mainSide: .destination, conflictCopyRelativePath: nil, copySide: nil,
                                    resolutionLabel: tookDestinationLabel)

        case .newestWins:
            let sourceIsNewer = sourceModified >= destinationModified
            let main: ConflictSide = sourceIsNewer ? .source : .destination
            let copySide: ConflictSide = sourceIsNewer ? .destination : .source
            let copy = conflictCopyPath(for: relativePath, date: date, timeZone: timeZone, existingPaths: existingPaths)
            return ConflictDecision(mainSide: main, conflictCopyRelativePath: copy,
                                    copySide: copySide, resolutionLabel: newestWinsLabel)
        }
    }
}
