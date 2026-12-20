import Foundation
import Darwin
import SystemConfiguration

/// Small, failure-tolerant link profiler: interface lookup via `getifaddrs`, latency and
/// throughput benchmarks through the backend, disk space, then derives a `LinkProfile`.
public enum LinkProfiler {
    public static let defaultProbeBytes = 4 * 1024 * 1024   // 4 MiB write + read benchmark
    public static let smallLatencyProbeBytes = 16 * 1024    // 16 KiB round-trip
    public static let probeDirectoryName = ".syncfoldr-probe"

    // MARK: - Interface info

    public struct InterfaceInfo: Sendable, Equatable {
        public let name: String
        public let speedMbps: Double?

        public init(name: String, speedMbps: Double?) {
            self.name = name
            self.speedMbps = speedMbps
        }
    }

    /// Enumerates up, non-loopback interfaces with AF_LINK baudrate converted to Mbps.
    public static func interfaces() -> [InterfaceInfo] {
        var results: [InterfaceInfo] = []
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr else { return results }
        defer { freeifaddrs(ifaddrPtr) }

        var seen = Set<String>()
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            defer { cursor = current.pointee.ifa_next }
            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            guard isUp, !isLoopback, let addr = current.pointee.ifa_addr else { continue }
            guard addr.pointee.sa_family == UInt8(AF_LINK) else { continue }
            let name = String(cString: current.pointee.ifa_name)
            if seen.contains(name) { continue }
            seen.insert(name)

            var speedMbps: Double?
            if let data = current.pointee.ifa_data {
                let linkData = data.assumingMemoryBound(to: if_data.self)
                let baudrate = UInt64(linkData.pointee.ifi_baudrate)
                if baudrate > 0 {
                    speedMbps = Double(baudrate) / 1_000_000.0
                }
            }
            results.append(InterfaceInfo(name: name, speedMbps: speedMbps))
        }
        return results
    }

    /// Best active interface: prefers Wi-Fi/Ethernet with a known baudrate; falls back to any active one.
    public static func primaryInterface() -> InterfaceInfo? {
        let all = interfaces()
        guard !all.isEmpty else { return nil }
        if let withSpeed = all.first(where: { $0.speedMbps != nil }) {
            return withSpeed
        }
        return all.first
    }

    // MARK: - Profiling

    /// Measures the link to the destination through `backend`. Returns nil on failure (never crashes).
    public static func profile(backend: SyncBackend,
                               destinationKind: DestinationKind,
                               probeBytes: Int = defaultProbeBytes) async -> LinkProfile? {
        let started = Date()
        let probeBytes = max(64 * 1024, min(probeBytes, 16 * 1024 * 1024))

        // Disk space (best effort; a failure here does not abort profiling).
        var freeBytes: Int64 = 0
        var totalBytes: Int64 = 0
        if let space = try? await backend.diskSpace() {
            freeBytes = space.freeBytes
            totalBytes = space.totalBytes
        }

        let probeName = ".\(UUID().uuidString.lowercased())"
        let probeDir = probeDirectoryName
        let relativeProbe = "\(probeDir)/\(probeName)"

        // 1. Latency: tiny write + read round-trip on the backend.
        var latencyMs: Double = 0
        do {
            let payload = Data(repeating: 0x53, count: 1024)
            let localProbe = FileManager.default.temporaryDirectory
                .appendingPathComponent("syncfoldr-latency-\(UUID().uuidString)")
            try payload.write(to: localProbe)
            defer { try? FileManager.default.removeItem(at: localProbe) }

            let t0 = Date()
            try await backend.upload(localProbe, to: relativeProbe, resumeOffset: 0) { _ in }
            try await backend.commitPartial(relativeProbe)
            let tempRead = FileManager.default.temporaryDirectory
                .appendingPathComponent("syncfoldr-latency-read-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: tempRead) }
            _ = try await backend.sha256(of: relativeProbe)
            _ = tempRead
            latencyMs = Date().timeIntervalSince(t0) * 1000.0 / 2.0
        } catch {
            // Latency probing failed; the benchmark below decides whether the link is usable at all.
            latencyMs = Date().timeIntervalSince(started) * 1000.0
        }

        // 2. Write benchmark: sequential write of `probeBytes` with fsync, timed.
        var writeMBps: Double = 0
        var readMBps: Double = 0
        let localBenchFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("syncfoldr-bench-\(UUID().uuidString)")
        do {
            let chunkSize = 256 * 1024
            let data = Data(repeating: 0x41, count: chunkSize)
            FileManager.default.createFile(atPath: localBenchFile.path, contents: nil)
            let handle = try FileHandle(forWritingTo: localBenchFile)
            var remaining = probeBytes
            while remaining > 0 {
                let n = min(chunkSize, remaining)
                try handle.write(contentsOf: data.prefix(n))
                remaining -= n
            }
            try FSUtility.fsyncDescriptor(handle.fileDescriptor)
            try handle.close()
        } catch {
            try? FileManager.default.removeItem(at: localBenchFile)
            return nil
        }
        defer { try? FileManager.default.removeItem(at: localBenchFile) }

        let benchRelative = benchProbeRelativeName(probeDir: probeDir, probeName: probeName)
        do {
            let t0 = Date()
            try await backend.upload(localBenchFile, to: benchRelative, resumeOffset: 0) { _ in }
            try await backend.commitPartial(benchRelative)
            let elapsed = max(Date().timeIntervalSince(t0), 0.0001)
            writeMBps = (Double(probeBytes) / (1024 * 1024)) / elapsed

            let readTemp = FileManager.default.temporaryDirectory
                .appendingPathComponent("syncfoldr-bench-read-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: readTemp) }

            let t1 = Date()
            try await backend.download(benchRelative, to: readTemp, resumeOffset: 0) { _ in }
            let readElapsed = max(Date().timeIntervalSince(t1), 0.0001)
            readMBps = (Double(probeBytes) / (1024 * 1024)) / readElapsed
        } catch {
            // The backend could not be written to (e.g. not connected / no permission): profiling failed.
            try? await backend.removeItem(relativeProbe)
            try? await backend.removeItem(benchRelative)
            try? await backend.removeDirectory(probeDir)
            return nil
        }

        // Cleanup probe artifacts (best effort).
        try? await backend.removeItem(relativeProbe)
        try? await backend.removeItem(benchRelative)
        try? await backend.removeDirectory(probeDir)

        let iface = primaryInterface()
        let linkClass = AdaptiveTuning.classify(
            backendKind: destinationKind,
            measuredWriteMBps: writeMBps,
            measuredReadMBps: readMBps,
            latencyMs: latencyMs,
            linkSpeedMbps: iface?.speedMbps
        )
        let tuning = AdaptiveTuning.tuning(for: linkClass, measuredWriteMBps: writeMBps, latencyMs: latencyMs)

        return LinkProfile(
            backendKind: destinationKind,
            interfaceName: iface?.name,
            linkSpeedMbps: iface?.speedMbps,
            measuredWriteMBps: writeMBps,
            measuredReadMBps: readMBps,
            latencyMs: latencyMs,
            freeBytes: freeBytes,
            totalBytes: totalBytes,
            recommendedConcurrency: tuning.concurrency,
            recommendedChunkBytes: tuning.chunkBytes,
            linkClass: linkClass,
            capturedAt: Date()
        )
    }

    private static func benchProbeRelativeName(probeDir: String, probeName: String) -> String {
        "\(probeDir)/bench-\(probeName)"
    }

    /// Round-trip latency in milliseconds using a tiny file on the backend.
    public static func measureLatency(backend: SyncBackend) async -> Double? {
        let relativeProbe = "\(probeDirectoryName)/latency-\(UUID().uuidString.lowercased())"
        let localProbe = FileManager.default.temporaryDirectory
            .appendingPathComponent("syncfoldr-lat-\(UUID().uuidString)")
        do {
            try Data(repeating: 0x53, count: 1024).write(to: localProbe)
            defer { try? FileManager.default.removeItem(at: localProbe) }
            let t0 = Date()
            try await backend.upload(localProbe, to: relativeProbe, resumeOffset: 0) { _ in }
            try await backend.commitPartial(relativeProbe)
            _ = try await backend.sha256(of: relativeProbe)
            let elapsed = Date().timeIntervalSince(t0) * 1000.0
            try? await backend.removeItem(relativeProbe)
            return elapsed / 2.0
        } catch {
            try? FileManager.default.removeItem(at: localProbe)
            return nil
        }
    }
}
