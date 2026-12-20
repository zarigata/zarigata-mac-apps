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
}
