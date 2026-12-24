import Foundation
import Combine

/// Persistent job/manifest store rooted at `~/Library/Application Support/SyncFoldr` by default.
/// Layout: `jobs.json`, `manifests/<jobID>.json` + `.journal`, `mounts/`, `trash/`.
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
        // Only the bookkeeping goes. Old versions of the user's files in trash/ stay.
        try? fileManager.removeItem(at: AppPaths.manifestFile(for: id, in: baseDirectory))
        try? fileManager.removeItem(at: AppPaths.manifestJournal(for: id, in: baseDirectory))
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

    /// The saved manifest plus every copy journaled since. nonisolated: call it off the main
    /// thread, a large tree's manifest takes seconds to parse.
    nonisolated public func loadManifest(for jobID: UUID) -> SyncManifest {
        var manifest = SyncManifest(jobID: jobID)
        if let data = try? Data(contentsOf: AppPaths.manifestFile(for: jobID, in: baseDirectory)), !data.isEmpty {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            if let decoded = (try? decoder.decode(SyncManifest.self, from: data))
                ?? (try? JSONDecoder().decode(SyncManifest.self, from: data)) {
                manifest = decoded
            }
        }
        if let journal = try? Data(contentsOf: AppPaths.manifestJournal(for: jobID, in: baseDirectory)) {
            let decoder = JSONDecoder()
            // A line cut short by a crash fails to decode and is skipped: that file is just checked again.
            for line in journal.split(separator: UInt8(ascii: "\n")) {
                guard let record = try? decoder.decode(ManifestJournal.Record.self, from: line) else { continue }
                manifest.source[record.source.relativePath] = record.source
                manifest.destination[record.source.relativePath] = record.destination
            }
        }
        return manifest
    }

    /// Writes the whole manifest and drops the journal it now contains.
    nonisolated public func saveManifest(_ manifest: SyncManifest, for jobID: UUID) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: AppPaths.manifestsDirectory(in: baseDirectory), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(manifest)
        try data.write(to: AppPaths.manifestFile(for: jobID, in: baseDirectory), options: .atomic)
        try? fm.removeItem(at: AppPaths.manifestJournal(for: jobID, in: baseDirectory))
    }
}

/// Appends one line per copied file, so quitting or crashing mid-run keeps all finished work
/// without rewriting the whole manifest each time.
final class ManifestJournal {
    struct Record: Codable {
        let source: ManifestEntry
        let destination: ManifestEntry
    }

    private let handle: FileHandle?

    init(url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = open(url.path, O_WRONLY | O_CREAT | O_APPEND, 0o644)
        handle = fd >= 0 ? FileHandle(fileDescriptor: fd, closeOnDealloc: true) : nil
        // End a line cut short by a crash, so the next record starts clean.
        try? handle?.write(contentsOf: Data("\n".utf8))
    }

    func append(source: ManifestEntry, destination: ManifestEntry) {
        guard var line = try? JSONEncoder().encode(Record(source: source, destination: destination)) else { return }
        line.append(UInt8(ascii: "\n"))
        try? handle?.write(contentsOf: line)
    }
}
