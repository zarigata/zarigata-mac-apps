import Foundation
import Testing
@testable import SyncFoldrCore

@Suite("Models")
struct ModelTests {

    @Test func destinationDisplayPath() {
        let local = Destination(kind: .local, localPath: "/Users/me/Documents")
        #expect(local.displayPath == "/Users/me/Documents")

        let smb = Destination(kind: .smb, smb: SMBConfig(host: "nas.local", share: "Backup", username: "alice"))
        #expect(smb.displayPath == "smb://nas.local/Backup")

        let smbSub = Destination(kind: .smb, smb: SMBConfig(host: "nas.local", share: "Backup", username: "alice", subpath: "projects/sync"))
        #expect(smbSub.displayPath == "smb://nas.local/Backup/projects/sync")

        let smbSlash = Destination(kind: .smb, smb: SMBConfig(host: "nas", share: "Share", username: "u", subpath: "/sub/"))
        #expect(smbSlash.displayPath == "smb://nas/Share/sub")

        let sftp = Destination(kind: .sftp, sftp: SFTPConfig(host: "server.example", username: "bob", remotePath: "/srv/backup"))
        #expect(sftp.displayPath == "bob@server.example:/srv/backup")
    }

    @Test func conflictPolicyDisplayNames() {
        #expect(ConflictPolicy.keepBoth.displayName == "Keep both")
        #expect(ConflictPolicy.preferSource.displayName == "Prefer this Mac")
        #expect(ConflictPolicy.preferDestination.displayName == "Prefer destination")
        #expect(ConflictPolicy.newestWins.displayName == "Newest wins")
        #expect(ConflictPolicy.allCases.count == 4)
    }

    @Test func linkClassDisplayNames() {
        #expect(LinkClass.localSSD.displayName == "Local SSD")
        #expect(LinkClass.localHDD.displayName == "Local disk")
        #expect(LinkClass.smbLAN.displayName == "SMB share")
        #expect(LinkClass.sftp.displayName == "SFTP")
        #expect(LinkClass.slow.displayName == "Slow link")
        #expect(LinkClass.unknown.displayName == "Unknown")
    }

    @Test func jobOptionsDefaults() {
        let options = JobOptions()
        #expect(options.conflictPolicy == .newestWins)
        #expect(options.pullDestinationEdits == nil)
        #expect(options.excludedPatterns.contains(".DS_Store"))
        #expect(options.missingRebuildableFolders.isEmpty)
        #expect(!options.continuous)
        #expect(options.debounceSeconds == 2.0)
        #expect(options.fallbackScanSeconds == 300)
        #expect(options.verifyChecksums)
        #expect(options.maxConcurrency == nil)
    }

    @Test func modelCodableRoundTrip() throws {
        let job = SyncJob(
            name: "Docs",
            sourcePath: "/tmp/src",
            destination: Destination(kind: .sftp, sftp: SFTPConfig(host: "h", port: 2222, username: "u", remotePath: "/r", identityFile: "~/.ssh/id_ed25519")),
            options: JobOptions(conflictPolicy: .keepBoth, pullDestinationEdits: true, maxConcurrency: 3)
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .deferredToDate
        let data = try encoder.encode(job)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .deferredToDate
        let decoded = try decoder.decode(SyncJob.self, from: data)
        #expect(decoded == job)
        #expect(decoded.destination.sftp?.port == 2222)
        #expect(decoded.options.maxConcurrency == 3)
    }

    @Test func syncActionIDsAndPlan() {
        let a = SyncAction(kind: .copyToDestination, relativePath: "a.txt", byteSize: 10, reason: "new")
        let b = SyncAction(kind: .copyToSource, relativePath: "a.txt")
        #expect(a.id == "copyToDestination:a.txt")
        #expect(a.id != b.id)

        let plan = SyncPlan(jobID: UUID(), actions: [a, b], totalBytes: 10, warning: nil)
        #expect(plan.actions.count == 2)
        #expect(plan.totalBytes == 10)
    }

    @Test func manifestCodableRoundTrip() throws {
        var manifest = SyncManifest(jobID: UUID())
        manifest.source["a.txt"] = ManifestEntry(relativePath: "a.txt", size: 5, modified: Date(), sha256: "abc")
        manifest.destination["a.txt"] = manifest.source["a.txt"]
        manifest.lastSyncedAt = Date()
        let data = try JSONEncoder().encode(manifest)
        let decoded = try JSONDecoder().decode(SyncManifest.self, from: data)
        #expect(decoded.source["a.txt"]?.sha256 == "abc")
        #expect(decoded.destination.count == 1)
        #expect(decoded.lastSyncedAt != nil)
        #expect(!decoded.isEmpty)
        #expect(!SyncManifest(jobID: UUID()).isEmpty == false)
    }

    @Test func keychainSMBAccount() {
        let config = SMBConfig(host: "nas.local", share: "Backup", username: "alice")
        #expect(Keychain.smbAccount(config) == "alice@nas.local/Backup")
    }

    @Test func appPathsLayout() {
        let base = URL(fileURLWithPath: "/tmp/SyncFoldrBase")
        #expect(AppPaths.jobsFile(in: base).lastPathComponent == "jobs.json")
        #expect(AppPaths.manifestsDirectory(in: base).lastPathComponent == "manifests")
        let id = UUID()
        #expect(AppPaths.manifestFile(for: id, in: base).lastPathComponent == "\(id.uuidString).json")
        #expect(AppPaths.mountsDirectory(in: base).lastPathComponent == "mounts")
        #expect(AppPaths.trashDirectory(in: base).lastPathComponent == "trash")
        #expect(AppPaths.defaultBaseDirectory.path.hasSuffix("Library/Application Support/SyncFoldr"))
        let mp = AppPaths.mountPoint(for: SMBConfig(host: "h", share: "s", username: "u"), in: base)
        #expect(mp.deletingLastPathComponent().lastPathComponent == "mounts")
        #expect(mp.lastPathComponent.count == 16)
    }

    @Test func logEntryHasUniqueIDs() {
        let a = LogEntry(message: "a")
        let b = LogEntry(message: "b")
        #expect(a.id != b.id)
    }

    @Test func progressAndSampleHelpers() {
        let id = UUID()
        let progress = TransferProgress(jobID: id)
        #expect(progress.phase == .idle)
        #expect(progress.completedFiles == 0)
        var sample = ThroughputSample(bytesPerSecond: 100)
        sample.timestamp = Date(timeIntervalSince1970: 123)
        #expect(sample.id == sample.timestamp)
    }

    @Test func jobsSavedByOlderVersionsStillLoad() throws {
        // Shape of a real jobs.json: has keepDeletedVersions, lacks pullDestinationEdits.
        let json = #"{"conflictPolicy":"newestWins","continuous":true,"debounceSeconds":2,"excludedPatterns":["._*"],"# +
            #""fallbackScanSeconds":300,"keepDeletedVersions":true,"verifyChecksums":true}"#
        let options = try JSONDecoder().decode(JobOptions.self, from: Data(json.utf8))
        #expect(options.pullDestinationEdits == nil)
        #expect(options.missingRebuildableFolders == JobOptions.rebuildableFolders)
    }

    @Test func timeLeftFollowsTheSlowerOfFilesAndBytes() {
        let now = Date()
        var p = TransferProgress(jobID: UUID(), completedFiles: 10, totalFiles: 110, transferredBytes: 50, totalBytes: 100)
        #expect(p.secondsLeft(now: now) == nil)
        p.transferStartedAt = now.addingTimeInterval(-10)
        #expect(abs((p.secondsLeft(now: now) ?? 0) - 100) < 0.01)
    }
}
