import Foundation
import Testing
@testable import SyncFoldrCore

/// Per-test scratch directory helper. Always clean up with `defer { try? FileManager.default.removeItem(at: dir) }`.
enum TestUtils {
    static func makeTempDir(_ name: String = "syncfoldr-test") -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func write(_ string: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(string.utf8).write(to: url)
    }

    static func writeData(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    static func read(_ url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func setModified(_ date: Date, on url: URL) {
        try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }

    static func entry(_ path: String, size: Int64 = 0,
                      modified: Date = Date(timeIntervalSince1970: 1_700_000_000)) -> FileEntry {
        FileEntry(relativePath: path, isDirectory: false, isSymlink: false, size: size, modified: modified)
    }

    static func manifestEntry(_ path: String, size: Int64 = 0,
                              modified: Date = Date(timeIntervalSince1970: 1_700_000_000),
                              sha: String = "") -> ManifestEntry {
        ManifestEntry(relativePath: path, size: size, modified: modified, sha256: sha)
    }

    static func hdiutil(_ args: [String]) async throws -> Int32 {
        try await ProcessRunner.run(executable: "/usr/bin/hdiutil", arguments: args, timeout: 60).status
    }

    /// Recursively lists all URLs under `root`.
    static func allFiles(under root: URL) -> [URL] {
        var result: [URL] = []
        if let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) {
            while let item = enumerator.nextObject() as? URL {
                result.append(item)
            }
        }
        return result
    }
}

/// Main-actor fixture: an isolated store + coordinator rooted in a temp directory.
@MainActor
struct CoordinatorFixture {
    let root: URL
    let sourceDir: URL
    let destDir: URL
    let storeDir: URL
    let store: JobStore
    let coordinator: SyncCoordinator

    init(name: String = "coordinator") {
        root = TestUtils.makeTempDir(name)
        sourceDir = root.appendingPathComponent("source", isDirectory: true)
        destDir = root.appendingPathComponent("dest", isDirectory: true)
        storeDir = root.appendingPathComponent("store", isDirectory: true)
        try? FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        store = JobStore(baseDirectory: storeDir)
        coordinator = SyncCoordinator(store: store)
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: root)
    }

    func makeJob(name: String = "Test Job",
                 options: JobOptions = JobOptions(),
                 source: URL? = nil,
                 dest: URL? = nil) throws -> SyncJob {
        let job = SyncJob(name: name,
                          sourcePath: (source ?? sourceDir).path,
                          destination: Destination(kind: .local, localPath: (dest ?? destDir).path),
                          options: options)
        try store.upsert(job)
        return job
    }

    func src(_ rel: String) -> URL { sourceDir.appendingPathComponent(rel) }
    func dst(_ rel: String) -> URL { destDir.appendingPathComponent(rel) }

    /// Runs a job and asserts it completed.
    func runAndWait(_ job: SyncJob, dryRun: Bool = false) async {
        await coordinator.run(job: job, dryRun: dryRun)
        let progress = coordinator.progressByJob[job.id]
        #expect(progress?.phase == .completed, "Job did not complete: \(String(describing: progress))")
    }
}
