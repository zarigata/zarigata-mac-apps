import Foundation

public struct ProcessResult: Sendable {
    public let status: Int32
    public let stdout: Data
    public let stderr: Data

    public init(status: Int32, stdout: Data, stderr: Data) {
        self.status = status
        self.stdout = stdout
        self.stderr = stderr
    }

    public var stdoutText: String { String(decoding: stdout, as: UTF8.self) }
    public var stderrText: String { String(decoding: stderr, as: UTF8.self) }
    public var succeeded: Bool { status == 0 }
}

private final class ProcessRunState: @unchecked Sendable {
    enum Interruption { case cancelled, timeout }

    let lock = NSLock()
    let readers = DispatchGroup()
    var stdout = Data()
    var stderr = Data()
    var exitStatus: Int32 = -1
    var interruption: Interruption?
    var continuation: CheckedContinuation<ProcessResult, Error>?
    var finished = false
    var timeoutItem: DispatchWorkItem?
    var cancelTimer: DispatchSourceTimer?

    func markInterrupted(_ reason: Interruption) {
        lock.lock()
        if interruption == nil { interruption = reason }
        lock.unlock()
    }

    func complete() {
        lock.lock()
        guard !finished, let cont = continuation else {
            lock.unlock()
            return
        }
        finished = true
        continuation = nil
        let reason = interruption
        timeoutItem?.cancel()
        cancelTimer?.cancel()
        let status = exitStatus
        let out = stdout
        let err = stderr
        lock.unlock()
        switch reason {
        case .cancelled:
            cont.resume(throwing: SyncCancelledError())
        case .timeout:
            cont.resume(throwing: ProcessRunnerError.timedOut)
        case nil:
            cont.resume(returning: ProcessResult(status: status, stdout: out, stderr: err))
        }
    }

    func fail(_ error: Error) {
        lock.lock()
        guard !finished, let cont = continuation else {
            lock.unlock()
            return
        }
        finished = true
        continuation = nil
        timeoutItem?.cancel()
        cancelTimer?.cancel()
        lock.unlock()
        cont.resume(throwing: error)
    }
}

private final class DataBox: @unchecked Sendable {
    var value = Data()
}

public enum ProcessRunnerError: Error, LocalizedError, Equatable, Sendable {
    case timedOut
    case launchFailed(String)

    public var errorDescription: String? {
        switch self {
        case .timedOut: return "Process timed out."
        case let .launchFailed(message): return "Failed to launch process: \(message)"
        }
    }
}

/// Runs subprocesses without blocking Swift concurrency threads.
public enum ProcessRunner {

    /// Runs a process to completion, capturing stdout/stderr. Optionally feeds stdin, enforces a
    /// timeout, and polls `cancelCheck` (terminating the process and throwing `SyncCancelledError`).
    public static func run(executable: String,
                           arguments: [String],
                           stdin: Data? = nil,
                           timeout: TimeInterval? = nil,
                           cancelCheck: (@Sendable () -> Bool)? = nil) async throws -> ProcessResult {
        let state = ProcessRunState()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments

        let outPipe = Pipe()
        let errPipe = Pipe()
        let inPipe: Pipe? = stdin != nil ? Pipe() : nil
        process.standardOutput = outPipe
        process.standardError = errPipe
        if let inPipe { process.standardInput = inPipe }

        // Drain pipes before the process launches so the child can never block on a full pipe.
        state.readers.enter()
        state.readers.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            state.lock.lock(); state.stdout.append(data); state.lock.unlock()
            state.readers.leave()
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let data = errPipe.fileHandleForReading.readDataToEndOfFile()
            state.lock.lock(); state.stderr.append(data); state.lock.unlock()
            state.readers.leave()
        }

        process.terminationHandler = { proc in
            state.lock.lock()
            state.exitStatus = proc.terminationStatus
            state.lock.unlock()
            // Wait for both pipe readers to reach EOF, then complete.
            DispatchQueue.global(qos: .userInitiated).async {
                state.readers.wait()
                state.complete()
            }
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<ProcessResult, Error>) in
                state.lock.lock()
                state.continuation = continuation
                state.lock.unlock()

                do {
                    try process.run()
                } catch {
                    try? outPipe.fileHandleForWriting.close()
                    try? errPipe.fileHandleForWriting.close()
                    try? inPipe?.fileHandleForWriting.close()
                    state.fail(ProcessRunnerError.launchFailed(error.localizedDescription))
                    return
                }

                if let stdin, let inPipe {
                    let handle = inPipe.fileHandleForWriting
                    DispatchQueue.global(qos: .userInitiated).async {
                        try? handle.write(contentsOf: stdin)
                        try? handle.close()
                    }
                }

                if let timeout, timeout > 0 {
                    let item = DispatchWorkItem {
                        state.markInterrupted(.timeout)
                        if process.isRunning { process.terminate() }
                    }
                    state.lock.lock(); state.timeoutItem = item; state.lock.unlock()
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: item)
                }

                if let cancelCheck {
                    let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
                    timer.schedule(deadline: .now() + 0.1, repeating: 0.1)
                    timer.setEventHandler {
                        if cancelCheck() {
                            state.markInterrupted(.cancelled)
                            if process.isRunning { process.terminate() }
                            timer.cancel()
                        }
                    }
                    state.lock.lock(); state.cancelTimer = timer; state.lock.unlock()
                    timer.resume()
                }
            }
        } onCancel: {
            state.markInterrupted(.cancelled)
            if process.isRunning { process.terminate() }
        }
    }

    /// Synchronous helper with a hard deadline for small commands (e.g. `partialSize` over SSH).
    public static func runSyncTimed(executable: String, arguments: [String], timeout: TimeInterval) -> ProcessResult? {
        guard FileManager.default.isExecutableFile(atPath: executable) else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }
        let done = DispatchSemaphore(value: 0)
        let outBox = DataBox()
        let errBox = DataBox()
        DispatchQueue.global(qos: .userInitiated).async {
            outBox.value = outPipe.fileHandleForReading.readDataToEndOfFile()
            done.signal()
        }
        DispatchQueue.global(qos: .userInitiated).async {
            errBox.value = errPipe.fileHandleForReading.readDataToEndOfFile()
        }
        if done.wait(timeout: .now() + timeout) == .timedOut {
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
            return nil
        }
        process.waitUntilExit()
        return ProcessResult(status: process.terminationStatus, stdout: outBox.value, stderr: errBox.value)
    }

    /// Synchronous helper for tiny, fast commands (e.g. reading `/sbin/mount`).
    public static func runSync(executable: String, arguments: [String]) -> ProcessResult? {
        guard FileManager.default.isExecutableFile(atPath: executable) else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let outPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }
        let out = outPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return ProcessResult(status: process.terminationStatus, stdout: out, stderr: Data())
    }
}
