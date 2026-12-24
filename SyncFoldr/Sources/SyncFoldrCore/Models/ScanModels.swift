import Foundation

// MARK: - File & disk

public struct FileEntry: Codable, Hashable, Sendable {
    public var relativePath: String
    public var isDirectory: Bool
    public var isSymlink: Bool
    public var size: Int64
    public var modified: Date

    public init(relativePath: String, isDirectory: Bool = false, isSymlink: Bool = false,
                size: Int64 = 0, modified: Date = .distantPast) {
        self.relativePath = relativePath
        self.isDirectory = isDirectory
        self.isSymlink = isSymlink
        self.size = size
        self.modified = modified
    }
}

public struct DiskSpace: Codable, Hashable, Sendable {
    public var freeBytes: Int64
    public var totalBytes: Int64

    public init(freeBytes: Int64, totalBytes: Int64) {
        self.freeBytes = freeBytes
        self.totalBytes = totalBytes
    }
}

// MARK: - Plan

public enum SyncActionKind: String, Codable, Sendable {
    // No delete case on purpose: this is a backup, it never removes a file from either side.
    case copyToDestination, copyToSource, conflict
}

public struct SyncAction: Codable, Hashable, Sendable, Identifiable {
    public var id: String { kind.rawValue + ":" + relativePath }
    public var kind: SyncActionKind
    public var relativePath: String
    public var byteSize: Int64
    public var reason: String

    public init(kind: SyncActionKind, relativePath: String, byteSize: Int64 = 0, reason: String = "") {
        self.kind = kind
        self.relativePath = relativePath
        self.byteSize = byteSize
        self.reason = reason
    }
}

public struct SyncPlan: Codable, Sendable, Hashable {
    public var jobID: UUID
    public var actions: [SyncAction]
    public var totalBytes: Int64
    public var warning: String?
    /// Counted once here: views redraw several times a second and a plan can hold 100k+ actions.
    public let counts: [SyncActionKind: Int]

    public init(jobID: UUID, actions: [SyncAction], totalBytes: Int64 = 0, warning: String? = nil) {
        self.jobID = jobID
        self.actions = actions
        self.totalBytes = totalBytes
        self.warning = warning
        self.counts = actions.reduce(into: [:]) { $0[$1.kind, default: 0] += 1 }
    }
}

public struct ConflictInfo: Codable, Hashable, Sendable, Identifiable {
    public var id: String { relativePath }
    public var relativePath: String
    public var sourceModified: Date
    public var destinationModified: Date
    public var sourceSize: Int64
    public var destinationSize: Int64
    public var resolution: String       // "Kept both", "Took this Mac's version", "Took destination's version", "Newer version wins"
    public var savedAs: String?         // conflict-copy relative path, if any

    public init(relativePath: String, sourceModified: Date, destinationModified: Date,
                sourceSize: Int64, destinationSize: Int64, resolution: String, savedAs: String? = nil) {
        self.relativePath = relativePath
        self.sourceModified = sourceModified
        self.destinationModified = destinationModified
        self.sourceSize = sourceSize
        self.destinationSize = destinationSize
        self.resolution = resolution
        self.savedAs = savedAs
    }
}

// MARK: - Progress

public enum SyncPhase: String, Codable, Sendable {
    /// `waiting`: the destination went away; the run reconnects and carries on by itself.
    case idle, scanning, planning, transferring, verifying, waiting, paused, completed, failed
}

public struct TransferProgress: Codable, Hashable, Sendable {
    public var jobID: UUID
    public var phase: SyncPhase
    public var completedFiles: Int
    public var totalFiles: Int
    public var transferredBytes: Int64
    public var totalBytes: Int64
    public var bytesPerSecond: Double
    public var currentFile: String?
    public var message: String?
    public var error: String?
    /// When copying began, for the time estimate.
    public var transferStartedAt: Date?

    /// 0...1. Averages files and bytes: a slow NAS is limited by file count, a big video by bytes.
    public var fraction: Double {
        guard totalFiles > 0 else { return 0 }
        let files = Double(completedFiles) / Double(totalFiles)
        let bytes = totalBytes > 0 ? Double(transferredBytes) / Double(totalBytes) : files
        return min(1, max(0, (files + bytes) / 2))
    }

    /// Seconds left at this run's average pace, by whichever of files or bytes is further behind.
    public func secondsLeft(now: Date = Date()) -> TimeInterval? {
        guard let transferStartedAt, completedFiles > 0 else { return nil }
        let elapsed = now.timeIntervalSince(transferStartedAt)
        guard elapsed > 5 else { return nil }
        let byFiles = elapsed / Double(completedFiles) * Double(max(0, totalFiles - completedFiles))
        let byBytes = transferredBytes > 0
            ? elapsed / Double(transferredBytes) * Double(max(0, totalBytes - transferredBytes)) : 0
        return max(byFiles, byBytes)
    }

    public init(jobID: UUID, phase: SyncPhase = .idle, completedFiles: Int = 0, totalFiles: Int = 0,
                transferredBytes: Int64 = 0, totalBytes: Int64 = 0, bytesPerSecond: Double = 0,
                currentFile: String? = nil, message: String? = nil, error: String? = nil) {
        self.jobID = jobID
        self.phase = phase
        self.completedFiles = completedFiles
        self.totalFiles = totalFiles
        self.transferredBytes = transferredBytes
        self.totalBytes = totalBytes
        self.bytesPerSecond = bytesPerSecond
        self.currentFile = currentFile
        self.message = message
        self.error = error
    }
}

public struct ThroughputSample: Codable, Hashable, Sendable, Identifiable {
    public var id: Date { timestamp }
    public var timestamp: Date
    public var bytesPerSecond: Double

    public init(timestamp: Date = Date(), bytesPerSecond: Double) {
        self.timestamp = timestamp
        self.bytesPerSecond = bytesPerSecond
    }
}

// MARK: - Link profile

public enum LinkClass: String, Codable, Sendable {
    case localSSD, localHDD, smbLAN, sftp, slow, unknown

    public var displayName: String {
        switch self {
        case .localSSD: return "Local SSD"
        case .localHDD: return "Local disk"
        case .smbLAN: return "SMB share"
        case .sftp: return "SFTP"
        case .slow: return "Slow link"
        case .unknown: return "Unknown"
        }
    }
}

public struct LinkProfile: Codable, Hashable, Sendable {
    public var backendKind: DestinationKind
    public var interfaceName: String?
    public var linkSpeedMbps: Double?       // from getifaddrs AF_LINK baudrate if available, else nil
    public var measuredWriteMBps: Double
    public var measuredReadMBps: Double
    public var latencyMs: Double
    public var freeBytes: Int64
    public var totalBytes: Int64
    public var recommendedConcurrency: Int
    public var recommendedChunkBytes: Int
    public var linkClass: LinkClass
    public var capturedAt: Date

    public init(backendKind: DestinationKind, interfaceName: String? = nil, linkSpeedMbps: Double? = nil,
                measuredWriteMBps: Double, measuredReadMBps: Double, latencyMs: Double,
                freeBytes: Int64, totalBytes: Int64, recommendedConcurrency: Int,
                recommendedChunkBytes: Int, linkClass: LinkClass, capturedAt: Date = Date()) {
        self.backendKind = backendKind
        self.interfaceName = interfaceName
        self.linkSpeedMbps = linkSpeedMbps
        self.measuredWriteMBps = measuredWriteMBps
        self.measuredReadMBps = measuredReadMBps
        self.latencyMs = latencyMs
        self.freeBytes = freeBytes
        self.totalBytes = totalBytes
        self.recommendedConcurrency = recommendedConcurrency
        self.recommendedChunkBytes = recommendedChunkBytes
        self.linkClass = linkClass
        self.capturedAt = capturedAt
    }
}

// MARK: - Logs

public enum LogLevel: String, Codable, Sendable {
    case info, warning, error
}

public struct LogEntry: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var date: Date
    public var level: LogLevel
    public var message: String

    public init(date: Date = Date(), level: LogLevel = .info, message: String) {
        self.id = UUID()
        self.date = date
        self.level = level
        self.message = message
    }
}
