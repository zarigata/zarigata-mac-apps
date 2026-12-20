import Foundation
import Combine

/// Persistent job/manifest store rooted at `~/Library/Application Support/SyncFoldr` by default.
/// Layout: `jobs.json`, `manifests/<jobID>.json`, `mounts/`, `trash/`.
@MainActor
public final class JobStore: ObservableObject {
    public static let shared: JobStore = MainActor.assumeIsolated { JobStore() }

    @Published public var jobs: [SyncJob] = []
    public let baseDirectory: URL

    private let fileManager = FileManager.default

    public init(baseDirectory: URL? = nil) {
        let base = baseDirectory ?? AppPaths.defaultBaseDirectory
        self.baseDirectory = base.standardizedFileURL
        ensureDirectories()
        self.jobs = loadJobs()
    }

    // MARK: - Directories

    private func ensureDirectories() {
        try? fileManager.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: AppPaths.manifestsDirectory(in: baseDirectory), withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: AppPaths.mountsDirectory(in: baseDirectory), withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: AppPaths.trashDirectory(in: baseDirectory), withIntermediateDirectories: true)
    }

    // MARK: - Jobs

    @discardableResult
    public func upsert(_ job: SyncJob) throws -> Int {
        if let index = jobs.firstIndex(where: { $0.id == job.id }) {
            jobs[index] = job
        } else {
            jobs.append(job)
        }
        try save()
        return jobs.firstIndex(where: { $0.id == job.id }) ?? 0
    }

    public func remove(id: UUID) throws {
        jobs.removeAll { $0.id == id }
        try save()
        // Remove the job's manifest and local trash artifacts as cleanup.
        try? fileManager.removeItem(at: AppPaths.manifestFile(for: id, in: baseDirectory))
        let trashDir = AppPaths.trashDirectory(in: baseDirectory).appendingPathComponent(id.uuidString, isDirectory: true)
        try? fileManager.removeItem(at: trashDir)
    }

    public func save() throws {
        try fileManager.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(jobs)
        try data.write(to: AppPaths.jobsFile(in: baseDirectory), options: .atomic)
    }

    private func loadJobs() -> [SyncJob] {
        let url = AppPaths.jobsFile(in: baseDirectory)
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let decoded = try? decoder.decode([SyncJob].self, from: data) {
            return decoded
        }
        // Fall back to the default date strategy in case the file was written by another tool.
        if let decoded = try? JSONDecoder().decode([SyncJob].self, from: data) {
            return decoded
        }
        return []
    }

    // MARK: - Manifests

    public func loadManifest(for jobID: UUID) -> SyncManifest {
        let url = AppPaths.manifestFile(for: jobID, in: baseDirectory)
        guard let data = try? Data(contentsOf: url), !data.isEmpty else {
            return SyncManifest(jobID: jobID)
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let manifest = try? decoder.decode(SyncManifest.self, from: data) {
            return manifest
        }
        if let manifest = try? JSONDecoder().decode(SyncManifest.self, from: data) {
            return manifest
        }
        return SyncManifest(jobID: jobID)
    }

    public func saveManifest(_ manifest: SyncManifest, for jobID: UUID) throws {
        let dir = AppPaths.manifestsDirectory(in: baseDirectory)
        try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(manifest)
        try data.write(to: AppPaths.manifestFile(for: jobID, in: baseDirectory), options: .atomic)
    }
}
