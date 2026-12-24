import Foundation
import Combine

/// Orchestrates scans, planning, conflict resolution, verified transfers, deletions,
/// manifest persistence, logging, link profiling and folder watching.
@MainActor
public final class SyncCoordinator: ObservableObject {
    public static let shared = SyncCoordinator()

    @Published public private(set) var progressByJob: [UUID: TransferProgress] = [:]
    @Published public private(set) var plansByJob: [UUID: SyncPlan] = [:]
    @Published public private(set) var conflictsByJob: [UUID: [ConflictInfo]] = [:]
    @Published public private(set) var profilesByJob: [UUID: LinkProfile] = [:]
    @Published public private(set) var logsByJob: [UUID: [LogEntry]] = [:]
    @Published public private(set) var throughputSamplesByJob: [UUID: [ThroughputSample]] = [:]
    /// Entries seen so far while a preview or run walks the destination; nil when not scanning.
    @Published public private(set) var scanCountByJob: [UUID: Int] = [:]

    /// Files known to be on the destination, from the saved record.
    @Published public private(set) var safeByJob: [UUID: SafeTotals] = [:]

    public struct SafeTotals: Equatable, Sendable {
        public var files = 0
        public var bytes: Int64 = 0

        init(_ manifest: SyncManifest) {
            files = manifest.destination.count
            bytes = manifest.destination.values.reduce(0) { $0 + $1.size }
        }
    }

    public let store: JobStore

    private var activeRuns: [UUID: RunHandle] = [:]
    /// When the last run of each job ended and how long it took; paces fallback rescans.
    private var lastRunByJob: [UUID: (end: Date, duration: TimeInterval)] = [:]
    private var watchers: [UUID: FolderWatcher] = [:]

    private static let logLimit = 2000
    private static let sampleLimit = 120

    public init(store: JobStore = .shared) {
        self.store = store
    }

    // MARK: - Logging

    private func log(jobID: UUID, level: LogLevel, _ message: String) {
        let entry = LogEntry(date: Date(), level: level, message: message)
        var list = logsByJob[jobID] ?? []
        list.append(entry)
        if list.count > Self.logLimit {
            list.removeFirst(list.count - Self.logLimit)
        }
        logsByJob[jobID] = list
    }

    public func clearLogs(jobID: UUID) {
        logsByJob[jobID] = []
    }

    // MARK: - Run control

    public func isRunning(jobID: UUID) -> Bool {
        activeRuns[jobID] != nil
    }

    public func pause(jobID: UUID) {
        guard let handle = activeRuns[jobID] else { return }
        handle.control.pause()
        var current = progressByJob[jobID] ?? TransferProgress(jobID: jobID)
        current.phase = .paused
        current.message = "Paused"
        progressByJob[jobID] = current
        log(jobID: jobID, level: .warning, "Paused")
    }

    public func resume(jobID: UUID) {
        guard let handle = activeRuns[jobID] else { return }
        handle.control.resume()
        var current = progressByJob[jobID] ?? TransferProgress(jobID: jobID)
        current.phase = .transferring
        current.message = "Resumed"
        progressByJob[jobID] = current
        log(jobID: jobID, level: .info, "Resumed")
    }

    public func cancel(jobID: UUID) {
        guard let handle = activeRuns[jobID] else { return }
        handle.control.cancel()
        log(jobID: jobID, level: .warning, "Cancel requested")
    }

    /// Fills `safeByJob` from disk, so the app can say what is backed up before the first run.
    public func loadSafeTotals() async {
        let store = store
        for id in store.jobs.map(\.id) where safeByJob[id] == nil {
            let totals = await Task.detached { SafeTotals(store.loadManifest(for: id)) }.value
            if safeByJob[id] == nil { safeByJob[id] = totals }
        }
    }

    // MARK: - Plan preview

    /// Dry scan + plan only. Connects the backend (mounts SMB), never writes files.
    public func previewPlan(for job: SyncJob) async throws -> SyncPlan {
        try PathValidator.validate(sourcePath: job.sourcePath, destination: job.destination)
        let sourceURL = URL(fileURLWithPath: (job.sourcePath as NSString).expandingTildeInPath).standardizedFileURL
        let sourceEntries = try await LocalScanner.scanInBackground(root: sourceURL, excludedPatterns: job.options.excludedPatterns,
                                                                       progress: scanCounter(jobID: job.id)).entries
        let backend = try BackendFactory.make(for: job.destination)
        attachScanCounter(to: backend, jobID: job.id)
        defer { scanCountByJob[job.id] = nil }
        try await backend.connect()
        defer { disconnectInBackground(backend) }
        let destEntries = try await backend.listTree(excluding: job.options.excludedPatterns)
        let store = store
        let destinationPath = localDestinationPath(job.destination)
        let plan = await Task.detached {
            SyncPlanner.plan(
                jobID: job.id,
                source: sourceEntries,
                destination: destEntries,
                manifest: store.loadManifest(for: job.id),
                options: job.options,
                sourcePath: sourceURL.path,
                destinationPath: destinationPath
            )
        }.value
        plansByJob[job.id] = plan
        return plan
    }

    private func attachScanCounter(to backend: SyncBackend, jobID: UUID) {
        (backend as? CancellableTransferBackend)?.scanProgress = scanCounter(jobID: jobID)
    }

    /// Publishes a scan's running count, at most four times a second.
    private func scanCounter(jobID: UUID) -> @Sendable (Int) -> Void {
        let gate = ScanTickGate()
        return { [weak self] count in
            guard gate.shouldTick() else { return }
            Task { @MainActor [weak self] in self?.scanCountByJob[jobID] = count }
        }
    }

    // MARK: - Profiling

    /// Measures the link and stores it in profilesByJob. Returns nil on failure.
    public func profileLink(for job: SyncJob) async -> LinkProfile? {
        guard (try? PathValidator.validate(sourcePath: job.sourcePath, destination: job.destination)) != nil else {
            log(jobID: job.id, level: .warning, "Cannot profile link: invalid job paths.")
            return nil
        }
        var backend: SyncBackend?
        do {
            let made = try BackendFactory.make(for: job.destination)
            try await made.connect()
            backend = made
            let profile = await LinkProfiler.profile(backend: made, destinationKind: job.destination.kind)
            disconnectInBackground(made)
            guard let profile else {
                log(jobID: job.id, level: .warning, "Link profile failed: benchmark could not complete.")
                return nil
            }
            profilesByJob[job.id] = profile
            log(jobID: job.id, level: .info,
                "Link profiled: \(profile.linkClass.displayName), write \(String(format: "%.1f", profile.measuredWriteMBps)) MB/s, " +
                "latency \(String(format: "%.1f", profile.latencyMs)) ms, \(profile.recommendedConcurrency) workers")
            return profile
        } catch {
            if let backend { disconnectInBackground(backend) }
            log(jobID: job.id, level: .warning, "Link profile failed: \(error.localizedDescription)")
            return nil
        }
    }

    // MARK: - Full sync

    /// One backup run: measures the link, plans, copies with retries, records progress and logs.
    /// Usually trusts the saved record of the destination; `fullCheck` walks the destination instead.
    public func run(job: SyncJob, dryRun: Bool = false, fullCheck: Bool = false) async {
        guard !isRunning(jobID: job.id) else {
            log(jobID: job.id, level: .warning, "Sync already running; ignoring duplicate request.")
            return
        }

        let control = RunControl()
        activeRuns[job.id] = RunHandle(control: control)

        logsByJob[job.id] = []
        conflictsByJob.removeValue(forKey: job.id)
        throughputSamplesByJob[job.id] = []
        var progress = TransferProgress(jobID: job.id, phase: .scanning,
                                        message: dryRun ? "Planning…" : "Scanning…")
        progressByJob[job.id] = progress

        let startedAt = Date()
        defer {
            activeRuns.removeValue(forKey: job.id)
            scanCountByJob[job.id] = nil
            lastRunByJob[job.id] = (Date(), Date().timeIntervalSince(startedAt))
        }

        do {
            try PathValidator.validate(sourcePath: job.sourcePath, destination: job.destination)
        } catch {
            control.cancel()
            fail(jobID: job.id, error: error)
            return
        }

        let sourceURL = URL(fileURLWithPath: (job.sourcePath as NSString).expandingTildeInPath).standardizedFileURL

        // 1. Connect backend.
        let backend: SyncBackend
        do {
            let made = try BackendFactory.make(for: job.destination)
            if let cancellable = made as? CancellableTransferBackend {
                cancellable.cancellationCheck = { control.shouldInterrupt() }
                cancellable.scanShouldStop = { control.isCancelled }
            }
            attachScanCounter(to: made, jobID: job.id)
            try await made.connect()
            backend = made
        } catch {
            control.cancel()
            fail(jobID: job.id, error: error)
            return
        }
        defer { disconnectInBackground(backend) }
        log(jobID: job.id, level: .info, "Connected to \(job.destination.displayPath)")

        // 2. Profile the link (best effort; failure is a warning only).
        var profile: LinkProfile?
        // Once per session: the probe writes 4 MiB to the destination, too costly per run on a slow NAS.
        if !dryRun, let known = profilesByJob[job.id] {
            profile = known
        } else if !dryRun {
            if let measured = await LinkProfiler.profile(backend: backend, destinationKind: job.destination.kind) {
                profilesByJob[job.id] = measured
                profile = measured
                log(jobID: job.id, level: .info,
                    "Link: \(measured.linkClass.displayName), write \(String(format: "%.1f", measured.measuredWriteMBps)) MB/s, " +
                    "read \(String(format: "%.1f", measured.measuredReadMBps)) MB/s, " +
                    "latency \(String(format: "%.0f", measured.latencyMs)) ms")
            } else {
                log(jobID: job.id, level: .warning, "Link profiling failed; using defaults.")
            }
        }

        do {
            // 3. Scan both trees.
            progress.phase = .scanning
            progressByJob[job.id] = progress
            let (sourceEntries, unreadable) = try await LocalScanner.scanInBackground(
                root: sourceURL, excludedPatterns: job.options.excludedPatterns,
                shouldStop: { control.isCancelled }, progress: scanCounter(jobID: job.id))
            if !unreadable.isEmpty {
                log(jobID: job.id, level: .warning,
                    "\(unreadable.count) item(s) on this Mac could not be read, or share a name, and are not backed up: " +
                    unreadable.prefix(5).joined(separator: ", "))
            }
            let store = store
            let saved = await Task.detached { store.loadManifest(for: job.id) }.value
            var trustRecord = false
            if !fullCheck && !dryRun {
                trustRecord = await Self.recordIsTrustworthy(saved, options: job.options, backend: backend)
            }
            let destEntries = trustRecord
                ? saved.destination.values.map { FileEntry(relativePath: $0.relativePath, size: $0.size, modified: $0.modified) }
                : try await backend.listTree(excluding: job.options.excludedPatterns)
            scanCountByJob[job.id] = nil

            // 4. Plan.
            progress.phase = .planning
            progress.message = "Planning…"
            progressByJob[job.id] = progress
            let destinationPath = localDestinationPath(job.destination)
            let (plan, manifest) = try await Task.detached { [trustRecord] in
                let plan = SyncPlanner.plan(
                    jobID: job.id,
                    source: sourceEntries,
                    destination: destEntries,
                    manifest: saved,
                    options: job.options,
                    sourcePath: sourceURL.path,
                    destinationPath: destinationPath
                )
                var manifest = saved
                if !dryRun && !trustRecord {
                    // Saved before copying, so an interrupted run neither re-walks nor re-compares.
                    Self.recordUnchangedBaseline(source: sourceEntries, destination: destEntries,
                                                 manifest: &manifest, options: job.options)
                    manifest.lastFullScanAt = Date()
                    if plan.actions.isEmpty { manifest.lastSyncedAt = Date() }
                    try store.saveManifest(manifest, for: job.id)
                }
                return (plan, manifest)
            }.value
            safeByJob[job.id] = SafeTotals(manifest)
            plansByJob[job.id] = plan
            progress.totalFiles = plan.actions.count
            progress.totalBytes = plan.totalBytes
            progressByJob[job.id] = progress

            if let warning = plan.warning {
                log(jobID: job.id, level: .warning, warning)
            }
            log(jobID: job.id, level: .info,
                "Plan: \(plan.actions.count) action(s), \(ByteCountFormatter.string(fromByteCount: plan.totalBytes, countStyle: .file))")

            if dryRun {
                progress.phase = .completed
                progress.message = plan.actions.isEmpty ? "Everything is backed up." : "Plan ready: \(plan.actions.count) action(s)."
                progress.error = nil
                progressByJob[job.id] = progress
                log(jobID: job.id, level: .info, "Dry run complete (no files changed).")
                return
            }

            if plan.actions.isEmpty {
                markJobRun(job)
                progress.phase = .completed
                progress.completedFiles = 0
                progress.transferredBytes = 0
                progress.message = "Everything is backed up."
                progress.error = nil
                progressByJob[job.id] = progress
                log(jobID: job.id, level: .info, "Everything is backed up.")
                return
            }

            // 5. Execute.
            try await execute(plan: plan,
                               job: job,
                               jobSourceURL: sourceURL,
                               backend: backend,
                               manifest: manifest,
                               sourceEntries: sourceEntries,
                               destinationEntries: destEntries,
                               saveManifestAtEnd: !trustRecord,
                               profile: profile,
                               control: control,
                               progress: &progress)
        } catch {
            if control.isCancelled {
                finalizeCancelled(jobID: job.id, base: &progress)
            } else {
                fail(jobID: job.id, error: error)
            }
        }
    }

    // MARK: - Execution

    private func execute(plan: SyncPlan,
                         job: SyncJob,
                         jobSourceURL: URL,
                         backend: SyncBackend,
                         manifest: SyncManifest,
                         sourceEntries: [FileEntry],
                         destinationEntries: [FileEntry],
                         saveManifestAtEnd: Bool,
                         profile: LinkProfile?,
                         control: RunControl,
                         progress: inout TransferProgress) async throws {
        let jobID = job.id
        let sourceByPath = Dictionary(sourceEntries.map { ($0.relativePath, $0) }, uniquingKeysWith: { $1 })
        let destByPath = Dictionary(destinationEntries.map { ($0.relativePath, $0) }, uniquingKeysWith: { $1 })

        // Worker count from manual override or link profile (clamped 1...8).
        let workerCount: Int
        if let manual = job.options.maxConcurrency {
            workerCount = AdaptiveTuning.clampConcurrency(manual)
        } else if let profile {
            workerCount = AdaptiveTuning.clampConcurrency(profile.recommendedConcurrency)
        } else {
            workerCount = AdaptiveTuning.clampConcurrency(2)
        }

        // Compute conflict decisions up front so parallel workers never race on copy names.
        let runDate = Date()
        var usedConflictPaths = Set<String>()
        var conflictDecisions: [String: ConflictDecision] = [:]
        var existingPaths = Set(sourceByPath.keys).union(destByPath.keys)
        for action in plan.actions where action.kind == .conflict {
            guard let src = sourceByPath[action.relativePath], let dst = destByPath[action.relativePath] else { continue }
            let decision = ConflictResolver.decide(
                policy: job.options.conflictPolicy,
                relativePath: action.relativePath,
                sourceModified: src.modified,
                destinationModified: dst.modified,
                date: runDate,
                existingPaths: existingPaths.union(usedConflictPaths)
            )
            conflictDecisions[action.relativePath] = decision
            if let copy = decision.conflictCopyRelativePath {
                usedConflictPaths.insert(copy)
                existingPaths.insert(copy)
            }
        }

        let progressActor = TransferProgressAggregator(jobID: jobID, totalFiles: plan.actions.count,
                                                       totalBytes: plan.totalBytes)
        let worker = TransferWorker(backend: backend, sourceRoot: jobSourceURL, control: control,
                                    verifyChecksums: job.options.verifyChecksums)
        let manifestBox = ManifestBox(manifest: manifest,
                                      journal: AppPaths.manifestJournal(for: jobID, in: store.baseDirectory))
        let stamp = Trash.timestampString(runDate)
        let baseDirectory = store.baseDirectory

        progress.phase = .transferring
        progress.message = nil
        progress.transferStartedAt = Date()
        progressByJob[jobID] = progress

        // Throughput sampler: one 1 s sample per interval, capped at 120.
        let sampler = Task { @MainActor [weak self] in
            var lastBytes: Int64 = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { break }
                guard let self else { break }
                let snapshot = await progressActor.snapshot()
                let delta = max(0, snapshot.transferredBytes - lastBytes)
                lastBytes = snapshot.transferredBytes
                let rate = Double(delta)
                var samples = self.throughputSamplesByJob[jobID] ?? []
                samples.append(ThroughputSample(timestamp: Date(), bytesPerSecond: rate))
                if samples.count > Self.sampleLimit {
                    samples.removeFirst(samples.count - Self.sampleLimit)
                }
                self.throughputSamplesByJob[jobID] = samples
                if var current = self.progressByJob[jobID], current.phase == .transferring || current.phase == .verifying {
                    current.bytesPerSecond = rate
                    self.progressByJob[jobID] = current
                }
            }
        }

        // Aggregated progress publisher: 2 Hz, each update redraws the window.
        let publisher = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                if Task.isCancelled { break }
                guard let self else { break }
                let snapshot = await progressActor.snapshot()
                guard var current = self.progressByJob[jobID] else { continue }
                current.completedFiles = snapshot.completedFiles
                current.totalFiles = snapshot.totalFiles
                current.transferredBytes = snapshot.transferredBytes
                current.totalBytes = snapshot.totalBytes
                current.currentFile = snapshot.currentFile
                self.progressByJob[jobID] = current
            }
        }
        defer {
            sampler.cancel()
            publisher.cancel()
        }

        var pending = Self.sendOrder(plan.actions, sourceByPath: sourceByPath, now: runDate)
        var connectionLosses: [String: Int] = [:]
        var failedFiles: [String] = []
        var conflicts: [ConflictInfo] = []

        while !pending.isEmpty {
            if control.isCancelled { break }

            var nextIndex = 0
            var interrupted: [SyncAction] = []
            var lostConnection = false
            var fatal: Error?

            try await withThrowingTaskGroup(of: ActionOutcome.self) { group in
                func enqueueNext() -> Bool {
                    guard nextIndex < pending.count, !control.shouldInterrupt(), !lostConnection, fatal == nil else { return false }
                    let action = pending[nextIndex]
                    nextIndex += 1
                    group.addTask { [self] in
                        do {
                            try await control.checkpoint()
                        } catch {
                            return ActionOutcome(action: action, success: false, cancelled: true)
                        }
                        return await self.perform(action: action,
                                                  job: job,
                                                  jobSourceURL: jobSourceURL,
                                                  backend: backend,
                                                  worker: worker,
                                                  sourceByPath: sourceByPath,
                                                  destByPath: destByPath,
                                                  decision: conflictDecisions[action.relativePath],
                                                  manifestBox: manifestBox,
                                                  progressActor: progressActor,
                                                  control: control,
                                                  stamp: stamp,
                                                  baseDirectory: baseDirectory)
                    }
                    return true
                }

                var inFlight = 0
                while inFlight < workerCount && enqueueNext() { inFlight += 1 }

                while let outcome = try await group.next() {
                    inFlight -= 1
                    if outcome.cancelled {
                        interrupted.append(outcome.action)
                    } else if let error = outcome.error, Self.isDiskFull(error) {
                        fatal = DestinationFullError()
                    } else if let error = outcome.error, Self.isConnectionLoss(error),
                              connectionLosses[outcome.action.relativePath, default: 0] < 3 {
                        // Retried after reconnecting. Capped, so one unreadable file cannot loop forever.
                        connectionLosses[outcome.action.relativePath, default: 0] += 1
                        interrupted.append(outcome.action)
                        lostConnection = true
                    } else if outcome.success {
                        if let conflict = outcome.conflict {
                            conflicts.append(conflict)
                            log(jobID: jobID, level: .warning,
                                "Conflict on \(outcome.action.relativePath): \(conflict.resolution)" +
                                (conflict.savedAs.map { " (saved as \($0))" } ?? ""))
                        }
                    } else {
                        failedFiles.append(outcome.action.relativePath)
                        log(jobID: jobID, level: .error,
                            "Failed \(outcome.action.relativePath): \(outcome.error?.localizedDescription ?? "unknown error")")
                    }
                    if enqueueNext() { inFlight += 1 }
                }
            }

            if control.isCancelled { break }

            if let fatal { throw fatal }

            let remaining = nextIndex < pending.count ? Array(pending[nextIndex...]) : []

            if lostConnection {
                await waitForDestination(backend, job: job, control: control, progress: &progress)
                if control.isCancelled { break }
            }

            if control.isPaused {
                progress.phase = .paused
                progress.message = "Paused"
                progress.currentFile = nil
                progressByJob[jobID] = progress
                do {
                    try await control.checkpoint()
                } catch {
                    break // cancelled while paused
                }
                progress.phase = .transferring
                progress.message = "Resumed"
                progressByJob[jobID] = progress
                pending = interrupted + remaining
                continue
            }

            if interrupted.isEmpty && remaining.isEmpty { break }
            pending = interrupted + remaining
        }

        let aggregatorSnapshot = await progressActor.snapshot()
        progress.completedFiles = aggregatorSnapshot.completedFiles
        progress.totalFiles = plan.actions.count
        progress.transferredBytes = aggregatorSnapshot.transferredBytes
        progress.totalBytes = plan.totalBytes
        progress.currentFile = nil
        progress.bytesPerSecond = 0

        conflicts.sort { $0.relativePath < $1.relativePath }
        if conflicts.isEmpty {
            conflictsByJob.removeValue(forKey: jobID)
        } else {
            conflictsByJob[jobID] = conflicts
        }

        if control.isCancelled {
            // Completed work is already in the journal; partials stay for resume.
            safeByJob[jobID] = SafeTotals(await manifestBox.snapshot())
            progress.phase = .failed
            progress.message = "Cancelled."
            progress.error = "Cancelled"
            progressByJob[jobID] = progress
            log(jobID: jobID, level: .warning, "Backup cancelled; partial files kept for resume.")
            return
        }

        var finalManifest = await manifestBox.snapshot()
        safeByJob[jobID] = SafeTotals(finalManifest)
        if failedFiles.isEmpty {
            finalManifest.lastSyncedAt = Date()
            plansByJob[jobID] = nil  // done: nothing in it is left to copy
            progress.phase = .completed
            progress.message = "Backed up \(progress.completedFiles) file(s)."
            progress.error = nil
            progressByJob[jobID] = progress
            markJobRun(job)
            log(jobID: jobID, level: .info, "Backup completed: \(progress.completedFiles) file(s) copied.")
        } else {
            progress.phase = .failed
            progress.message = "Completed with \(failedFiles.count) error(s)."
            let preview = failedFiles.prefix(5).joined(separator: ", ")
            progress.error = "\(failedFiles.count) file(s) failed: \(preview)"
            progressByJob[jobID] = progress
            log(jobID: jobID, level: .error, "Backup finished with \(failedFiles.count) failed file(s).")
        }
        // A short run is already in the journal: rewriting a large manifest for it would be waste.
        if saveManifestAtEnd {
            let store = store, manifest = finalManifest
            await Task.detached { try? store.saveManifest(manifest, for: jobID) }.value
        }
    }

    // MARK: - Order, trust and reconnecting

    struct DestinationFullError: LocalizedError {
        var errorDescription: String? {
            "The destination is full. Everything already backed up is safe; free some space and run it again."
        }
    }

    /// Recently edited files first, then small before large, so the work most likely to be
    /// missed is safe early even when the whole backup takes days.
    nonisolated static func sendOrder(_ actions: [SyncAction], sourceByPath: [String: FileEntry], now: Date) -> [SyncAction] {
        let recent = now.addingTimeInterval(-30 * 86_400)
        let keyed = actions.map { ($0, (sourceByPath[$0.relativePath]?.modified ?? .distantPast) > recent) }
        return keyed.sorted { a, b in
            a.1 != b.1 ? a.1 : a.0.byteSize < b.0.byteSize
        }.map(\.0)
    }

    /// Walking a slow NAS can take hours, so for a week the saved record stands in for it, as long
    /// as a few random files are still there. Two-way jobs always look: edits there must be seen.
    nonisolated static func recordIsTrustworthy(_ manifest: SyncManifest, options: JobOptions,
                                                backend: SyncBackend) async -> Bool {
        guard !(options.pullDestinationEdits ?? false), !manifest.destination.isEmpty,
              let scanned = manifest.lastFullScanAt, Date().timeIntervalSince(scanned) < 7 * 86_400,
              let provider = backend as? BackendMetadataProviding else { return false }
        for entry in manifest.destination.values.shuffled().prefix(8) {
            guard await provider.statEntry(for: entry.relativePath)?.size == entry.size else { return false }
        }
        return true
    }

    nonisolated static func isDiskFull(_ error: Error) -> Bool {
        matches(error) { $0.domain == NSPOSIXErrorDomain && [ENOSPC, EDQUOT].contains(Int32($0.code)) }
    }

    /// Errors that mean the destination went away rather than that one file is bad.
    nonisolated static func isConnectionLoss(_ error: Error) -> Bool {
        if let error = error as? BackendError {
            switch error {
            case .notConnected, .missingPartial, .sftpAuth: return true
            case let .processFailed(_, status, _): return status == 255  // ssh's own failures
            default: return false
            }
        }
        let codes: Set<Int32> = [EIO, ENXIO, ENODEV, ETIMEDOUT, ENOTCONN, ECONNRESET, ECONNABORTED, ECONNREFUSED,
                                 EPIPE, ESTALE, EHOSTDOWN, EHOSTUNREACH, ENETDOWN, ENETUNREACH, ENETRESET]
        return matches(error) { $0.domain == NSPOSIXErrorDomain && codes.contains(Int32($0.code)) }
    }

    /// Tests an error and the errors it wraps.
    nonisolated private static func matches(_ error: Error, _ test: (NSError) -> Bool) -> Bool {
        var current: NSError? = error as NSError
        while let ns = current {
            if test(ns) { return true }
            current = ns.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    /// Reconnects, waiting longer after each failure (5 s up to 5 min), until it works or the user cancels.
    private func waitForDestination(_ backend: SyncBackend, job: SyncJob, control: RunControl,
                                    progress: inout TransferProgress) async {
        progress.phase = .waiting
        progress.message = "The destination stopped answering. Waiting for it, then carrying on."
        progress.currentFile = nil
        progressByJob[job.id] = progress
        log(jobID: job.id, level: .warning, "Lost the connection; will keep trying.")
        var delay = 5.0
        while !control.isCancelled {
            await backend.disconnect()
            do {
                try await backend.connect()
                break
            } catch {
                let until = Date().addingTimeInterval(delay)
                while Date() < until, !control.isCancelled { try? await Task.sleep(nanoseconds: 250_000_000) }
                delay = min(delay * 2, 300)
            }
        }
        guard !control.isCancelled else { return }
        log(jobID: job.id, level: .info, "Reconnected, carrying on.")
        progress.phase = .transferring
        progress.message = nil
        progressByJob[job.id] = progress
    }

    // MARK: - Action execution

    private struct ActionOutcome: Sendable {
        let action: SyncAction
        let success: Bool
        let cancelled: Bool
        var error: Error? = nil
        var conflict: ConflictInfo? = nil
    }

    private func perform(action: SyncAction,
                         job: SyncJob,
                         jobSourceURL: URL,
                         backend: SyncBackend,
                         worker: TransferWorker,
                         sourceByPath: [String: FileEntry],
                         destByPath: [String: FileEntry],
                         decision: ConflictDecision?,
                         manifestBox: ManifestBox,
                         progressActor: TransferProgressAggregator,
                         control: RunControl,
                         stamp: String,
                         baseDirectory: URL) async -> ActionOutcome {
        let rel = action.relativePath
        // Path safety: every action path must stay inside its root.
        guard PathValidator.isSafeRelativePath(rel) else {
            return ActionOutcome(action: action, success: false, cancelled: false, error: BackendError.invalidRelativePath(rel))
        }
        let localURL: URL
        do {
            localURL = try PathValidator.resolve(relativePath: rel, under: jobSourceURL)
        } catch {
            return ActionOutcome(action: action, success: false, cancelled: false, error: error)
        }

        await progressActor.setCurrentFile(rel)
        do {
            try await control.checkpoint()
        } catch {
            await progressActor.clearCurrentFile()
            return ActionOutcome(action: action, success: false, cancelled: true)
        }

        let baseOffset = await progressActor.fileBase(for: rel)
        let archive = Trash.destinationTrashRelativePath(jobName: job.name, timestamp: stamp, relativePath: rel)
        let keepOldLocal: (URL) throws -> Void = {
            try Trash.keepLocalVersion(of: $0, baseDirectory: baseDirectory, jobID: job.id,
                                       timestamp: stamp, relativePath: rel)
        }

        do {
            switch action.kind {
            case .copyToDestination:
                guard let src = sourceByPath[rel] else { throw BackendError.missingFile(rel) }
                // Only the date changed (git checkout, touch, unzip): note the new date, send nothing.
                if let (oldSource, oldDest) = await manifestBox.entry(rel), !oldSource.sha256.isEmpty,
                   oldSource.size == src.size, let dst = destByPath[rel],
                   !SyncPlanner.isChanged(dst, from: oldDest),
                   await worker.localContentMatches(rel, sha256: oldSource.sha256) {
                    await manifestBox.set(source: ManifestEntry(relativePath: rel, size: src.size,
                                                                modified: src.modified, sha256: oldSource.sha256),
                                          destination: oldDest)
                    await progressActor.completeFile(rel: rel, bytes: src.size, base: baseOffset)
                    return ActionOutcome(action: action, success: true, cancelled: false)
                }
                let outcome = try await worker.upload(relativePath: rel, archiveTo: archive) { [progressActor] written in
                    Task { await progressActor.updateFileBytes(rel: rel, base: baseOffset, written: written) }
                }
                let sourceEntry = ManifestEntry(relativePath: rel, size: src.size,
                                                modified: src.modified, sha256: outcome.sha256)
                let destEntry = ManifestEntry(relativePath: rel, size: outcome.size,
                                              modified: outcome.modified, sha256: outcome.sha256)
                await manifestBox.set(source: sourceEntry, destination: destEntry)
                await progressActor.completeFile(rel: rel, bytes: outcome.size, base: baseOffset)
                return ActionOutcome(action: action, success: true, cancelled: false)

            case .copyToSource:
                guard let expected = destByPath[rel] else {
                    throw BackendError.missingFile(rel)
                }
                let outcome = try await worker.download(rel, expected: expected, keepOldVersion: keepOldLocal) { [progressActor] written in
                    Task { await progressActor.updateFileBytes(rel: rel, base: baseOffset, written: written) }
                }
                let sourceEntry = ManifestEntry(relativePath: rel, size: outcome.size,
                                                modified: expected.modified, sha256: outcome.sha256)
                let destEntry = ManifestEntry(relativePath: rel, size: outcome.size,
                                              modified: expected.modified, sha256: outcome.sha256)
                await manifestBox.set(source: sourceEntry, destination: destEntry)
                await progressActor.completeFile(rel: rel, bytes: outcome.size, base: baseOffset)
                return ActionOutcome(action: action, success: true, cancelled: false)

            case .conflict:
                return try await performConflict(action: action,
                                                 rel: rel,
                                                 localURL: localURL,
                                                 job: job,
                                                 jobSourceURL: jobSourceURL,
                                                 backend: backend,
                                                 worker: worker,
                                                 sourceByPath: sourceByPath,
                                                 destByPath: destByPath,
                                                 decision: decision,
                                                 manifestBox: manifestBox,
                                                 progressActor: progressActor,
                                                 baseOffset: baseOffset,
                                                 archive: archive,
                                                 keepOldLocal: keepOldLocal,
                                                 control: control)
            }
        } catch is SyncCancelledError {
            await progressActor.clearCurrentFile()
            return ActionOutcome(action: action, success: false, cancelled: true)
        } catch {
            await progressActor.clearCurrentFile()
            if action.kind == .copyToDestination, FSUtility.isMissing(atPath: localURL.path) {
                // Deleted on this Mac since the scan: normal during a long backup, not a failure.
                await progressActor.completeFile(rel: rel, bytes: action.byteSize, base: baseOffset)
                return ActionOutcome(action: action, success: true, cancelled: false)
            }
            return ActionOutcome(action: action, success: false, cancelled: false, error: error)
        }
    }

    /// Executes a conflict without losing either version.
    private func performConflict(action: SyncAction,
                                 rel: String,
                                 localURL: URL,
                                 job: SyncJob,
                                 jobSourceURL: URL,
                                 backend: SyncBackend,
                                 worker: TransferWorker,
                                 sourceByPath: [String: FileEntry],
                                 destByPath: [String: FileEntry],
                                 decision: ConflictDecision?,
                                 manifestBox: ManifestBox,
                                 progressActor: TransferProgressAggregator,
                                 baseOffset: Int64,
                                 archive: String,
                                 keepOldLocal: (URL) throws -> Void,
                                 control: RunControl) async throws -> ActionOutcome {
        guard let src = sourceByPath[rel], let dst = destByPath[rel], let decision else {
            throw BackendError.missingFile(rel)
        }

        // 1. If the destination version is needed on the source side (either as the main
        //    version or as a conflict copy), download it into a neutral temp file without
        //    touching the source tree.
        var dstLocalTemp: URL?
        if decision.mainSide == .destination || decision.copySide == .destination {
            let temp = FileManager.default.temporaryDirectory
                .appendingPathComponent("syncfoldr-conflict-\(UUID().uuidString)")
            try await backend.download(rel, to: temp, resumeOffset: 0) { _ in }
            dstLocalTemp = temp
        }
        defer { if let temp = dstLocalTemp { try? FileManager.default.removeItem(at: temp) } }

        // 2. Write the conflict copy to BOTH sides before overwriting any main file.
        if let copyPath = decision.conflictCopyRelativePath, let copySide = decision.copySide {
            switch copySide {
            case .destination:
                guard let dstLocalTemp else { throw BackendError.missingFile(rel) }
                try await uploadVerified(localURL: dstLocalTemp, to: copyPath, expectedSize: dst.size,
                                         backend: backend, verify: job.options.verifyChecksums, control: control)
                let sourceCopyURL = try PathValidator.resolve(relativePath: copyPath, under: jobSourceURL)
                try FSUtility.ensureParentDirectory(forFileAt: sourceCopyURL)
                if FileManager.default.fileExists(atPath: sourceCopyURL.path) {
                    try FileManager.default.removeItem(at: sourceCopyURL)
                }
                try FileManager.default.copyItem(at: dstLocalTemp, to: sourceCopyURL)
                FSUtility.setModificationDate(dst.modified, atPath: sourceCopyURL.path)

                let hash = try FileHasher.sha256(of: sourceCopyURL)
                let entry = ManifestEntry(relativePath: copyPath, size: dst.size,
                                          modified: dst.modified, sha256: hash)
                await manifestBox.set(source: entry, destination: entry)

            case .source:
                try await uploadVerified(localURL: localURL, to: copyPath, expectedSize: src.size,
                                         backend: backend, verify: job.options.verifyChecksums, control: control)
                let sourceCopyURL = try PathValidator.resolve(relativePath: copyPath, under: jobSourceURL)
                try FSUtility.ensureParentDirectory(forFileAt: sourceCopyURL)
                if FileManager.default.fileExists(atPath: sourceCopyURL.path) {
                    try FileManager.default.removeItem(at: sourceCopyURL)
                }
                try FileManager.default.copyItem(at: localURL, to: sourceCopyURL)
                FSUtility.setModificationDate(src.modified, atPath: sourceCopyURL.path)

                let hash = try FileHasher.sha256(of: sourceCopyURL)
                let entry = ManifestEntry(relativePath: copyPath, size: src.size,
                                          modified: src.modified, sha256: hash)
                await manifestBox.set(source: entry, destination: entry)
            }
        }

        // 3. Install the main version on both sides.
        let sourceMainEntry: ManifestEntry
        let destMainEntry: ManifestEntry
        switch decision.mainSide {
        case .source:
            let outcome = try await worker.upload(relativePath: rel, archiveTo: archive) { [progressActor] written in
                Task { await progressActor.updateFileBytes(rel: rel, base: baseOffset, written: written) }
            }
            sourceMainEntry = ManifestEntry(relativePath: rel, size: src.size,
                                            modified: src.modified, sha256: outcome.sha256)
            destMainEntry = ManifestEntry(relativePath: rel, size: outcome.size,
                                          modified: outcome.modified, sha256: outcome.sha256)

        case .destination:
            guard let dstLocalTemp else { throw BackendError.missingFile(rel) }
            let tempLocal = localURL.deletingLastPathComponent()
                .appendingPathComponent(".\(localURL.lastPathComponent).syncfoldr-part")
            try FSUtility.ensureParentDirectory(forFileAt: localURL)
            if FileManager.default.fileExists(atPath: tempLocal.path) {
                try FileManager.default.removeItem(at: tempLocal)
            }
            try FileManager.default.copyItem(at: dstLocalTemp, to: tempLocal)
            try FSUtility.fsyncFile(path: tempLocal.path)
            try keepOldLocal(localURL)
            try FSUtility.atomicRename(from: tempLocal.path, to: localURL.path)
            FSUtility.setModificationDate(dst.modified, atPath: localURL.path)
            let hash = try FileHasher.sha256(of: localURL)
            let entry = ManifestEntry(relativePath: rel, size: dst.size,
                                      modified: dst.modified, sha256: hash)
            sourceMainEntry = entry
            destMainEntry = entry
        }

        await manifestBox.set(source: sourceMainEntry, destination: destMainEntry)
        await progressActor.completeFile(rel: rel, bytes: max(src.size, dst.size), base: baseOffset)

        let info = ConflictInfo(
            relativePath: rel,
            sourceModified: src.modified,
            destinationModified: dst.modified,
            sourceSize: src.size,
            destinationSize: dst.size,
            resolution: decision.resolutionLabel,
            savedAs: decision.conflictCopyRelativePath
        )
        return ActionOutcome(action: action, success: true, cancelled: false, conflict: info)
    }

    /// Uploads `localURL` to `relativePath` on the backend partial -> verify -> commit, with retries.
    private func uploadVerified(localURL: URL,
                                to relativePath: String,
                                expectedSize: Int64,
                                backend: SyncBackend,
                                verify: Bool,
                                control: RunControl) async throws {
        let localHash = try FileHasher.sha256(of: localURL)
        var attempt = 0
        while true {
            try await control.checkpoint()
            do {
                let existing = backend.partialSize(for: relativePath)
                let resumeOffset: Int64 = (existing > 0 && existing <= expectedSize) ? existing : 0
                if existing > expectedSize {
                    try? await backend.removeItem(backend.partialPath(for: relativePath))
                }
                try await backend.upload(localURL, to: relativePath, resumeOffset: resumeOffset) { _ in }
                if verify {
                    let remoteHash = try await backend.sha256(partialFor: relativePath)
                    guard remoteHash.lowercased() == localHash.lowercased() else {
                        try? await backend.removeItem(backend.partialPath(for: relativePath))
                        throw TransferVerificationError.checksumMismatch(path: relativePath,
                                                                        expected: localHash,
                                                                        actual: remoteHash)
                    }
                }
                try await backend.commitPartial(relativePath)
                return
            } catch let error as SyncCancelledError {
                throw error
            } catch {
                attempt += 1
                if attempt > TransferWorker.defaultMaxRetries { throw error }
                try? await Task.sleep(nanoseconds: UInt64(150_000_000 * attempt))
            }
        }
    }

    // MARK: - Manifest baseline helpers

    nonisolated private static func recordUnchangedBaseline(source: [FileEntry],
                                         destination: [FileEntry],
                                         manifest: inout SyncManifest,
                                         options: JobOptions) {
        let matcher = ExcludeMatcher(patterns: options.excludedPatterns)
        let sourceMap = Dictionary(source
            .filter { !$0.isDirectory && !$0.isSymlink && !matcher.isExcluded(relativePath: $0.relativePath) }
            .map { ($0.relativePath, $0) }, uniquingKeysWith: { $1 })
        let destMap = Dictionary(destination
            .filter { !$0.isDirectory && !$0.isSymlink && !matcher.isExcluded(relativePath: $0.relativePath) }
            .map { ($0.relativePath, $0) }, uniquingKeysWith: { $1 })

        // Baseline entries for identical files present on both sides.
        for (path, src) in sourceMap {
            guard let dst = destMap[path] else { continue }
            if manifest.source[path] != nil || manifest.destination[path] != nil { continue }
            guard SyncPlanner.isSame(src, dst) else { continue }
            let entry = ManifestEntry(relativePath: path, size: src.size, modified: src.modified,
                                      sha256: manifest.source[path]?.sha256 ?? "")
            manifest.source[path] = entry
            manifest.destination[path] = entry
        }

        // Prune entries for paths absent from both trees.
        let union = Set(manifest.source.keys).union(manifest.destination.keys)
        for path in union where sourceMap[path] == nil && destMap[path] == nil {
            manifest.source.removeValue(forKey: path)
            manifest.destination.removeValue(forKey: path)
        }
    }

    // MARK: - Failure/cancel finalization

    private func fail(jobID: UUID, error: Error) {
        var current = progressByJob[jobID] ?? TransferProgress(jobID: jobID)
        current.phase = .failed
        current.error = error.localizedDescription
        current.message = "Failed"
        current.bytesPerSecond = 0
        current.currentFile = nil
        progressByJob[jobID] = current
        log(jobID: jobID, level: .error, "Backup failed: \(error.localizedDescription)")
    }

    private func finalizeCancelled(jobID: UUID, base: inout TransferProgress) {
        base.phase = .failed
        base.message = "Cancelled."
        base.error = "Cancelled"
        base.currentFile = nil
        base.bytesPerSecond = 0
        progressByJob[jobID] = base
        log(jobID: jobID, level: .warning, "Backup cancelled; partial files kept for resume.")
    }

    private func markJobRun(_ job: SyncJob) {
        var updated = store.jobs.first(where: { $0.id == job.id }) ?? job
        updated.lastRunAt = Date()
        _ = try? store.upsert(updated)
    }

    // MARK: - Watching

    /// FSEvents watcher on sourcePath with debounce + fallback timer; triggers run(job:) when idle.
    public func startWatching(job: SyncJob) {
        stopWatching(jobID: job.id)
        let sourceURL = URL(fileURLWithPath: (job.sourcePath as NSString).expandingTildeInPath).standardizedFileURL
        let watcher = FolderWatcher(path: sourceURL,
                                    debounceSeconds: job.options.debounceSeconds,
                                    fallbackScanSeconds: job.options.fallbackScanSeconds)
        let jobID = job.id
        let capturedJob = job
        let rootPath = sourceURL.path
        let matcher = ExcludeMatcher(patterns: job.options.excludedPatterns)
        watcher.shouldIgnore = { path in
            guard path.hasPrefix(rootPath + "/") else { return false }
            return matcher.isExcluded(relativePath: String(path.dropFirst(rootPath.count + 1)))
        }
        watcher.onChange = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard !self.isRunning(jobID: jobID) else { return }
                await self.run(job: self.store.jobs.first { $0.id == jobID } ?? capturedJob)
            }
        }
        let fallback = job.options.fallbackScanSeconds
        watcher.onFallback = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !self.isRunning(jobID: jobID) else { return }
                // A safety rescan waits at least as long as the last run took, so a slow NAS
                // is not walked end to end without pause.
                if let last = self.lastRunByJob[jobID],
                   Date().timeIntervalSince(last.end) < max(fallback, last.duration) { return }
                await self.run(job: self.store.jobs.first { $0.id == jobID } ?? capturedJob)
            }
        }
        watchers[jobID] = watcher
        watcher.start()
        log(jobID: jobID, level: .info, "Started watching \(sourceURL.path)")
    }

    public func stopWatching(jobID: UUID) {
        if let watcher = watchers.removeValue(forKey: jobID) {
            watcher.stop()
            log(jobID: jobID, level: .info, "Stopped watching")
        }
    }

    // MARK: - Small helpers

    private func localDestinationPath(_ destination: Destination) -> String? {
        guard destination.kind == .local, let raw = destination.localPath else { return nil }
        return (raw as NSString).expandingTildeInPath
    }

    private func disconnectInBackground(_ backend: SyncBackend) {
        Task.detached {
            await backend.disconnect()
        }
    }
}

// MARK: - Internal support types

private final class RunHandle: @unchecked Sendable {
    let control: RunControl
    init(control: RunControl) { self.control = control }
}

/// Thread-safe manifest accumulator shared with worker tasks.
private actor ManifestBox {
    private var manifest: SyncManifest

    private let journal: ManifestJournal

    init(manifest: SyncManifest, journal: URL) {
        self.manifest = manifest
        self.journal = ManifestJournal(url: journal)
    }

    func entry(_ relativePath: String) -> (source: ManifestEntry, destination: ManifestEntry)? {
        guard let source = manifest.source[relativePath],
              let destination = manifest.destination[relativePath] else { return nil }
        return (source, destination)
    }

    func set(source: ManifestEntry, destination: ManifestEntry) {
        manifest.source[source.relativePath] = source
        manifest.destination[source.relativePath] = destination
        journal.append(source: source, destination: destination)
    }

    func snapshot() -> SyncManifest {
        manifest
    }
}

/// Thread-safe transfer progress accumulator.
private actor TransferProgressAggregator {
    struct Snapshot: Sendable {
        var completedFiles: Int = 0
        var totalFiles: Int = 0
        var transferredBytes: Int64 = 0
        var totalBytes: Int64 = 0
        var currentFile: String?
    }

    let jobID: UUID
    private var completedFiles = 0
    private var totalFiles: Int
    private var transferredBytes: Int64 = 0
    private var totalBytes: Int64
    private var currentFile: String?
    private var fileProgress: [String: Int64] = [:]
    private var fileCredited: [String: Int64] = [:]

    init(jobID: UUID, totalFiles: Int, totalBytes: Int64) {
        self.jobID = jobID
        self.totalFiles = totalFiles
        self.totalBytes = totalBytes
    }

    func setCurrentFile(_ rel: String) {
        currentFile = rel
    }

    func clearCurrentFile() {
        currentFile = nil
    }

    func fileBase(for rel: String) -> Int64 {
        fileCredited[rel] ?? 0
    }

    func updateFileBytes(rel: String, base: Int64, written: Int64) {
        let previous = fileProgress[rel] ?? base
        let delta = max(0, written - previous)
        guard delta > 0 else { return }
        fileProgress[rel] = max(previous, written)
        fileCredited[rel] = (fileCredited[rel] ?? base) + delta
        transferredBytes += delta
    }

    func completeFile(rel: String, bytes: Int64, base: Int64) {
        let credited = fileCredited[rel] ?? base
        let reported = max(fileProgress[rel] ?? 0, bytes, credited)
        if reported > credited {
            transferredBytes += reported - credited
        }
        fileCredited[rel] = reported
        completedFiles += 1
        if currentFile == rel { currentFile = nil }
    }

    func snapshot() -> Snapshot {
        Snapshot(completedFiles: completedFiles, totalFiles: totalFiles,
                 transferredBytes: transferredBytes, totalBytes: totalBytes,
                 currentFile: currentFile)
    }
}

/// Lets one tick through every 250 ms.
private final class ScanTickGate: @unchecked Sendable {
    private let lock = NSLock()
    private var last = Date.distantPast

    func shouldTick() -> Bool {
        lock.lock(); defer { lock.unlock() }
        let now = Date()
        guard now.timeIntervalSince(last) >= 0.25 else { return false }
        last = now
        return true
    }
}
