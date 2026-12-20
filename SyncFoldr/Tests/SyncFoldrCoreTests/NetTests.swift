import Foundation
import Testing
@testable import SyncFoldrCore

@Suite("AdaptiveTuning")
struct AdaptiveTuningTests {

    @Test func clampingRanges() {
        #expect(AdaptiveTuning.clampConcurrency(-3) == 1)
        #expect(AdaptiveTuning.clampConcurrency(0) == 1)
        #expect(AdaptiveTuning.clampConcurrency(100) == 8)
        #expect(AdaptiveTuning.clampConcurrency(4) == 4)

        let minChunk = 256 * 1024
        let maxChunk = 8 * 1024 * 1024
        let oneMiB = 1024 * 1024
        #expect(AdaptiveTuning.clampChunkBytes(0) == minChunk)
        #expect(AdaptiveTuning.clampChunkBytes(100 * 1024 * 1024) == maxChunk)
        #expect(AdaptiveTuning.clampChunkBytes(oneMiB) == oneMiB)
        #expect(AdaptiveTuning.clampChunkBytes(Int64(300_000)) == minChunk)
    }

    @Test func allLinkClassesStayInRange() {
        for linkClass in [LinkClass.localSSD, .localHDD, .smbLAN, .sftp, .slow, .unknown] {
            let t = AdaptiveTuning.tuning(for: linkClass)
            #expect(t.concurrency >= 1, "\(linkClass)")
            #expect(t.concurrency <= 8, "\(linkClass)")
            #expect(t.chunkBytes >= 256 * 1024, "\(linkClass)")
            #expect(t.chunkBytes <= 8 * 1024 * 1024, "\(linkClass)")
            #expect(t.chunkBytes % 1024 == 0)
        }
    }

    @Test func recommendationsByClass() {
        let fourMiB = 4 * 1024 * 1024
        let oneMiB = 1024 * 1024
        let halfMiB = 512 * 1024
        let quarterMiB = 256 * 1024
        #expect(AdaptiveTuning.recommendation(for: .localSSD).chunkBytes == fourMiB)
        #expect(AdaptiveTuning.recommendation(for: .localSSD).concurrency == 6)
        #expect(AdaptiveTuning.recommendation(for: .localHDD).concurrency == 2)
        #expect(AdaptiveTuning.recommendation(for: .localHDD).chunkBytes == oneMiB)
        #expect(AdaptiveTuning.recommendation(for: .smbLAN).concurrency == 4)
        #expect(AdaptiveTuning.recommendation(for: .sftp).chunkBytes == halfMiB)
        #expect(AdaptiveTuning.recommendation(for: .slow).concurrency == 1)
        #expect(AdaptiveTuning.recommendation(for: .slow).chunkBytes == quarterMiB)
    }

    @Test func classifyLocalSSDvsHDD() {
        #expect(AdaptiveTuning.classify(backendKind: .local, measuredWriteMBps: 500,
                                        measuredReadMBps: 600, latencyMs: 0.5) == .localSSD)
        #expect(AdaptiveTuning.classify(backendKind: .local, measuredWriteMBps: 90,
                                        measuredReadMBps: 100, latencyMs: 4) == .localHDD)
        #expect(AdaptiveTuning.classify(backendKind: .local, measuredWriteMBps: 2,
                                        measuredReadMBps: 5, latencyMs: 10) == .slow)
    }

    @Test func classifySMBAndSFTP() {
        #expect(AdaptiveTuning.classify(backendKind: .smb, measuredWriteMBps: 80,
                                        measuredReadMBps: 90, latencyMs: 5, linkSpeedMbps: 1000) == .smbLAN)
        #expect(AdaptiveTuning.classify(backendKind: .smb, measuredWriteMBps: 80,
                                        measuredReadMBps: 90, latencyMs: 5, linkSpeedMbps: 100) == .smbLAN)
        #expect(AdaptiveTuning.classify(backendKind: .smb, measuredWriteMBps: 80,
                                        measuredReadMBps: 90, latencyMs: 30, linkSpeedMbps: 100) == .slow)
        #expect(AdaptiveTuning.classify(backendKind: .smb, measuredWriteMBps: 3,
                                        measuredReadMBps: 5, latencyMs: 10) == .slow)
        #expect(AdaptiveTuning.classify(backendKind: .sftp, measuredWriteMBps: 50,
                                        measuredReadMBps: 60, latencyMs: 20) == .sftp)
        #expect(AdaptiveTuning.classify(backendKind: .sftp, measuredWriteMBps: 50,
                                        measuredReadMBps: 60, latencyMs: 200) == .slow)
        #expect(AdaptiveTuning.classify(backendKind: .sftp, measuredWriteMBps: 2,
                                        measuredReadMBps: 3, latencyMs: 20) == .slow)
    }

    @Test func slowOverrideInTuning() {
        let expectedChunk = 256 * 1024
        let t = AdaptiveTuning.tuning(for: .localSSD, measuredWriteMBps: 3, latencyMs: 1)
        #expect(t.concurrency == 1)
        #expect(t.chunkBytes == expectedChunk)
        let t2 = AdaptiveTuning.tuning(for: .localSSD, measuredWriteMBps: 500, latencyMs: 200)
        #expect(t2.concurrency == 1)
        #expect(t2.chunkBytes == expectedChunk)
    }
}

@Suite("LinkProfiler")
struct LinkProfilerTests {

    @Test func interfacesAreEnumerated() {
        let interfaces = LinkProfiler.interfaces()
        for iface in interfaces {
            #expect(!iface.name.isEmpty)
            if let speed = iface.speedMbps {
                #expect(speed >= 0)
            }
        }
    }

    @Test func profileLocalBackend() async throws {
        let root = TestUtils.makeTempDir("profile")
        let backend = LocalBackend(root: root)
        try await backend.connect()
        let profile = await LinkProfiler.profile(backend: backend, destinationKind: .local, probeBytes: 256 * 1024)
        let unwrapped = try #require(profile)
        #expect(unwrapped.backendKind == .local)
        #expect(unwrapped.recommendedConcurrency >= 1)
        #expect(unwrapped.recommendedConcurrency <= 8)
        #expect(unwrapped.recommendedChunkBytes >= 256 * 1024)
        #expect(unwrapped.recommendedChunkBytes <= 8 * 1024 * 1024)
        #expect(unwrapped.freeBytes > 0)
        #expect(unwrapped.totalBytes > 0)
        #expect(unwrapped.measuredWriteMBps >= 0)
        #expect(unwrapped.measuredReadMBps >= 0)
        #expect(unwrapped.latencyMs >= 0)
        // Probe artifacts are cleaned up.
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(".syncfoldr-probe").path))
        await backend.disconnect()
        try? FileManager.default.removeItem(at: root)
    }

    @Test func profileFailureReturnsNilWithoutCrashing() async {
        // Backend not connected -> operations fail; profiler must not crash and returns nil.
        let root = TestUtils.makeTempDir("profile-fail")
        defer { try? FileManager.default.removeItem(at: root) }
        let backend = LocalBackend(root: root)
        let profile = await LinkProfiler.profile(backend: backend, destinationKind: .local, probeBytes: 64 * 1024)
        #expect(profile == nil)
    }
}

@Suite("SMBShares")
struct SMBSharesTests {
    @Test func parsesSmbutilViewSkippingPipesAndAdminShares() {
        let output = """
        Share                                           Type    Comments
        -------------------------------
        IPC$                                            Pipe    IPC Service (Seagate BlackArmor NAS)
        DRIVE2                                          Disk    DRIVE 2 - 2TB
        Team Files                                      Disk
        ADMIN$                                          Disk    Remote admin
        DRIVE1                                          Disk    DRIVE 1 - RAID1 1TB

        3 shares listed
        """
        #expect(SMBShares.parse(output) == ["DRIVE2", "Team Files", "DRIVE1"])
        #expect(SMBShares.parse("") == [])
    }
}
