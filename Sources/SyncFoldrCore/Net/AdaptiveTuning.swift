import Foundation

/// Pure mapping from measured link characteristics to transfer tuning parameters.
public enum AdaptiveTuning {
    public static let minConcurrency = 1
    public static let maxConcurrency = 8
    public static let minChunkBytes = 256 * 1024          // 256 KiB
    public static let maxChunkBytes = 8 * 1024 * 1024     // 8 MiB

    public static let slowThroughputMBps = 5.0
    public static let slowLatencyMs = 150.0

    /// Clamps a requested worker count into 1...8.
    public static func clampConcurrency(_ value: Int) -> Int {
        min(max(value, minConcurrency), maxConcurrency)
    }

    /// Clamps a requested chunk size into 256 KiB...8 MiB.
    public static func clampChunkBytes(_ value: Int) -> Int {
        min(max(value, minChunkBytes), maxChunkBytes)
    }

    /// Clamps a chunk size and rounds it down to a whole multiple of 256 KiB.
    public static func clampChunkBytes(_ value: Int64) -> Int {
        let step = Int64(minChunkBytes)
        let clamped = min(max(value, step), Int64(maxChunkBytes))
        return Int((clamped / step) * step)
    }

    /// Maps a measured link to a `LinkClass`.
    public static func classify(backendKind: DestinationKind,
                                 measuredWriteMBps: Double,
                                 measuredReadMBps: Double,
                                 latencyMs: Double,
                                 linkSpeedMbps: Double? = nil) -> LinkClass {
        switch backendKind {
        case .sftp:
            if measuredWriteMBps < slowThroughputMBps || latencyMs > slowLatencyMs {
                return .slow
            }
            return .sftp
        case .smb:
            if measuredWriteMBps < slowThroughputMBps || latencyMs > slowLatencyMs {
                return .slow
            }
            // A 10/100 or very low reported link speed behaves like a slow link.
            if let speed = linkSpeedMbps, speed > 0, speed <= 100, latencyMs > 20 {
                return .slow
            }
            return .smbLAN
        case .local:
            if measuredWriteMBps < slowThroughputMBps || latencyMs > slowLatencyMs {
                return .slow
            }
            let throughput = max(measuredWriteMBps, measuredReadMBps)
            // SSDs typically exceed ~180 MB/s; spinning disks and external USB drives fall below.
            if throughput >= 180 || latencyMs < 1.5 {
                return .localSSD
            }
            return .localHDD
        }
    }

    /// Recommended worker count and chunk size for a link class.
    public static func recommendation(for linkClass: LinkClass) -> (concurrency: Int, chunkBytes: Int) {
        switch linkClass {
        case .localSSD:
            return (6, 4 * 1024 * 1024)
        case .localHDD:
            return (2, 1024 * 1024)
        case .smbLAN:
            return (4, 2 * 1024 * 1024)
        case .sftp:
            return (3, 512 * 1024)
        case .slow:
            return (1, 256 * 1024)
        case .unknown:
            return (2, 512 * 1024)
        }
    }

    /// Computes tuning values, clamping inputs into supported ranges.
    public static func tuning(for linkClass: LinkClass,
                              measuredWriteMBps: Double = 0,
                              latencyMs: Double = 0) -> (concurrency: Int, chunkBytes: Int) {
        if linkClass == .slow || (measuredWriteMBps > 0 && measuredWriteMBps < slowThroughputMBps) || latencyMs > slowLatencyMs {
            return (clampConcurrency(1), clampChunkBytes(minChunkBytes))
        }
        let base = recommendation(for: linkClass)
        return (clampConcurrency(base.concurrency), clampChunkBytes(base.chunkBytes))
    }
}
