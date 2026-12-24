import Foundation
import Testing
@testable import SyncFoldrCore

@Suite("Keychain")
struct KeychainTests {
    private let service = "com.syncfoldr.test.\(UUID().uuidString)"

    @Test func roundTrip() throws {
        let account = "account-\(UUID().uuidString)"
        defer { try? Keychain.deletePassword(service: service, account: account) }
        do {
            try Keychain.setPassword("s3cr3t!", service: service, account: account)
        } catch {
            // Skip cleanly when the keychain is unavailable in this environment.
            return
        }
        #expect(try Keychain.password(service: service, account: account) == "s3cr3t!")

        try Keychain.setPassword("new-password", service: service, account: account)
        #expect(try Keychain.password(service: service, account: account) == "new-password")

        try Keychain.deletePassword(service: service, account: account)
        #expect(try Keychain.password(service: service, account: account) == nil)
    }

    @Test func missingAccountReturnsNil() throws {
        let account = "missing-\(UUID().uuidString)"
        do {
            let value = try Keychain.password(service: service, account: account)
            #expect(value == nil)
        } catch {
            return // Keychain unavailable.
        }
        // Deleting a missing item is not an error.
        try Keychain.deletePassword(service: service, account: account)
    }
}

@Suite("JobStore")
@MainActor
struct JobStoreTests {

    @Test func upsertSaveReloadAndRemove() throws {
        let base = TestUtils.makeTempDir("jobstore")
        defer { try? FileManager.default.removeItem(at: base) }

        let store = JobStore(baseDirectory: base)
        #expect(store.jobs.isEmpty)
        #expect(FileManager.default.fileExists(atPath: base.appendingPathComponent("manifests").path))
        #expect(FileManager.default.fileExists(atPath: base.appendingPathComponent("mounts").path))
        #expect(FileManager.default.fileExists(atPath: base.appendingPathComponent("trash").path))

        var job = SyncJob(name: "Docs", sourcePath: "/tmp/src",
                          destination: Destination(kind: .local, localPath: "/tmp/dst"))
        // Not inserted yet: upsert appends.
        try store.upsert(job)
        #expect(store.jobs.count == 1)
        #expect(FileManager.default.fileExists(atPath: base.appendingPathComponent("jobs.json").path))

        job.name = "Docs Renamed"
        job.lastRunAt = Date(timeIntervalSince1970: 1_700_000_000)
        try store.upsert(job)
        #expect(store.jobs.count == 1)
        #expect(store.jobs[0].name == "Docs Renamed")

        // Reload in a fresh store instance.
        let reloaded = JobStore(baseDirectory: base)
        #expect(reloaded.jobs.count == 1)
        #expect(reloaded.jobs[0].id == job.id)
        #expect(reloaded.jobs[0].name == "Docs Renamed")
        #expect(reloaded.jobs[0].lastRunAt == Date(timeIntervalSince1970: 1_700_000_000))

        try reloaded.remove(id: job.id)
        #expect(reloaded.jobs.isEmpty)
        let reloadedAgain = JobStore(baseDirectory: base)
        #expect(reloadedAgain.jobs.isEmpty)
    }

    @Test func manifestRoundTrip() throws {
        let base = TestUtils.makeTempDir("jobstore-manifest")
        defer { try? FileManager.default.removeItem(at: base) }
        let store = JobStore(baseDirectory: base)
        let id = UUID()

        // Missing manifest loads as empty.
        let empty = store.loadManifest(for: id)
        #expect(empty.isEmpty)
        #expect(empty.jobID == id)

        var manifest = SyncManifest(jobID: id)
        manifest.source["a.txt"] = ManifestEntry(relativePath: "a.txt", size: 5,
                                                 modified: Date(timeIntervalSince1970: 1_700_000_000), sha256: "abc")
        manifest.destination["a.txt"] = manifest.source["a.txt"]
        manifest.lastSyncedAt = Date(timeIntervalSince1970: 1_700_000_500)
        try store.saveManifest(manifest, for: id)

        let loaded = store.loadManifest(for: id)
        #expect(loaded.source["a.txt"]?.sha256 == "abc")
        #expect(loaded.destination["a.txt"]?.size == 5)
        #expect(loaded.lastSyncedAt == Date(timeIntervalSince1970: 1_700_000_500))
        #expect(FileManager.default.fileExists(atPath: base.appendingPathComponent("manifests/\(id.uuidString).json").path))
    }

    @Test func journaledCopiesSurviveACrashEvenWithATornLastLine() throws {
        let base = TestUtils.makeTempDir("journal")
        defer { try? FileManager.default.removeItem(at: base) }
        let store = JobStore(baseDirectory: base)
        let id = UUID()
        let url = AppPaths.manifestJournal(for: id, in: base)
        let a = TestUtils.manifestEntry("a.txt", size: 1), b = TestUtils.manifestEntry("b.txt", size: 2)
        ManifestJournal(url: url).append(source: a, destination: a)
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(#"{"source":{"rel"#.utf8))
        try handle.close()
        ManifestJournal(url: url).append(source: b, destination: b)

        let loaded = store.loadManifest(for: id)
        #expect(Set(loaded.source.keys) == ["a.txt", "b.txt"])
        try store.saveManifest(loaded, for: id)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(store.loadManifest(for: id).destination.count == 2)
    }

    @Test func removeDropsTheRecordButKeepsOldVersions() throws {
        let base = TestUtils.makeTempDir("jobstore-remove")
        defer { try? FileManager.default.removeItem(at: base) }
        let store = JobStore(baseDirectory: base)
        let job = SyncJob(name: "J", sourcePath: "/tmp/s",
                          destination: Destination(kind: .local, localPath: "/tmp/d"))
        try store.upsert(job)
        let manifest = SyncManifest(jobID: job.id)
        try store.saveManifest(manifest, for: job.id)
        let trashDir = base.appendingPathComponent("trash/\(job.id.uuidString)")
        try FileManager.default.createDirectory(at: trashDir, withIntermediateDirectories: true)
        #expect(FileManager.default.fileExists(atPath: base.appendingPathComponent("manifests/\(job.id.uuidString).json").path))
        try store.remove(id: job.id)
        #expect(!FileManager.default.fileExists(atPath: base.appendingPathComponent("manifests/\(job.id.uuidString).json").path))
        #expect(FileManager.default.fileExists(atPath: trashDir.path))
    }
}
