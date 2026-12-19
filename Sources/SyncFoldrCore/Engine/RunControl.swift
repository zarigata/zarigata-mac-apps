import Foundation

/// Thread-safe cooperative pause/resume/cancel gate shared between the coordinator,
/// transfer workers, and backend chunk loops.
public final class RunControl: @unchecked Sendable {
    public enum State: Sendable { case running, paused, cancelled }

    private let lock = NSLock()
    private var _state: State = .running
    private var waiters: [CheckedContinuation<Void, Never>] = []

    public init() {}

    public var currentState: State {
        lock.lock(); defer { lock.unlock() }
        return _state
    }

    public var isCancelled: Bool { currentState == .cancelled }
    public var isPaused: Bool { currentState == .paused }

    /// Synchronous check used by backend chunk loops: true when the transfer should stop
    /// (paused or cancelled) so partial files stay resumable.
    public func shouldInterrupt() -> Bool {
        lock.lock(); defer { lock.unlock() }
        return _state != .running
    }

    public func pause() {
        lock.lock()
        if _state == .running { _state = .paused }
        lock.unlock()
    }

    public func resume() {
        lock.lock()
        guard _state == .paused else { lock.unlock(); return }
        _state = .running
        let pending = waiters
        waiters.removeAll()
        lock.unlock()
        for continuation in pending { continuation.resume() }
    }

    public func cancel() {
        lock.lock()
        _state = .cancelled
        let pending = waiters
        waiters.removeAll()
        lock.unlock()
        for continuation in pending { continuation.resume() }
    }

    /// Called from a synchronous helper so NSLock is never used directly in an async context.
    private func register(_ continuation: CheckedContinuation<Void, Never>) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if _state == .paused {
            waiters.append(continuation)
            return true
        }
        return false
    }

    /// Returns when running; waits while paused; throws `SyncCancelledError` when cancelled.
    public func checkpoint() async throws {
        while true {
            switch currentState {
            case .running:
                return
            case .cancelled:
                throw SyncCancelledError(reason: "Cancelled")
            case .paused:
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    if !register(continuation) {
                        continuation.resume()
                    }
                }
            }
        }
    }
}
