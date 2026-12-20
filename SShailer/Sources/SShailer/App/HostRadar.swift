import Core
import Foundation
import Network

/// Host Radar: opens a TCP connection to every saved host's SSH port in the background and keeps
/// the last latency, so the sidebar shows which hosts answer before the user connects. Off by default.
@MainActor
@Observable
final class HostRadar {
    struct Result {
        let reachable: Bool
        let latencyMS: Int?
    }

    private(set) var results: [UUID: Result] = [:]
    private var task: Task<Void, Never>?

    /// Probes `hosts` every `interval` seconds until the next call; `enabled` false stops it.
    func apply(hosts: [HostProfile], enabled: Bool, interval: TimeInterval = 30) {
        task?.cancel()
        task = nil
        let ids = Set(hosts.map(\.id))
        results = results.filter { ids.contains($0.key) }
        guard enabled, !hosts.isEmpty else { return }
        task = Task {
            while !Task.isCancelled {
                let probes = await withTaskGroup(of: (UUID, Result).self) { group in
                    for host in hosts { group.addTask { (host.id, await Self.probe(host)) } }
                    var collected: [(UUID, Result)] = []
                    for await probe in group { collected.append(probe) }
                    return collected
                }
                guard !Task.isCancelled else { return }
                for (id, result) in probes { results[id] = result }
                try? await Task.sleep(for: .seconds(interval))
            }
        }
    }

    /// Time until the TCP connection is established (3 s timeout); no SSH bytes are exchanged.
    static func probe(_ host: HostProfile, timeout: TimeInterval = 3) async -> Result {
        let port = NWEndpoint.Port(rawValue: UInt16(clamping: host.port)) ?? 22
        let tcp = NWConnection(host: NWEndpoint.Host(host.hostname), port: port, using: .tcp)
        let clock = Stopwatch()
        let once = Once()
        return await withCheckedContinuation { (continuation: CheckedContinuation<Result, Never>) in
            let queue = DispatchQueue(label: "com.sshailer.radar")
            once.continuation = continuation
            tcp.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    once.fire(Result(reachable: true, latencyMS: Int(clock.elapsed * 1000)))
                    tcp.cancel()
                case .failed, .waiting:
                    once.fire(Result(reachable: false, latencyMS: nil))
                    tcp.cancel()
                default: break
                }
            }
            queue.asyncAfter(deadline: .now() + timeout) {
                once.fire(Result(reachable: false, latencyMS: nil))
                tcp.cancel()
            }
            tcp.start(queue: queue)
        }
    }

    /// Resumes the continuation once, whichever of the two paths comes first.
    private final class Once: @unchecked Sendable {
        var continuation: CheckedContinuation<Result, Never>?
        private let lock = NSLock()

        func fire(_ result: Result) {
            lock.lock()
            let pending = continuation
            continuation = nil
            lock.unlock()
            pending?.resume(returning: result)
        }
    }

    private final class Stopwatch: @unchecked Sendable {
        private let start = Date()
        var elapsed: TimeInterval { Date().timeIntervalSince(start) }
    }
}
