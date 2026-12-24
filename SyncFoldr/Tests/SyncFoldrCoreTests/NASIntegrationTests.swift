import Foundation
import Testing
@testable import SyncFoldrCore

/// Live backup against a real SMB share. Opt-in:
/// `SYNCFOLDR_NAS=host/share[/user] swift test --filter NAS` (guest when no user and no Keychain password).
@Suite("NAS integration")
@MainActor
struct NASIntegrationTests {
    static let target = ProcessInfo.processInfo.environment["SYNCFOLDR_NAS"]

    @Test(.enabled(if: target != nil)) func backupOverSMB() async throws {
        let parts = try #require(Self.target).split(separator: "/").map(String.init)
        let sub = "syncfoldr-test-\(UUID().uuidString.prefix(8))"
        let config = SMBConfig(host: parts[0], share: parts[1],
                               username: parts.count > 2 ? parts[2] : "guest", subpath: sub)
        let f = CoordinatorFixture(name: "nas")
        defer { f.cleanup() }

        try TestUtils.write("from mac", to: f.src("a.txt"))
        try TestUtils.write(String(repeating: "x", count: 3_000_000), to: f.src("big/blob.bin"))
        let job = SyncJob(name: "NAS", sourcePath: f.sourceDir.path,
                          destination: Destination(kind: .smb, smb: config),
                          options: JobOptions(pullDestinationEdits: true))
        try f.store.upsert(job)
        await f.runAndWait(job)

        // Inspect and edit the remote side through our own backend mount.
        let remote = SMBBackend(config: config, baseDirectory: f.root)
        try await remote.connect()
        let names = try await remote.listTree().filter { !$0.isDirectory }.map(\.relativePath).sorted()
        #expect(names == ["a.txt", "big/blob.bin"])
        let remoteRoot = remote.activeMountPoint.appendingPathComponent(sub)
        try TestUtils.write("from nas", to: remoteRoot.appendingPathComponent("b.txt"))
        await remote.disconnect()

        try FileManager.default.removeItem(at: f.src("a.txt"))
        await f.runAndWait(job)
        #expect(TestUtils.read(f.src("b.txt")) == "from nas")

        try await remote.connect()
        let after = try await remote.listTree().filter { !$0.isDirectory }.map(\.relativePath).sorted()
        #expect(after == ["a.txt", "b.txt", "big/blob.bin"])  // deleted on the Mac, kept on the NAS
        try? FileManager.default.removeItem(at: remoteRoot)
        await remote.disconnect()
    }
}
