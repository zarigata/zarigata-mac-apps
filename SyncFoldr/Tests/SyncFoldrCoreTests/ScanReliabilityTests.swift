import Foundation
import Testing
@testable import SyncFoldrCore

@Suite("Scan reliability")
struct ScanReliabilityTests {

    @Test func destinationListingSkipsExcludedFoldersWithoutDescending() async throws {
        let root = TestUtils.makeTempDir("excl")
        defer { try? FileManager.default.removeItem(at: root) }
        try TestUtils.write("keep", to: root.appendingPathComponent("src/app.js"))
        try TestUtils.write("dep", to: root.appendingPathComponent("web/node_modules/pkg/index.js"))
        let backend = LocalBackend(root: root)
        try await backend.connect()
        let seen = CounterBox()
        backend.scanProgress = { n in seen.set(n) }

        let all = try await backend.listTree().map(\.relativePath)
        #expect(all.contains("web/node_modules/pkg/index.js"))

        let listed = try await backend.listTree(excluding: ["node_modules"]).map(\.relativePath)
        #expect(listed == ["src/app.js"])
        // root(2) + src(1) + web(1): node_modules is never opened, so its child is never counted.
        #expect(seen.value == 4)
    }

    @Test func scanStopsWhenAskedAndReportsProgress() throws {
        let root = TestUtils.makeTempDir("stop")
        defer { try? FileManager.default.removeItem(at: root) }
        for i in 0..<5 { try TestUtils.write("x", to: root.appendingPathComponent("d\(i)/f.txt")) }
        let progress = CounterBox()
        #expect(throws: SyncCancelledError.self) {
            _ = try LocalScanner.scan(root: root, excludedPatterns: [],
                                      shouldStop: { progress.value > 0 },
                                      progress: { progress.set($0) })
        }
        #expect(progress.value == 5) // the root listing was reported before stopping
    }

    @Test func droppedVolumeIsNeverWrittenTo() async throws {
        // A real second volume: unmounting it leaves a plain folder, as a dropped share does.
        let base = TestUtils.makeTempDir("volume")
        defer { try? FileManager.default.removeItem(at: base) }
        let mount = base.appendingPathComponent("mnt"), image = base.appendingPathComponent("v.dmg")
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        #expect(try await TestUtils.hdiutil(["create", "-size", "8m", "-fs", "HFS+", "-volname", "sftest", image.path]) == 0)
        #expect(try await TestUtils.hdiutil(["attach", image.path, "-nobrowse", "-mountpoint", mount.path]) == 0)
        let file = base.appendingPathComponent("f.txt")
        try TestUtils.write("data", to: file)
        let backend = LocalBackend(root: mount)
        try await backend.connect()
        try await backend.upload(file, to: "a.txt", resumeOffset: 0) { _ in }
        try await backend.commitPartial("a.txt")
        #expect(try await TestUtils.hdiutil(["detach", mount.path, "-force"]) == 0)
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)

        await #expect(throws: BackendError.notConnected) {
            try await backend.upload(file, to: "b.txt", resumeOffset: 0) { _ in }
            try await backend.commitPartial("b.txt")
        }
        #expect(!FileManager.default.fileExists(atPath: mount.appendingPathComponent("b.txt").path))
        await #expect(throws: BackendError.notConnected) { try await backend.connect() }
    }

    @Test func incompleteDestinationListingIsAnError() throws {
        let root = TestUtils.makeTempDir("unreadable")
        let locked = root.appendingPathComponent("locked")
        try TestUtils.write("x", to: locked.appendingPathComponent("f.txt"))
        chmod(locked.path, 0)
        defer { chmod(locked.path, 0o755); try? FileManager.default.removeItem(at: root) }
        var reported: [String] = []
        _ = try LocalScanner.scan(root: root, excludedPatterns: [], onUnreadable: { path, _ in reported.append(path) })
        #expect(reported == ["locked"])
        #expect(throws: POSIXError.self) {
            _ = try LocalScanner.scan(root: root, excludedPatterns: [], onUnreadable: { _, _ in throw POSIXError(.EIO) })
        }
    }

    @Test func lastMountUserUnmounts() {
        let path = "/tmp/syncfoldr-test-\(UUID().uuidString)"
        #expect(SMBBackend.addUser(path) == 0)   // first user: may clean a stale mount
        #expect(SMBBackend.addUser(path) == 1)   // preview while Browse holds it
        #expect(SMBBackend.removeUser(path) == false)
        #expect(SMBBackend.removeUser(path) == true)
        #expect(SMBBackend.removeUser(path) == true) // extra disconnects never go negative
        #expect(SMBBackend.addUser(path) == 0)
        _ = SMBBackend.removeUser(path)
    }

    @Test func findsTheUsersOwnMountOfTheSameShare() {
        let output = """
        /dev/disk3s1 on / (apfs, local, journaled)
        //guest:@192.168.1.14/DRIVE1 on /Volumes/DRIVE1 (smbfs, nodev, nosuid, mounted by me)
        //admin@nas.local/Team%20Files on /Volumes/Team Files (smbfs, nodev, nosuid, mounted by me)
        """
        #expect(SMBBackend.existingMount(host: "192.168.1.14", share: "drive1", mountOutput: output) == "/Volumes/DRIVE1")
        #expect(SMBBackend.existingMount(host: "nas.local", share: "Team Files", mountOutput: output) == "/Volumes/Team Files")
        #expect(SMBBackend.existingMount(host: "192.168.1.14", share: "DRIVE2", mountOutput: output) == nil)
    }

    @Test func volumeSystemFoldersAreNeverSynced() {
        let matcher = ExcludeMatcher(patterns: [])
        #expect(matcher.isExcluded(relativePath: ".fseventsd/0000000001"))
        #expect(matcher.isExcludedComponent(".Spotlight-V100"))
        #expect(!matcher.isExcluded(relativePath: "projects/fseventsd.txt"))
    }

    @Test func watcherDropsEventsThatOnlyTouchIgnoredPaths() async throws {
        // A missing folder: no real FSEvents stream starts, so only the events sent here count.
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("absent-\(UUID().uuidString)")
        let fired = CounterBox()
        let watcher = FolderWatcher(path: root, debounceSeconds: 0.05, fallbackScanSeconds: 0) { fired.increment() }
        watcher.shouldIgnore = { $0.contains("/node_modules/") }
        watcher.start()
        defer { watcher.stop() }

        watcher.handleEvent(paths: [root.path + "/web/node_modules/a.js"])
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(fired.value == 0)

        watcher.handleEvent(paths: [root.path + "/web/node_modules/a.js", root.path + "/web/app.js"])
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(fired.value == 1)
    }
}
