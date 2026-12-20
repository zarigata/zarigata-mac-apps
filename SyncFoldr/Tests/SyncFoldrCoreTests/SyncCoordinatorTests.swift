import Foundation
import Testing
@testable import SyncFoldrCore

@Suite("SyncCoordinator")
@MainActor
struct SyncCoordinatorTests {

    // MARK: - Initial copy

    @Test func initialCopyBothDirectionsAndManifestPersistence() async throws {
        let f = CoordinatorFixture()
        defer { f.cleanup() }
        try TestUtils.write("alpha", to: f.src("alpha.txt"))
        try TestUtils.write("nested beta", to: f.src("dir/sub/beta.txt"))
        try TestUtils.write("dest only", to: f.dst("fromDest.txt"))
        let job = try f.makeJob()

        let plan = try await f.coordinator.previewPlan(for: job)
        #expect(plan.actions.count == 3)
        // Preview never writes files.
        #expect(!FileManager.default.fileExists(atPath: f.dst("alpha.txt").path))
        #expect(!FileManager.default.fileExists(atPath: f.src("fromDest.txt").path))

        await f.runAndWait(job)

        #expect(TestUtils.read(f.dst("alpha.txt")) == "alpha")
        #expect(TestUtils.read(f.dst("dir/sub/beta.txt")) == "nested beta")
        #expect(TestUtils.read(f.src("fromDest.txt")) == "dest only")
        #expect(f.coordinator.conflictsByJob[job.id] == nil)
        #expect(f.coordinator.profilesByJob[job.id] != nil)
        #expect(!(f.coordinator.logsByJob[job.id]?.isEmpty ?? true))

        // Manifest persisted with hashes.
        let manifest = f.store.loadManifest(for: job.id)
        #expect(manifest.lastSyncedAt != nil)
        #expect(manifest.source["alpha.txt"]?.sha256 == FileHasher.sha256Hex(Data("alpha".utf8)))
        #expect(manifest.destination["alpha.txt"]?.sha256 == FileHasher.sha256Hex(Data("alpha".utf8)))
        #expect(manifest.source["fromDest.txt"] != nil)
        #expect(manifest.destination["dir/sub/beta.txt"] != nil)

        // lastRunAt recorded in the store.
        #expect(f.store.jobs.first(where: { $0.id == job.id })?.lastRunAt != nil)

        // A fresh coordinator on a fresh store sees the persisted manifest: second run is a no-op.
        let store2 = JobStore(baseDirectory: f.storeDir)
        let coordinator2 = SyncCoordinator(store: store2)
        let job2 = try #require(store2.jobs.first)
        let plan2 = try await coordinator2.previewPlan(for: job2)
        #expect(plan2.actions.isEmpty, "Unexpected actions on second run: \(plan2.actions)")
        await coordinator2.run(job: job2)
        #expect(coordinator2.progressByJob[job.id]?.phase == .completed)
        #expect(coordinator2.progressByJob[job.id]?.completedFiles == 0)
    }

    // MARK: - Bidirectional edits

    @Test func bidirectionalEditsAndDeletions() async throws {
        let f = CoordinatorFixture()
        defer { f.cleanup() }
        try TestUtils.write("v1-source", to: f.src("s.txt"))
        try TestUtils.write("v1-dest", to: f.dst("d.txt"))
        try TestUtils.write("keep", to: f.src("keep.txt"))
        let job = try f.makeJob()
        await f.runAndWait(job)
        #expect(TestUtils.read(f.dst("s.txt")) == "v1-source")
        #expect(TestUtils.read(f.src("d.txt")) == "v1-dest")

        // Edit s.txt on source, d.txt on destination, with distinct mtimes.
        let now = Date()
        try TestUtils.write("v2-source-changed", to: f.src("s.txt"))
        TestUtils.setModified(now.addingTimeInterval(-300), on: f.src("s.txt"))
        try TestUtils.write("v2-dest-changed!!", to: f.dst("d.txt"))
        TestUtils.setModified(now.addingTimeInterval(-200), on: f.dst("d.txt"))

        let plan = try await f.coordinator.previewPlan(for: job)
        #expect(plan.actions.first(where: { $0.relativePath == "s.txt" })?.kind == .copyToDestination)
        #expect(plan.actions.first(where: { $0.relativePath == "d.txt" })?.kind == .copyToSource)

        await f.runAndWait(job)
        #expect(TestUtils.read(f.dst("s.txt")) == "v2-source-changed")
        #expect(TestUtils.read(f.src("d.txt")) == "v2-dest-changed!!")

        // Delete keep.txt on destination -> removed from source via app-support trash.
        try FileManager.default.removeItem(at: f.dst("keep.txt"))
        let plan2 = try await f.coordinator.previewPlan(for: job)
        #expect(plan2.actions.first(where: { $0.relativePath == "keep.txt" })?.kind == .deleteOnSource)
        await f.runAndWait(job)
        #expect(!FileManager.default.fileExists(atPath: f.src("keep.txt").path))
        let trashRoot = f.storeDir.appendingPathComponent("trash/\(job.id.uuidString)")
        let trashed = TestUtils.allFiles(under: trashRoot)
        #expect(trashed.contains { $0.lastPathComponent == "keep.txt" }, "Expected keep.txt in trash: \(trashed)")

        // Delete s.txt on source -> removed from destination via destination trash folder.
        try FileManager.default.removeItem(at: f.src("s.txt"))
        await f.runAndWait(job)
        #expect(!FileManager.default.fileExists(atPath: f.dst("s.txt").path))
        let destTrashRoot = f.destDir.appendingPathComponent("_SyncFoldr Trash/\(job.name)")
        let destTrashed = TestUtils.allFiles(under: destTrashRoot)
        #expect(destTrashed.contains { $0.lastPathComponent == "s.txt" }, "Expected s.txt in destination trash: \(destTrashed)")
        // Trash contents are excluded from scans, so the next plan is clean.
        let plan3 = try await f.coordinator.previewPlan(for: job)
        #expect(plan3.actions.isEmpty, "Unexpected actions after trash: \(plan3.actions)")
    }

    // MARK: - Deletion without trash

    @Test func deletionWithoutKeepDeletedVersionsRemovesFile() async throws {
        let f = CoordinatorFixture()
        defer { f.cleanup() }
        try TestUtils.write("delete me", to: f.src("gone.txt"))
        try TestUtils.write("delete me too", to: f.dst("gone2.txt"))
        var options = JobOptions()
        options.keepDeletedVersions = false
        let job = try f.makeJob(name: "No Trash", options: options)
        await f.runAndWait(job)
        #expect(TestUtils.read(f.dst("gone.txt")) == "delete me")
        #expect(TestUtils.read(f.src("gone2.txt")) == "delete me too")

        try FileManager.default.removeItem(at: f.src("gone.txt"))
        try FileManager.default.removeItem(at: f.dst("gone2.txt"))
        await f.runAndWait(job)
        #expect(!FileManager.default.fileExists(atPath: f.dst("gone.txt").path))
        #expect(!FileManager.default.fileExists(atPath: f.src("gone2.txt").path))
        #expect(!FileManager.default.fileExists(atPath: f.destDir.appendingPathComponent("_SyncFoldr Trash").path))
        #expect(!FileManager.default.fileExists(atPath: f.storeDir.appendingPathComponent("trash/\(job.id.uuidString)").path))
    }

    // MARK: - First-run identical baseline

    @Test func firstRunIdenticalTreesRecordBaselineWithoutCopying() async throws {
        let f = CoordinatorFixture()
        defer { f.cleanup() }
        let fixed = Date(timeIntervalSince1970: 1_700_000_000)
        try TestUtils.write("same", to: f.src("same.txt"))
        try TestUtils.write("same", to: f.dst("same.txt"))
        TestUtils.setModified(fixed, on: f.src("same.txt"))
        TestUtils.setModified(fixed, on: f.dst("same.txt"))
        let job = try f.makeJob()

        await f.runAndWait(job)
        let manifest = f.store.loadManifest(for: job.id)
        #expect(manifest.source["same.txt"]?.size == 4)
        #expect(manifest.destination["same.txt"]?.size == 4)
        #expect(manifest.lastSyncedAt != nil)
        #expect(f.coordinator.progressByJob[job.id]?.completedFiles == 0)
    }

    // MARK: - Conflicts

    private func prepareConflict(_ f: CoordinatorFixture,
                                 policy: ConflictPolicy,
                                 sourceContent: String = "source version",
                                 destContent: String = "destination version",
                                 sourceDate: Date = Date(timeIntervalSince1970: 1_700_000_500),
                                 destDate: Date = Date(timeIntervalSince1970: 1_700_000_100)) async throws -> SyncJob {
        var options = JobOptions()
        options.conflictPolicy = policy
        let job = try f.makeJob(name: "Conflict \(policy.rawValue)", options: options)

        // Establish a baseline.
        try TestUtils.write("base", to: f.src("doc.txt"))
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        TestUtils.setModified(baseDate, on: f.src("doc.txt"))
        await f.runAndWait(job)
        #expect(TestUtils.read(f.dst("doc.txt")) == "base")
        TestUtils.setModified(baseDate, on: f.dst("doc.txt"))

        // Diverge both sides.
        try TestUtils.write(sourceContent, to: f.src("doc.txt"))
        TestUtils.setModified(sourceDate, on: f.src("doc.txt"))
        try TestUtils.write(destContent, to: f.dst("doc.txt"))
        TestUtils.setModified(destDate, on: f.dst("doc.txt"))
        return job
    }

    @Test func conflictKeepBoth() async throws {
        let f = CoordinatorFixture()
        defer { f.cleanup() }
        let job = try await prepareConflict(f, policy: .keepBoth)
        let plan = try await f.coordinator.previewPlan(for: job)
        #expect(plan.actions.first?.kind == .conflict)

        await f.runAndWait(job)
        #expect(TestUtils.read(f.dst("doc.txt")) == "source version")
        #expect(TestUtils.read(f.src("doc.txt")) == "source version")

        let conflicts = f.coordinator.conflictsByJob[job.id] ?? []
        #expect(conflicts.count == 1)
        let info = try #require(conflicts.first)
        #expect(info.relativePath == "doc.txt")
        #expect(info.resolution == "Kept both")
        let copyName = try #require(info.savedAs)
        #expect(copyName.hasPrefix("doc (conflict "))
        #expect(copyName.hasSuffix(").txt"))

        #expect(TestUtils.read(f.dst(copyName)) == "destination version")
        #expect(TestUtils.read(f.src(copyName)) == "destination version")
    }

    @Test func conflictPreferSource() async throws {
        let f = CoordinatorFixture()
        defer { f.cleanup() }
        // Destination is newer, but preferSource must still win.
        let job = try await prepareConflict(f, policy: .preferSource,
                                            sourceDate: Date(timeIntervalSince1970: 1_700_000_100),
                                            destDate: Date(timeIntervalSince1970: 1_700_000_500))
        await f.runAndWait(job)
        #expect(TestUtils.read(f.dst("doc.txt")) == "source version")
        #expect(TestUtils.read(f.src("doc.txt")) == "source version")
        let conflicts = f.coordinator.conflictsByJob[job.id] ?? []
        #expect(conflicts.count == 1)
        #expect(conflicts[0].resolution == "Took this Mac's version")
        #expect(conflicts[0].savedAs == nil)
        let destEntries = try FileManager.default.contentsOfDirectory(atPath: f.destDir.path)
        #expect(!destEntries.contains { $0.contains("conflict") })
    }

    @Test func conflictPreferDestination() async throws {
        let f = CoordinatorFixture()
        defer { f.cleanup() }
        // Source is newer, but preferDestination must still win.
        let job = try await prepareConflict(f, policy: .preferDestination,
                                            sourceDate: Date(timeIntervalSince1970: 1_700_000_500),
                                            destDate: Date(timeIntervalSince1970: 1_700_000_100))
        await f.runAndWait(job)
        #expect(TestUtils.read(f.dst("doc.txt")) == "destination version")
        #expect(TestUtils.read(f.src("doc.txt")) == "destination version")
        let conflicts = f.coordinator.conflictsByJob[job.id] ?? []
        #expect(conflicts.count == 1)
        #expect(conflicts[0].resolution == "Took destination's version")
        #expect(conflicts[0].savedAs == nil)
        let srcEntries = try FileManager.default.contentsOfDirectory(atPath: f.sourceDir.path)
        #expect(!srcEntries.contains { $0.contains("conflict") })
        // The source file's mtime now matches the destination's.
        let srcModified = FSUtility.modificationDate(atPath: f.src("doc.txt").path)
        #expect(abs((srcModified?.timeIntervalSince1970 ?? 0) - 1_700_000_100) < 1.0)
    }

    @Test func conflictNewestWinsDestinationNewer() async throws {
        let f = CoordinatorFixture()
        defer { f.cleanup() }
        let job = try await prepareConflict(f, policy: .newestWins,
                                            sourceDate: Date(timeIntervalSince1970: 1_700_000_100),
                                            destDate: Date(timeIntervalSince1970: 1_700_000_500))
        await f.runAndWait(job)
        #expect(TestUtils.read(f.dst("doc.txt")) == "destination version")
        #expect(TestUtils.read(f.src("doc.txt")) == "destination version")
        let conflicts = f.coordinator.conflictsByJob[job.id] ?? []
        #expect(conflicts.count == 1)
        #expect(conflicts[0].resolution == "Newer version wins")
        let copyName = try #require(conflicts[0].savedAs)
        #expect(TestUtils.read(f.dst(copyName)) == "source version")
        #expect(TestUtils.read(f.src(copyName)) == "source version")
    }

    @Test func conflictNewestWinsSourceNewer() async throws {
        let f = CoordinatorFixture()
        defer { f.cleanup() }
        let job = try await prepareConflict(f, policy: .newestWins,
                                            sourceDate: Date(timeIntervalSince1970: 1_700_000_500),
                                            destDate: Date(timeIntervalSince1970: 1_700_000_100))
        await f.runAndWait(job)
        #expect(TestUtils.read(f.dst("doc.txt")) == "source version")
        #expect(TestUtils.read(f.src("doc.txt")) == "source version")
        let copyName = try #require(f.coordinator.conflictsByJob[job.id]?.first?.savedAs)
        #expect(TestUtils.read(f.dst(copyName)) == "destination version")
        #expect(TestUtils.read(f.src(copyName)) == "destination version")
    }

    // MARK: - Pause / cancel

    @Test func cancelStopsCleanlyAndRerunCompletes() async throws {
        let f = CoordinatorFixture()
        defer { f.cleanup() }
        let payload = Data(repeating: 0x42, count: 2 * 1024 * 1024)
        for i in 0..<6 {
            try TestUtils.writeData(payload, to: f.src("big\(i).bin"))
        }
        var options = JobOptions()
        options.maxConcurrency = 1
        options.verifyChecksums = true
        let job = try f.makeJob(name: "Cancel Job", options: options)

        let runTask = Task { @MainActor in
            await f.coordinator.run(job: job)
        }
        // Wait until the transfer is underway, then cancel.
        var waited = 0.0
        while waited < 10.0 {
            try await Task.sleep(nanoseconds: 20_000_000)
            waited += 0.02
            if f.coordinator.progressByJob[job.id]?.phase == .transferring,
               (f.coordinator.progressByJob[job.id]?.completedFiles ?? 0) >= 1 {
                break
            }
        }
        f.coordinator.cancel(jobID: job.id)
        await runTask.value
        #expect(!f.coordinator.isRunning(jobID: job.id))
        let progress = try #require(f.coordinator.progressByJob[job.id])
        #expect(progress.phase == .failed)
        #expect(progress.error == "Cancelled")

        // Every completed destination file must be intact (never truncated/corrupted).
        for i in 0..<6 {
            let final = f.dst("big\(i).bin")
            if FileManager.default.fileExists(atPath: final.path) {
                #expect(try Data(contentsOf: final) == payload, "Corrupted file big\(i).bin after cancel")
            }
        }

        // Re-run resumes partials and completes.
        await f.runAndWait(job)
        for i in 0..<6 {
            #expect(try Data(contentsOf: f.dst("big\(i).bin")) == payload)
        }
        // No leftover partial files in the destination.
        let files = try FileManager.default.contentsOfDirectory(atPath: f.destDir.path)
        #expect(!files.contains { $0.hasSuffix(".syncfoldr-part") }, "Leftover partials: \(files)")
    }

    @Test func pauseAndResumeCompletes() async throws {
        let f = CoordinatorFixture()
        defer { f.cleanup() }
        let payload = Data(repeating: 0x11, count: 1024 * 1024)
        for i in 0..<3 {
            try TestUtils.writeData(payload, to: f.src("p\(i).bin"))
        }
        let job = try f.makeJob(name: "Pause Job", options: JobOptions(maxConcurrency: 1))

        let runTask = Task { @MainActor in
            await f.coordinator.run(job: job)
        }
        try await Task.sleep(nanoseconds: 50_000_000)
        f.coordinator.pause(jobID: job.id)
        // Give the run a moment to observe the pause.
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(f.coordinator.isRunning(jobID: job.id), "Paused job should still be running")
        #expect(f.coordinator.progressByJob[job.id]?.phase == .paused)
        f.coordinator.resume(jobID: job.id)
        await runTask.value

        #expect(f.coordinator.progressByJob[job.id]?.phase == .completed)
        for i in 0..<3 {
            #expect(try Data(contentsOf: f.dst("p\(i).bin")) == payload)
        }
    }

    // MARK: - Misc coordinator surface

    @Test func dryRunMakesNoChanges() async throws {
        let f = CoordinatorFixture()
        defer { f.cleanup() }
        try TestUtils.write("content", to: f.src("a.txt"))
        let job = try f.makeJob()
        await f.coordinator.run(job: job, dryRun: true)
        #expect(f.coordinator.progressByJob[job.id]?.phase == .completed)
        #expect(!FileManager.default.fileExists(atPath: f.dst("a.txt").path))
        #expect(f.store.loadManifest(for: job.id).isEmpty)
        #expect(f.coordinator.plansByJob[job.id]?.actions.count == 1)
    }

    @Test func invalidJobPathsFailGracefully() async {
        let f = CoordinatorFixture()
        defer { f.cleanup() }
        let job = SyncJob(name: "Bad", sourcePath: "/nonexistent/\(UUID().uuidString)",
                          destination: Destination(kind: .local, localPath: "/tmp/dest"))
        await f.coordinator.run(job: job)
        #expect(f.coordinator.progressByJob[job.id]?.phase == .failed)
        #expect(f.coordinator.progressByJob[job.id]?.error != nil)
        #expect(!f.coordinator.isRunning(jobID: job.id))
    }

    @Test func sameFolderFailsValidation() async throws {
        let f = CoordinatorFixture()
        defer { f.cleanup() }
        let job = try f.makeJob(dest: f.sourceDir)
        await f.coordinator.run(job: job)
        #expect(f.coordinator.progressByJob[job.id]?.phase == .failed)
    }

    @Test func profileLinkStoreAndClearLogs() async throws {
        let f = CoordinatorFixture()
        defer { f.cleanup() }
        try TestUtils.write("x", to: f.src("a.txt"))
        let job = try f.makeJob()
        let profile = await f.coordinator.profileLink(for: job)
        #expect(profile != nil)
        #expect(f.coordinator.profilesByJob[job.id]?.backendKind == .local)

        await f.runAndWait(job)
        #expect(!(f.coordinator.logsByJob[job.id]?.isEmpty ?? true))
        f.coordinator.clearLogs(jobID: job.id)
        #expect(f.coordinator.logsByJob[job.id]?.count == 0)
    }

    @Test func watchingLifecycle() async throws {
        let f = CoordinatorFixture()
        defer { f.cleanup() }
        var options = JobOptions()
        options.debounceSeconds = 0.2
        options.fallbackScanSeconds = 60
        let job = try f.makeJob(name: "Watch Job", options: options)
        f.coordinator.startWatching(job: job)
        f.coordinator.stopWatching(jobID: job.id)
        // Stopping a job that is not watched is harmless.
        f.coordinator.stopWatching(jobID: UUID())
    }

    @Test func pauseResumeCancelNoOpWhenNotRunning() {
        let f = CoordinatorFixture()
        defer { f.cleanup() }
        let id = UUID()
        f.coordinator.pause(jobID: id)
        f.coordinator.resume(jobID: id)
        f.coordinator.cancel(jobID: id)
        #expect(!f.coordinator.isRunning(jobID: id))
    }

    @Test func multipleJobsAreIsolated() async throws {
        let f = CoordinatorFixture()
        defer { f.cleanup() }
        let sourceB = f.root.appendingPathComponent("sourceB", isDirectory: true)
        let destB = f.root.appendingPathComponent("destB", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceB, withIntermediateDirectories: true)
        try TestUtils.write("a", to: f.src("a.txt"))
        try TestUtils.write("b", to: sourceB.appendingPathComponent("b.txt"))
        let jobA = try f.makeJob(name: "A")
        let jobB = try f.makeJob(name: "B", source: sourceB, dest: destB)
        async let a: Void = f.coordinator.run(job: jobA)
        async let b: Void = f.coordinator.run(job: jobB)
        _ = await (a, b)
        #expect(f.coordinator.progressByJob[jobA.id]?.phase == .completed)
        #expect(f.coordinator.progressByJob[jobB.id]?.phase == .completed)
        #expect(TestUtils.read(f.dst("a.txt")) == "a")
        #expect(TestUtils.read(destB.appendingPathComponent("b.txt")) == "b")
        #expect(!FileManager.default.fileExists(atPath: f.dst("b.txt").path))
        #expect(!FileManager.default.fileExists(atPath: destB.appendingPathComponent("a.txt").path))
    }

    @Test func duplicateRunIsIgnored() async throws {
        let f = CoordinatorFixture()
        defer { f.cleanup() }
        let payload = Data(repeating: 0x22, count: 1024 * 1024)
        for i in 0..<4 {
            try TestUtils.writeData(payload, to: f.src("dup\(i).bin"))
        }
        let job = try f.makeJob(name: "Dup", options: JobOptions(maxConcurrency: 1))
        let first = Task { @MainActor in await f.coordinator.run(job: job) }
        // Second concurrent call is ignored.
        try await Task.sleep(nanoseconds: 20_000_000)
        await f.coordinator.run(job: job)
        await first.value
        #expect(f.coordinator.progressByJob[job.id]?.phase == .completed)
        for i in 0..<4 {
            #expect(try Data(contentsOf: f.dst("dup\(i).bin")) == payload)
        }
    }
}
