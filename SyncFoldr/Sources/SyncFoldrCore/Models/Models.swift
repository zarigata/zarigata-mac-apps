import Foundation

// MARK: - Destination models

public enum DestinationKind: String, Codable, CaseIterable, Sendable {
    case local, smb, sftp
}

public struct SMBConfig: Codable, Hashable, Sendable {
    public var host: String
    public var share: String
    public var username: String
    public var subpath: String          // path inside share, may be ""

    public init(host: String, share: String, username: String, subpath: String = "") {
        self.host = host
        self.share = share
        self.username = username
        self.subpath = subpath
    }
}

public struct SFTPConfig: Codable, Hashable, Sendable {
    public var host: String
    public var port: Int                // default 22
    public var username: String
    public var remotePath: String       // absolute remote path
    public var identityFile: String?    // optional private key path

    public init(host: String, port: Int = 22, username: String, remotePath: String, identityFile: String? = nil) {
        self.host = host
        self.port = port
        self.username = username
        self.remotePath = remotePath
        self.identityFile = identityFile
    }
}

public struct Destination: Codable, Hashable, Sendable {
    public var kind: DestinationKind
    public var localPath: String?       // .local only
    public var smb: SMBConfig?          // .smb only
    public var sftp: SFTPConfig?        // .sftp only

    public init(kind: DestinationKind, localPath: String? = nil, smb: SMBConfig? = nil, sftp: SFTPConfig? = nil) {
        self.kind = kind
        self.localPath = localPath
        self.smb = smb
        self.sftp = sftp
    }
}

public extension Destination {
    var displayPath: String {
        switch kind {
        case .local:
            return localPath ?? ""
        case .smb:
            guard let smb else { return "" }
            let sub = smb.subpath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            var result = "smb://\(smb.host)/\(smb.share)"
            if !sub.isEmpty { result += "/" + sub }
            return result
        case .sftp:
            guard let sftp else { return "" }
            return "\(sftp.username)@\(sftp.host):\(sftp.remotePath)"
        }
    }
}

// MARK: - Conflict policy & job options

public enum ConflictPolicy: String, Codable, CaseIterable, Sendable {
    case keepBoth, preferSource, preferDestination, newestWins

    public var displayName: String {
        switch self {
        case .keepBoth: return "Keep both"
        case .preferSource: return "Prefer this Mac"
        case .preferDestination: return "Prefer destination"
        case .newestWins: return "Newest wins"
        }
    }
}

public struct JobOptions: Codable, Hashable, Sendable {
    public static let systemNoise = [".DS_Store", "._*", ".Trash", ".Spotlight-V100"]
    /// Dependency and build output folders, recreated by their tools. `.git` is not here: it is history.
    public static let rebuildableFolders = ["node_modules", ".venv", "venv", "__pycache__", ".build", ".next", "DerivedData"]

    public var conflictPolicy: ConflictPolicy   // default .newestWins
    /// Also copy edits and new files from the destination to this Mac. nil/false = pure backup.
    /// Optional so jobs.json files written before this option still decode.
    public var pullDestinationEdits: Bool?
    public var excludedPatterns: [String]       // default: system noise + rebuildableFolders
    public var continuous: Bool                 // default false
    public var debounceSeconds: Double          // default 2.0
    public var fallbackScanSeconds: Double      // default 300
    public var verifyChecksums: Bool            // default true
    public var maxConcurrency: Int?             // default nil = automatic

    public init(conflictPolicy: ConflictPolicy = .newestWins,
                pullDestinationEdits: Bool? = nil,
                excludedPatterns: [String] = JobOptions.systemNoise + JobOptions.rebuildableFolders,
                continuous: Bool = false,
                debounceSeconds: Double = 2.0,
                fallbackScanSeconds: Double = 300,
                verifyChecksums: Bool = true,
                maxConcurrency: Int? = nil) {
        self.conflictPolicy = conflictPolicy
        self.pullDestinationEdits = pullDestinationEdits
        self.excludedPatterns = excludedPatterns
        self.continuous = continuous
        self.debounceSeconds = debounceSeconds
        self.fallbackScanSeconds = fallbackScanSeconds
        self.verifyChecksums = verifyChecksums
        self.maxConcurrency = maxConcurrency
    }

    public var missingRebuildableFolders: [String] {
        Self.rebuildableFolders.filter { !excludedPatterns.contains($0) }
    }
}

// MARK: - Job

public struct SyncJob: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var sourcePath: String
    public var destination: Destination
    public var options: JobOptions
    public var createdAt: Date
    public var lastRunAt: Date?
    public var isEnabled: Bool

    public init(id: UUID = UUID(), name: String, sourcePath: String,
                destination: Destination, options: JobOptions = JobOptions(),
                createdAt: Date = Date(), lastRunAt: Date? = nil, isEnabled: Bool = true) {
        self.id = id
        self.name = name
        self.sourcePath = sourcePath
        self.destination = destination
        self.options = options
        self.createdAt = createdAt
        self.lastRunAt = lastRunAt
        self.isEnabled = isEnabled
    }
}

// MARK: - Convenience accessors

public extension SyncJob {
    /// The destination path shown in the UI/logs.
    var destinationDisplayPath: String { destination.displayPath }
}
