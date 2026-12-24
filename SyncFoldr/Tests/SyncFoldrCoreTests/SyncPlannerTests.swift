import Foundation
import Testing
@testable import SyncFoldrCore

@Suite("SyncPlanner")
struct SyncPlannerTests {
    private let jobID = UUID()
    private let baseTime = Date(timeIntervalSince1970: 1_700_000_000)

    private func plan(source: [FileEntry],
                      destination: [FileEntry],
                      manifest: SyncManifest? = nil,
                      options: JobOptions = JobOptions(pullDestinationEdits: true),
                      sourceHashes: [String: String] = [:],
                      destinationHashes: [String: String] = [:]) -> SyncPlan {
        SyncPlanner.plan(jobID: jobID, source: source, destination: destination,
                         manifest: manifest ?? SyncManifest(jobID: jobID), options: options,
                         sourceHashes: sourceHashes, destinationHashes: destinationHashes)
    }

    private func action(_ plan: SyncPlan, _ path: String) -> SyncAction? {
        plan.actions.first { $0.relativePath == path }
    }

    @Test func newFileOnSourceCopiesToDestination() {
        let src = TestUtils.entry("new.txt", size: 42, modified: baseTime)
        let p = plan(source: [src], destination: [])
        #expect(p.actions.count == 1)
        #expect(p.actions[0].kind == .copyToDestination)
        #expect(p.actions[0].relativePath == "new.txt")
        #expect(p.actions[0].byteSize == 42)
        #expect(p.totalBytes == 42)
    }

    @Test func newFileOnDestinationCopiesToSource() {
        let dst = TestUtils.entry("new.txt", size: 7, modified: baseTime)
        let p = plan(source: [], destination: [dst])
        #expect(p.actions.count == 1)
        #expect(p.actions[0].kind == .copyToSource)
        #expect(p.totalBytes == 7)
    }

    @Test func unchangedFileNoAction() {
        let entry = TestUtils.entry("same.txt", size: 10, modified: baseTime)
        var manifest = SyncManifest(jobID: jobID)
        manifest.source["same.txt"] = TestUtils.manifestEntry("same.txt", size: 10, modified: baseTime)
        manifest.destination["same.txt"] = TestUtils.manifestEntry("same.txt", size: 10, modified: baseTime)
        let p = plan(source: [entry], destination: [entry], manifest: manifest)
        #expect(p.actions.isEmpty)
    }

    @Test func modifiedOnSourceOnly() {
        let old = baseTime
        let new = baseTime.addingTimeInterval(60)
        var manifest = SyncManifest(jobID: jobID)
        manifest.source["a.txt"] = TestUtils.manifestEntry("a.txt", size: 10, modified: old)
        manifest.destination["a.txt"] = TestUtils.manifestEntry("a.txt", size: 10, modified: old)
        let src = TestUtils.entry("a.txt", size: 12, modified: new)
        let dst = TestUtils.entry("a.txt", size: 10, modified: old)
        let p = plan(source: [src], destination: [dst], manifest: manifest)
        #expect(p.actions.count == 1)
        #expect(p.actions[0].kind == .copyToDestination)
    }

    @Test func modifiedOnDestinationOnly() {
        let old = baseTime
        let new = baseTime.addingTimeInterval(60)
        var manifest = SyncManifest(jobID: jobID)
        manifest.source["a.txt"] = TestUtils.manifestEntry("a.txt", size: 10, modified: old)
        manifest.destination["a.txt"] = TestUtils.manifestEntry("a.txt", size: 10, modified: old)
        let src = TestUtils.entry("a.txt", size: 10, modified: old)
        let dst = TestUtils.entry("a.txt", size: 11, modified: new)
        let p = plan(source: [src], destination: [dst], manifest: manifest)
        #expect(p.actions.count == 1)
        #expect(p.actions[0].kind == .copyToSource)
    }

    @Test func mtimeToleranceOneSecondIgnoresSubSecondJitter() {
        let old = baseTime
        let jitter = baseTime.addingTimeInterval(0.5)
        var manifest = SyncManifest(jobID: jobID)
        manifest.source["a.txt"] = TestUtils.manifestEntry("a.txt", size: 10, modified: old)
        manifest.destination["a.txt"] = TestUtils.manifestEntry("a.txt", size: 10, modified: old)
        let src = TestUtils.entry("a.txt", size: 10, modified: jitter)
        let dst = TestUtils.entry("a.txt", size: 10, modified: old)
        let p = plan(source: [src], destination: [dst], manifest: manifest)
        #expect(p.actions.isEmpty)
    }

    @Test func equalHashesTreatAsUnchangedWhenMtimeDiffers() {
        var manifest = SyncManifest(jobID: jobID)
        manifest.source["a.txt"] = TestUtils.manifestEntry("a.txt", size: 10, modified: baseTime, sha: "abc")
        manifest.destination["a.txt"] = TestUtils.manifestEntry("a.txt", size: 10, modified: baseTime, sha: "abc")
        let src = TestUtils.entry("a.txt", size: 10, modified: baseTime.addingTimeInterval(30))
        let dst = TestUtils.entry("a.txt", size: 10, modified: baseTime.addingTimeInterval(30))
        let p = plan(source: [src], destination: [dst], manifest: manifest,
                     sourceHashes: ["a.txt": "abc"], destinationHashes: ["a.txt": "abc"])
        #expect(p.actions.isEmpty)
    }

    @Test func bothChangedIsConflict() {
        var manifest = SyncManifest(jobID: jobID)
        manifest.source["a.txt"] = TestUtils.manifestEntry("a.txt", size: 10, modified: baseTime)
        manifest.destination["a.txt"] = TestUtils.manifestEntry("a.txt", size: 10, modified: baseTime)
        let src = TestUtils.entry("a.txt", size: 12, modified: baseTime.addingTimeInterval(10))
        let dst = TestUtils.entry("a.txt", size: 14, modified: baseTime.addingTimeInterval(20))
        let p = plan(source: [src], destination: [dst], manifest: manifest)
        #expect(p.actions.count == 1)
        #expect(p.actions[0].kind == .conflict)
    }

    @Test func firstRunIdenticalIsBaselineNoAction() {
        let src = TestUtils.entry("same.txt", size: 10, modified: baseTime)
        let dst = TestUtils.entry("same.txt", size: 10, modified: baseTime.addingTimeInterval(0.3))
        let p = plan(source: [src], destination: [dst])
        #expect(p.actions.isEmpty)
    }

    @Test func firstRunDifferingIsConflict() {
        let src = TestUtils.entry("a.txt", size: 10, modified: baseTime)
        let dst = TestUtils.entry("a.txt", size: 20, modified: baseTime)
        let p = plan(source: [src], destination: [dst])
        #expect(p.actions.count == 1)
        #expect(p.actions[0].kind == .conflict)
    }

    @Test func firstRunEqualContentDifferentMtimeUsesHashes() {
        let src = TestUtils.entry("a.txt", size: 10, modified: baseTime)
        let dst = TestUtils.entry("a.txt", size: 10, modified: baseTime.addingTimeInterval(100))
        let p = plan(source: [src], destination: [dst], sourceHashes: ["a.txt": "ff"], destinationHashes: ["a.txt": "ff"])
        #expect(p.actions.isEmpty)
    }

    /// The one rule that matters most: whatever is missing, wherever, nothing gets removed.
    @Test(arguments: [nil, true]) func missingFilesAreNeverDeleted(pull: Bool?) {
        let entry = TestUtils.entry("a.txt", size: 10, modified: baseTime)
        var manifest = SyncManifest(jobID: jobID)
        manifest.source["a.txt"] = TestUtils.manifestEntry("a.txt", size: 10, modified: baseTime)
        manifest.destination["a.txt"] = manifest.source["a.txt"]
        let options = JobOptions(pullDestinationEdits: pull)
        #expect(plan(source: [], destination: [entry], manifest: manifest, options: options).actions.isEmpty)
        let restored = plan(source: [entry], destination: [], manifest: manifest, options: options)
        #expect(restored.actions.map(\.kind) == [.copyToDestination])
    }

    @Test func backupOnlyEverCopiesToTheDestination() {
        var manifest = SyncManifest(jobID: jobID)
        for name in ["editedThere", "both"] {
            manifest.source[name] = TestUtils.manifestEntry(name, size: 10, modified: baseTime)
            manifest.destination[name] = manifest.source[name]
        }
        let later = baseTime.addingTimeInterval(60)
        let p = plan(source: [TestUtils.entry("editedThere", size: 10, modified: baseTime),
                              TestUtils.entry("both", size: 11, modified: later)],
                     destination: [TestUtils.entry("editedThere", size: 12, modified: later),
                                   TestUtils.entry("both", size: 13, modified: later),
                                   TestUtils.entry("newThere", size: 1, modified: later)],
                     manifest: manifest, options: JobOptions())
        #expect(p.actions.map(\.id) == ["copyToDestination:both"])
    }

    @Test func sourceChangedAfterDestinationDeletionRecreatesOnDestination() {
        var manifest = SyncManifest(jobID: jobID)
        manifest.source["a.txt"] = TestUtils.manifestEntry("a.txt", size: 10, modified: baseTime)
        manifest.destination["a.txt"] = TestUtils.manifestEntry("a.txt", size: 10, modified: baseTime)
        let src = TestUtils.entry("a.txt", size: 15, modified: baseTime.addingTimeInterval(120))
        let p = plan(source: [src], destination: [], manifest: manifest)
        #expect(p.actions.count == 1)
        #expect(p.actions[0].kind == .copyToDestination)
    }

    @Test func destinationChangedAfterSourceDeletionRecreatesOnSource() {
        var manifest = SyncManifest(jobID: jobID)
        manifest.source["a.txt"] = TestUtils.manifestEntry("a.txt", size: 10, modified: baseTime)
        manifest.destination["a.txt"] = TestUtils.manifestEntry("a.txt", size: 10, modified: baseTime)
        let dst = TestUtils.entry("a.txt", size: 15, modified: baseTime.addingTimeInterval(120))
        let p = plan(source: [], destination: [dst], manifest: manifest)
        #expect(p.actions.count == 1)
        #expect(p.actions[0].kind == .copyToSource)
    }

    @Test func excludesAndPartialFilesAlwaysExcluded() {
        let entries = [
            TestUtils.entry(".DS_Store"),
            TestUtils.entry("dir/.DS_Store"),
            TestUtils.entry("._resource"),
            TestUtils.entry("dir/._resource"),
            TestUtils.entry(".Trash/old.txt"),
            TestUtils.entry(".Spotlight-V100/store"),
            TestUtils.entry("dir/.abc.syncfoldr-part"),
            TestUtils.entry(".file.txt.syncfoldr-part"),
            TestUtils.entry(".syncfoldr-probe/x"),
            TestUtils.entry("keep.txt", size: 1)
        ]
        let p = plan(source: entries, destination: [])
        #expect(p.actions.map(\.relativePath) == ["keep.txt"])
    }

    @Test func customExcludePatterns() {
        let options = JobOptions(excludedPatterns: ["*.tmp", "Secret"])
        let entries = [
            TestUtils.entry("a.tmp"),
            TestUtils.entry("dir/b.tmp"),
            TestUtils.entry("Secret/notes.txt"),
            TestUtils.entry("keep.txt")
        ]
        let p = plan(source: entries, destination: [], options: options)
        #expect(p.actions.map(\.relativePath) == ["keep.txt"])
    }

    @Test func symlinksAndDirectoriesIgnored() {
        let dir = FileEntry(relativePath: "folder", isDirectory: true)
        let link = FileEntry(relativePath: "link", isDirectory: false, isSymlink: true, size: 3, modified: baseTime)
        let p = plan(source: [dir, link], destination: [])
        #expect(p.actions.isEmpty)
    }

    @Test func sourceEqualsDestinationReturnsWarning() {
        let p = SyncPlanner.plan(jobID: jobID, source: [TestUtils.entry("a.txt", size: 1)], destination: [],
                                 manifest: SyncManifest(jobID: jobID), options: JobOptions(),
                                 sourcePath: "/tmp/same", destinationPath: "/tmp/same/")
        #expect(p.actions.isEmpty)
        #expect(p.warning != nil)
    }

    @Test func mixedScenario() {
        let t = baseTime
        let t2 = baseTime.addingTimeInterval(60)
        var manifest = SyncManifest(jobID: jobID)
        for name in ["unchanged", "srcChanged", "dstChanged", "bothChanged", "deletedDst", "deletedSrc"] {
            manifest.source[name] = TestUtils.manifestEntry(name, size: 10, modified: t, sha: "h")
            manifest.destination[name] = TestUtils.manifestEntry(name, size: 10, modified: t, sha: "h")
        }
        let source = [
            TestUtils.entry("unchanged", size: 10, modified: t),
            TestUtils.entry("srcChanged", size: 11, modified: t2),
            TestUtils.entry("dstChanged", size: 10, modified: t),
            TestUtils.entry("bothChanged", size: 12, modified: t2),
            TestUtils.entry("deletedSrc", size: 10, modified: t),
            TestUtils.entry("newSrc", size: 5, modified: t2)
        ]
        let dest = [
            TestUtils.entry("unchanged", size: 10, modified: t),
            TestUtils.entry("srcChanged", size: 10, modified: t),
            TestUtils.entry("dstChanged", size: 15, modified: t2),
            TestUtils.entry("bothChanged", size: 13, modified: t2),
            TestUtils.entry("deletedDst", size: 10, modified: t),
            TestUtils.entry("newDst", size: 6, modified: t2)
        ]
        let p = plan(source: source, destination: dest, manifest: manifest)
        #expect(action(p, "unchanged") == nil)
        #expect(action(p, "srcChanged")?.kind == .copyToDestination)
        #expect(action(p, "dstChanged")?.kind == .copyToSource)
        #expect(action(p, "bothChanged")?.kind == .conflict)
        #expect(action(p, "deletedDst") == nil)
        #expect(action(p, "deletedSrc")?.kind == .copyToDestination)
        #expect(action(p, "newSrc")?.kind == .copyToDestination)
        #expect(action(p, "newDst")?.kind == .copyToSource)
        #expect(p.actions.count == 6)
        let expectedBytes: Int64 = 11 + 15 + 13 + 5 + 6 + 10
        #expect(p.totalBytes == expectedBytes)
    }
}
