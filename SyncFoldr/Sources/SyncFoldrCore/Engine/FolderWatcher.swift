import Foundation
import CoreServices

/// Watches a folder with FSEvents (latency ~0.3 s), debounces bursts, and runs a fallback
/// timer so changes missed by FSEvents are still picked up. `onChange` is invoked on a
/// background queue.
public final class FolderWatcher {
    public let path: URL
    public let debounceSeconds: Double
    public let fallbackScanSeconds: Double
    public var onChange: (@Sendable () -> Void)?
    /// Runs for the fallback timer instead of onChange when set.
    public var onFallback: (@Sendable () -> Void)?
    /// Returns true for a changed absolute path that should not trigger a sync (excluded folders,
    /// `.fseventsd`). An event batch where every path is ignored is dropped.
    public var shouldIgnore: (@Sendable (String) -> Bool)?

    private let queue = DispatchQueue(label: "com.syncfoldr.folderwatcher", qos: .utility)
    private var stream: FSEventStreamRef?
    private var debounceItem: DispatchWorkItem?
    private var fallbackTimer: DispatchSourceTimer?
    private var started = false

    public init(path: URL,
                debounceSeconds: Double = 2.0,
                fallbackScanSeconds: Double = 300,
                onChange: (@Sendable () -> Void)? = nil) {
        self.path = path.standardizedFileURL
        self.debounceSeconds = max(0.05, debounceSeconds)
        self.fallbackScanSeconds = fallbackScanSeconds
        self.onChange = onChange
    }

    deinit {
        stop()
    }

    public var isRunning: Bool {
        queue.sync { started }
    }

    public func start() {
        queue.sync {
            guard !started else { return }
            started = true
            startFSEventsLocked()
            startFallbackTimerLocked()
        }
    }

    public func stop() {
        queue.sync {
            guard started else { return }
            started = false
            debounceItem?.cancel()
            debounceItem = nil
            fallbackTimer?.cancel()
            fallbackTimer = nil
            if let stream {
                FSEventStreamStop(stream)
                FSEventStreamInvalidate(stream)
                FSEventStreamRelease(stream)
                self.stream = nil
            }
        }
    }

    // MARK: - Internal (queue-synchronized)

    private func startFSEventsLocked() {
        let pathString = path.path
        guard FileManager.default.fileExists(atPath: pathString) else { return }

        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )
        let paths = [pathString] as CFArray
        let flags = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer |
                           kFSEventStreamCreateFlagUseCFTypes)
        let callback: FSEventStreamCallback = { _, info, count, eventPaths, eventFlags, _ in
            guard let info else { return }
            let watcher = Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue()
            let paths = (Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue() as? [String]) ?? []
            // Lost events: anything may have changed.
            let rescan = (0..<count).contains { eventFlags[$0] & UInt32(kFSEventStreamEventFlagMustScanSubDirs) != 0 }
            watcher.handleEvent(paths: rescan ? [] : paths)
        }
        guard let newStream = FSEventStreamCreate(
            kCFAllocatorDefault,
            callback,
            &context,
            paths,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.3,
            flags
        ) else { return }
        FSEventStreamSetDispatchQueue(newStream, queue)
        if FSEventStreamStart(newStream) {
            stream = newStream
        } else {
            FSEventStreamInvalidate(newStream)
            FSEventStreamRelease(newStream)
        }
    }

    private func startFallbackTimerLocked() {
        guard fallbackScanSeconds > 0 else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + fallbackScanSeconds, repeating: fallbackScanSeconds)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            if let onFallback = self.onFallback {
                DispatchQueue.global(qos: .utility).async { onFallback() }
            } else {
                self.fireChange()
            }
        }
        timer.resume()
        fallbackTimer = timer
    }

    /// Called on `queue` when FSEvents reports a change. Empty `paths` means "unknown: sync".
    func handleEvent(paths: [String] = []) {
        if !paths.isEmpty, let shouldIgnore, paths.allSatisfy(shouldIgnore) { return }
        queue.async { [weak self] in
            guard let self, self.started else { return }
            self.scheduleDebouncedLocked()
        }
    }

    private func scheduleDebouncedLocked() {
        debounceItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.fireChange()
        }
        debounceItem = item
        queue.asyncAfter(deadline: .now() + debounceSeconds, execute: item)
    }

    /// Invokes `onChange` on a background queue. Callable directly for tests.
    public func fireChange() {
        guard let callback = onChange else { return }
        DispatchQueue.global(qos: .utility).async {
            callback()
        }
    }
}
