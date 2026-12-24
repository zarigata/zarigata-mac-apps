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
        let job = try f.makeJob(options: JobOptions(pullDestinationEdits: true))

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

    @Test func bidirectionalEditsKeepOldVersions() async throws {
        let f = CoordinatorFixture()
        defer { f.cleanup() }
        try TestUtils.write("v1-source", to: f.src("s.txt"))
        try TestUtils.write("v1-dest", to: f.dst("d.txt"))
        try TestUtils.write("keep", to: f.src("keep.txt"))
        let job = try f.makeJob(options: JobOptions(pullDestinationEdits: true))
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

        // Both replaced versions were kept.
        let localVersions = TestUtils.allFiles(under: f.storeDir.appendingPathComponent("trash/\(job.id.uuidString)"))
        #expect(localVersions.first { $0.lastPathComponent == "d.txt" }.flatMap(TestUtils.read) == "v1-dest")
        let remoteVersions = TestUtils.allFiles(under: f.dst("_SyncFoldr Versions/\(job.name)"))
        #expect(remoteVersions.first { $0.lastPathComponent == "s.txt" }.flatMap(TestUtils.read) == "v1-source")
        // Versions are excluded from scans, so the next plan is clean.
        #expect(try await f.coordinator.previewPlan(for: job).actions.isEmpty)
    }

    // MARK: - Backup rules

    @Test func deletingOnEitherSideNeverDeletesTheOther() async throws {
        let f = CoordinatorFixture()
        defer { f.cleanup() }
        try TestUtils.write("one", to: f.src("one.txt"))
        try TestUtils.write("two", to: f.src("two.txt"))
        let job = try f.makeJob()
        await f.runAndWait(job)

        try FileManager.default.removeItem(at: f.src("one.txt"))
        try FileManager.default.removeItem(at: f.dst("two.txt"))
        await f.coordinator.run(job: job, fullCheck: true)
        #expect(TestUtils.read(f.dst("one.txt")) == "one")     // the backup keeps it
        #expect(!FileManager.default.fileExists(atPath: f.src("one.txt").path)) // and does not push it back
        #expect(TestUtils.read(f.src("two.txt")) == "two")     // this Mac keeps it
        #expect(TestUtils.read(f.dst("two.txt")) == "two")     // and the copy is restored
    }

    @Test func emptiedSourceLeavesTheBackupWhole() async throws {
        let f = CoordinatorFixture()
        defer { f.cleanup() }
        for i in 0..<5 { try TestUtils.write("v\(i)", to: f.src("d/f\(i).txt")) }
        let job = try f.makeJob()
        await f.runAndWait(job)
        try FileManager.default.removeItem(at: f.src("d"))
        await f.runAndWait(job)
        await f.coordinator.run(job: job, fullCheck: true)
        for i in 0..<5 { #expect(TestUtils.read(f.dst("d/f\(i).txt")) == "v\(i)") }
    }

    @Test func recordedRunsSkipTheWalkButStillKeepUnseenEdits() async throws {
        let f = CoordinatorFixture()
        defer { f.cleanup() }
        try TestUtils.write("mac 1", to: f.src("a.txt"))
        let job = try f.makeJob()
        await f.runAndWait(job)
        // Same size, so the spot check cannot tell: the run works from its record.
        try TestUtils.write("nas 1", to: f.dst("a.txt"))
        try TestUtils.write("unseen", to: f.dst("new.txt"))
        try TestUtils.write("mac two", to: f.src("a.txt"))
        try TestUtils.write("mine", to: f.src("new.txt"))
        await f.runAndWait(job)
        #expect(TestUtils.read(f.dst("a.txt")) == "mac two")
        #expect(TestUtils.read(f.dst("new.txt")) == "mine")
        let kept = TestUtils.allFiles(under: f.dst("_SyncFoldr Versions")).compactMap(TestUtils.read)
        #expect(kept.contains("nas 1"))
        #expect(kept.contains("unseen"))
        // The small run lives in the journal and is replayed.
        #expect(f.store.loadManifest(for: job.id).source["new.txt"] != nil)
    }

    @Test func wipedDestinationIsNoticedAndRefilled() async throws {
        let f = CoordinatorFixture()
        defer { f.cleanup() }
        try TestUtils.write("a", to: f.src("a.txt"))
        let job = try f.makeJob()
        await f.runAndWait(job)
        try FileManager.default.removeItem(at: f.destDir)
        await f.runAndWait(job)
        #expect(TestUtils.read(f.dst("a.txt")) == "a")
    }

    @Test func touchedFileIsNotSentAgain() async throws {
        let f = CoordinatorFixture()
        defer { f.cleanup() }
        try TestUtils.write("same", to: f.src("a.txt"))
        let job = try f.makeJob()
        await f.runAndWait(job)
        TestUtils.setModified(Date().addingTimeInterval(500), on: f.src("a.txt"))
        await f.runAndWait(job)
        #expect(!FileManager.default.fileExists(atPath: f.dst("_SyncFoldr Versions").path))
        let plan = try await f.coordinator.previewPlan(for: job)
        #expect(plan.actions.isEmpty)
    }

    @Test func destinationPulledMidBackupIsWaitedForAndTheRunFinishes() async throws {
        let f = CoordinatorFixture()
        defer { f.cleanup() }
        let image = f.root.appendingPathComponent("v.dmg")
        try FileManager.default.createDirectory(at: f.destDir, withIntermediateDirectories: true)
        let attach = ["attach", image.path, "-nobrowse", "-mountpoint", f.destDir.path]
        #expect(try await TestUtils.hdiutil(["create", "-size", "120m", "-fs", "HFS+", "-volname", "sfpull", image.path]) == 0)
        #expect(try await TestUtils.hdiutil(attach) == 0)
        let payload = Data(repeating: 0x33, count: 100 * 1024)
        for i in 0..<600 { try TestUtils.writeData(payload, to: f.src("d\(i % 7)/f\(i).bin")) }
        let job = try f.makeJob(options: JobOptions(maxConcurrency: 1))

        let run = Task { @MainActor in await f.coordinator.run(job: job) }
        func wait(_ seconds: Double, _ done: () -> Bool) async throws {
            let end = Date().addingTimeInterval(seconds)
            while !done(), Date() < end { try await Task.sleep(nanoseconds: 2_000_000) }
        }
        try await wait(10) { TestUtils.allFiles(under: f.destDir).count > 20 }
        #expect(try await TestUtils.hdiutil(["detach", f.destDir.path, "-force"]) == 0)
        try? FileManager.default.createDirectory(at: f.destDir, withIntermediateDirectories: true)
        try await wait(10) { f.coordinator.progressByJob[job.id]?.phase == .waiting }
        #expect(f.coordinator.progressByJob[job.id]?.phase == .waiting)
        // Nothing leaked onto this Mac's disk under the empty mount point.
        #expect(TestUtils.allFiles(under: f.destDir).isEmpty)

        #expect(try await TestUtils.hdiutil(attach) == 0)
        await run.value
        #expect(f.coordinator.progressByJob[job.id]?.phase == .completed)
        for i in 0..<600 where try Data(contentsOf: f.dst("d\(i % 7)/f\(i).bin")) != payload {
            Issue.record("f\(i).bin is wrong after the reconnect")
        }
        _ = try await TestUtils.hdiutil(["detach", f.destDir.path, "-force"])
    }

    @Test func cancelInterruptsTheScanOfThisMac() async throws {
        let f = CoordinatorFixture()
        defer { f.cleanup() }
        for i in 0..<3000 { try TestUtils.write("x", to: f.src("d\(i)/f.txt")) }
        let job = try f.makeJob()
        let run = Task { @MainActor in await f.coordinator.run(job: job) }
        while (f.coordinator.scanCountByJob[job.id] ?? 0) == 0, f.coordinator.progressByJob[job.id]?.phase != .transferring {
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        f.coordinator.cancel(jobID: job.id)
        await run.value
        #expect(f.coordinator.progressByJob[job.id]?.error == "Cancelled")
        #expect(f.coordinator.plansByJob[job.id] == nil)  // stopped before a plan existed
    }

    /// Two spellings of "é" are two files on a case-sensitive or network volume but one Swift string.
    @Test func namesThatCompareEqualDoNotCrashTheRun() async throws {
        let f = CoordinatorFixture()
        defer { f.cleanup() }
        let image = f.root.appendingPathComponent("v.dmg")
        #expect(try await TestUtils.hdiutil(["create", "-size", "8m", "-fs", "ExFAT", "-volname", "sfdup", image.path]) == 0)
        #expect(try await TestUtils.hdiutil(["attach", image.path, "-nobrowse", "-mountpoint", f.sourceDir.path]) == 0)
        for name in ["caf\u{e9}.txt", "cafe\u{301}.txt"] {
            let fd = open(f.sourceDir.path + "/" + name, O_WRONLY | O_CREAT, 0o644)
            #expect(fd >= 0)
            close(fd)
        }
        let job = try f.makeJob()
        await f.runAndWait(job)
        #expect(f.coordinator.progressByJob[job.id]?.completedFiles == 1)
        _ = try await TestUtils.hdiutil(["detach", f.sourceDir.path, "-force"])
    }

    @Test func duplicateRowsFromAListingArePlannedOnce() {
        let twice = [TestUtils.entry("a.txt", size: 1), TestUtils.entry("a.txt", size: 1)]
        let plan = SyncPlanner.plan(jobID: UUID(), source: twice, destination: twice,
                                    manifest: SyncManifest(jobID: UUID()), options: JobOptions())
        #expect(plan.actions.isEmpty)
    }

    @Test func recentThenSmallFilesGoFirst() {
        let now = Date()
        let sizes: [(String, Int64, Double)] = [("oldBig", 900, -90), ("oldSmall", 1, -90), ("newBig", 800, -1), ("newSmall", 2, -1)]
        let entries = sizes.map { TestUtils.entry($0.0, size: $0.1, modified: now.addingTimeInterval($0.2 * 86_400)) }
        let actions = entries.map { SyncAction(kind: .copyToDestination, relativePath: $0.relativePath, byteSize: $0.size) }
        let order = SyncCoordinator.sendOrder(
            actions, sourceByPath: Dictionary(uniqueKeysWithValues: entries.map { ($0.relativePath, $0) }), now: now)
        #expect(order.map(\.relativePath) == ["newSmall", "newBig", "oldSmall", "oldBig"])
    }

    @Test func connectionLossIsToldApartFromBadFiles() {
        let wrapped = NSError(domain: NSCocoaErrorDomain, code: 512,
                              userInfo: [NSUnderlyingErrorKey: POSIXError(.ETIMEDOUT) as NSError])
        #expect(SyncCoordinator.isConnectionLoss(wrapped))
        #expect(SyncCoordinator.isConnectionLoss(BackendError.notConnected))
        #expect(!SyncCoordinator.isConnectionLoss(POSIXError(.EACCES)))
        #expect(!SyncCoordinator.isConnectionLoss(BackendError.missingFile("x")))
        #expect(SyncCoordinator.isDiskFull(POSIXError(.ENOSPC)))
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
        options.pullDestinationEdits = true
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
        #expect(!destEntries.contains { $0.contains("(conflict") })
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
        let payload = Data(repeating: 0x42, count: 16 * 1024 * 1024)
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
            try await Task.sleep(nanoseconds: 5_000_000)
            waited += 0.005
            // Any point mid-transfer works; waiting for a finished file races fast disks.
            if f.coordinator.progressByJob[job.id]?.phase == .transferring { break }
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
