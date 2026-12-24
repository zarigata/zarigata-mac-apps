import Foundation

public struct ManifestEntry: Codable, Hashable, Sendable {
    public var relativePath: String
    public var size: Int64
    public var modified: Date
    public var sha256: String

    public init(relativePath: String, size: Int64, modified: Date, sha256: String = "") {
        self.relativePath = relativePath
        self.size = size
        self.modified = modified
        self.sha256 = sha256
    }
}

public struct SyncManifest: Codable, Sendable, Equatable {
    public var jobID: UUID
    public var lastSyncedAt: Date?
    /// Last time the destination was walked end to end. Between walks this record stands in for it.
    public var lastFullScanAt: Date?
    public var source: [String: ManifestEntry]       // keyed by relativePath
    public var destination: [String: ManifestEntry]  // keyed by relativePath

    public init(jobID: UUID, lastSyncedAt: Date? = nil,
                source: [String: ManifestEntry] = [:], destination: [String: ManifestEntry] = [:]) {
        self.jobID = jobID
        self.lastSyncedAt = lastSyncedAt
        self.source = source
        self.destination = destination
    }

    /// True when the manifest has no recorded baseline at all.
    public var isEmpty: Bool { source.isEmpty && destination.isEmpty }
}
