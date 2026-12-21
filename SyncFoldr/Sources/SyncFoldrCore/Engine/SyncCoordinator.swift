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

    // MARK: - Plan preview

    /// Dry scan + plan only. Connects the backend (mounts SMB), never writes files.
    public func previewPlan(for job: SyncJob) async throws -> SyncPlan {
        try PathValidator.validate(sourcePath: job.sourcePath, destination: job.destination)
        let sourceURL = URL(fileURLWithPath: (job.sourcePath as NSString).expandingTildeInPath).standardizedFileURL
        let sourceEntries = try await LocalScanner.scanInBackground(root: sourceURL, excludedPatterns: job.options.excludedPatterns)
        let backend = try BackendFactory.make(for: job.destination)
        attachScanCounter(to: backend, jobID: job.id)
        defer { scanCountByJob[job.id] = nil }
        try await backend.connect()
        defer { disconnectInBackground(backend) }
        let destEntries = try await backend.listTree(excluding: job.options.excludedPatterns)
        let manifest = store.loadManifest(for: job.id)
        let plan = SyncPlanner.plan(
            jobID: job.id,
            source: sourceEntries,
            destination: destEntries,
            manifest: manifest,
            options: job.options,
            sourcePath: sourceURL.path,
            destinationPath: localDestinationPath(job.destination)
        )
        plansByJob[job.id] = plan
        return plan
    }

    /// Publishes the destination scan count, at most four times a second.
    private func attachScanCounter(to backend: SyncBackend, jobID: UUID) {
        guard let cancellable = backend as? CancellableTransferBackend else { return }
        let gate = ScanTickGate()
        cancellable.scanProgress = { [weak self] count in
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

    /// Full sync: measures the link, plans, transfers with retries, resolves conflicts, moves
    /// deletions to trash when enabled, updates manifest and job.lastRunAt, updates state and logs.
    public func run(job: SyncJob, dryRun: Bool = false) async {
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
            let sourceEntries = try await LocalScanner.scanInBackground(root: sourceURL, excludedPatterns: job.options.excludedPatterns)
            let destEntries = try await backend.listTree(excluding: job.options.excludedPatterns)
            scanCountByJob[job.id] = nil

            // 4. Plan.
            progress.phase = .planning
            progress.message = "Planning…"
            progressByJob[job.id] = progress
            let manifest = store.loadManifest(for: job.id)
            let plan = SyncPlanner.plan(
                jobID: job.id,
                source: sourceEntries,
                destination: destEntries,
                manifest: manifest,
                options: job.options,
                sourcePath: sourceURL.path,
                destinationPath: localDestinationPath(job.destination)
            )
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
                progress.message = plan.actions.isEmpty ? "Already in sync." : "Plan ready: \(plan.actions.count) action(s)."
                progress.error = nil
                progressByJob[job.id] = progress
                log(jobID: job.id, level: .info, "Dry run complete (no files changed).")
                return
            }

            if plan.actions.isEmpty {
                // First run on identical trees records the baseline without copying.
                var updatedManifest = manifest
                recordUnchangedBaseline(source: sourceEntries, destination: destEntries,
                                        manifest: &updatedManifest, options: job.options, keepExisting: true)
                updatedManifest.lastSyncedAt = Date()
                try? store.saveManifest(updatedManifest, for: job.id)
                markJobRun(job)
                progress.phase = .completed
                progress.completedFiles = 0
                progress.transferredBytes = 0
                progress.message = "Already in sync."
                progress.error = nil
                progressByJob[job.id] = progress
                log(jobID: job.id, level: .info, "Already in sync.")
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
                         profile: LinkProfile?,
                         control: RunControl,
                         progress: inout TransferProgress) async throws {
        let jobID = job.id
        let sourceByPath = Dictionary(uniqueKeysWithValues: sourceEntries.map { ($0.relativePath, $0) })
        let destByPath = Dictionary(uniqueKeysWithValues: destinationEntries.map { ($0.relativePath, $0) })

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
        let manifestBox = ManifestBox(manifest: manifest)
        let keepDeleted = job.options.keepDeletedVersions
        let baseDirectory = store.baseDirectory

        progress.phase = .transferring
        progress.message = nil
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

        // Aggregated progress publisher: ~10 Hz.
        let publisher = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 100_000_000)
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

        var pending = plan.actions
        var failedFiles: [String] = []
        var conflicts: [ConflictInfo] = []

        while !pending.isEmpty {
            if control.isCancelled { break }

            var nextIndex = 0
            var interrupted: [SyncAction] = []

            try await withThrowingTaskGroup(of: ActionOutcome.self) { group in
                func enqueueNext() -> Bool {
                    guard nextIndex < pending.count, !control.shouldInterrupt() else { return false }
                    let action = pending[nextIndex]
                    nextIndex += 1
                    group.addTask { [self] in
                        do {
                            try await control.checkpoint()
                        } catch {
                            return ActionOutcome(action: action, success: false, cancelled: true, message: nil)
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
                                                  keepDeleted: keepDeleted,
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
                            "Failed \(outcome.action.relativePath): \(outcome.message ?? "unknown error")")
                    }
                    if !control.shouldInterrupt() {
                        _ = enqueueNext()
                    }
                }
            }

            if control.isCancelled { break }

            let remaining = nextIndex < pending.count ? Array(pending[nextIndex...]) : []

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
            // Persist completed work; partials stay for resume.
            let manifestToSave = await manifestBox.snapshot()
            try? store.saveManifest(manifestToSave, for: jobID)
            progress.phase = .failed
            progress.message = "Cancelled."
            progress.error = "Cancelled"
            progressByJob[jobID] = progress
            log(jobID: jobID, level: .warning, "Sync cancelled; partial files kept for resume.")
            return
        }

        // Record baseline entries for untouched identical files, then persist the manifest.
        var finalManifest = await manifestBox.snapshot()
        recordUnchangedBaseline(source: sourceEntries, destination: destinationEntries,
                                manifest: &finalManifest, options: job.options, keepExisting: true)
        if failedFiles.isEmpty {
            finalManifest.lastSyncedAt = Date()
            progress.phase = .completed
            progress.message = "Synced \(progress.completedFiles) file(s)."
            progress.error = nil
            progressByJob[jobID] = progress
            markJobRun(job)
            log(jobID: jobID, level: .info, "Sync completed: \(progress.completedFiles) file(s) transferred.")
        } else {
            progress.phase = .failed
            progress.message = "Completed with \(failedFiles.count) error(s)."
            let preview = failedFiles.prefix(5).joined(separator: ", ")
            progress.error = "\(failedFiles.count) file(s) failed: \(preview)"
            progressByJob[jobID] = progress
            log(jobID: jobID, level: .error, "Sync completed with \(failedFiles.count) failed file(s).")
        }
        try? store.saveManifest(finalManifest, for: jobID)
    }

    // MARK: - Action execution

    private struct ActionOutcome: Sendable {
        let action: SyncAction
        let success: Bool
        let cancelled: Bool
        let message: String?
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
                         keepDeleted: Bool,
                         baseDirectory: URL) async -> ActionOutcome {
        let rel = action.relativePath
        // Path safety: every action path must stay inside its root.
        guard PathValidator.isSafeRelativePath(rel) else {
            return ActionOutcome(action: action, success: false, cancelled: false, message: "Unsafe relative path")
        }
        let localURL: URL
        do {
            localURL = try PathValidator.resolve(relativePath: rel, under: jobSourceURL)
        } catch {
            return ActionOutcome(action: action, success: false, cancelled: false, message: error.localizedDescription)
        }

        await progressActor.setCurrentFile(rel)
        do {
            try await control.checkpoint()
        } catch {
            await progressActor.clearCurrentFile()
            return ActionOutcome(action: action, success: false, cancelled: true, message: nil)
        }

        let baseOffset = await progressActor.fileBase(for: rel)

        do {
            switch action.kind {
            case .copyToDestination:
                guard let src = sourceByPath[rel] else { throw BackendError.missingFile(rel) }
                let outcome = try await worker.upload(relativePath: rel) { [progressActor] written in
                    Task { await progressActor.updateFileBytes(rel: rel, base: baseOffset, written: written) }
                }
                let sourceEntry = ManifestEntry(relativePath: rel, size: src.size,
                                                modified: src.modified, sha256: outcome.sha256)
                let destEntry = ManifestEntry(relativePath: rel, size: outcome.size,
                                              modified: outcome.modified, sha256: outcome.sha256)
                await manifestBox.set(relativePath: rel, source: sourceEntry, destination: destEntry)
                await progressActor.completeFile(rel: rel, bytes: outcome.size, base: baseOffset)
                return ActionOutcome(action: action, success: true, cancelled: false, message: nil)

            case .copyToSource:
                guard let expected = destByPath[rel] else {
                    throw BackendError.missingFile(rel)
                }
                let outcome = try await worker.download(rel, expected: expected) { [progressActor] written in
                    Task { await progressActor.updateFileBytes(rel: rel, base: baseOffset, written: written) }
                }
                let sourceEntry = ManifestEntry(relativePath: rel, size: outcome.size,
                                                modified: expected.modified, sha256: outcome.sha256)
                let destEntry = ManifestEntry(relativePath: rel, size: outcome.size,
                                              modified: expected.modified, sha256: outcome.sha256)
                await manifestBox.set(relativePath: rel, source: sourceEntry, destination: destEntry)
                await progressActor.completeFile(rel: rel, bytes: outcome.size, base: baseOffset)
                return ActionOutcome(action: action, success: true, cancelled: false, message: nil)

            case .deleteOnDestination:
                let stamp = Trash.timestampString(Date())
                if keepDeleted {
                    let trashRel = Trash.destinationTrashRelativePath(jobName: job.name, timestamp: stamp, relativePath: rel)
                    try await backend.moveItem(from: rel, to: trashRel)
                } else {
                    try await backend.removeItem(rel)
                }
                await manifestBox.remove(relativePath: rel)
                await progressActor.completeFile(rel: rel, bytes: 0, base: baseOffset)
                return ActionOutcome(action: action, success: true, cancelled: false, message: nil)

            case .deleteOnSource:
                if FileManager.default.fileExists(atPath: localURL.path) {
                    if keepDeleted {
                        let stamp = Trash.timestampString(Date())
                        try Trash.moveLocalSourceFile(from: localURL, baseDirectory: baseDirectory,
                                                      jobID: job.id, timestamp: stamp, relativePath: rel)
                    } else {
                        try FileManager.default.removeItem(at: localURL)
                    }
                }
                await manifestBox.remove(relativePath: rel)
                await progressActor.completeFile(rel: rel, bytes: 0, base: baseOffset)
                return ActionOutcome(action: action, success: true, cancelled: false, message: nil)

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
                                                 control: control)
            }
        } catch is SyncCancelledError {
            await progressActor.clearCurrentFile()
            return ActionOutcome(action: action, success: false, cancelled: true, message: nil)
        } catch {
            await progressActor.clearCurrentFile()
            return ActionOutcome(action: action, success: false, cancelled: false, message: error.localizedDescription)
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
                await manifestBox.setEntry(relativePath: copyPath, source: entry, destination: entry)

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
                await manifestBox.setEntry(relativePath: copyPath, source: entry, destination: entry)
            }
        }

        // 3. Install the main version on both sides.
        let sourceMainEntry: ManifestEntry
        let destMainEntry: ManifestEntry
        switch decision.mainSide {
        case .source:
            let outcome = try await worker.upload(relativePath: rel) { [progressActor] written in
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
            try FSUtility.atomicRename(from: tempLocal.path, to: localURL.path)
            FSUtility.setModificationDate(dst.modified, atPath: localURL.path)
            let hash = try FileHasher.sha256(of: localURL)
            let entry = ManifestEntry(relativePath: rel, size: dst.size,
                                      modified: dst.modified, sha256: hash)
            sourceMainEntry = entry
            destMainEntry = entry
        }

        await manifestBox.set(relativePath: rel, source: sourceMainEntry, destination: destMainEntry)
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
        return ActionOutcome(action: action, success: true, cancelled: false, message: nil, conflict: info)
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

    private func recordUnchangedBaseline(source: [FileEntry],
                                         destination: [FileEntry],
                                         manifest: inout SyncManifest,
                                         options: JobOptions,
                                         keepExisting: Bool = false) {
        let matcher = ExcludeMatcher(patterns: options.excludedPatterns)
        let sourceMap = Dictionary(uniqueKeysWithValues: source
            .filter { !$0.isDirectory && !$0.isSymlink && !matcher.isExcluded(relativePath: $0.relativePath) }
            .map { ($0.relativePath, $0) })
        let destMap = Dictionary(uniqueKeysWithValues: destination
            .filter { !$0.isDirectory && !$0.isSymlink && !matcher.isExcluded(relativePath: $0.relativePath) }
            .map { ($0.relativePath, $0) })

        // Baseline entries for identical files present on both sides.
        for (path, src) in sourceMap {
            guard let dst = destMap[path] else { continue }
            if keepExisting, manifest.source[path] != nil || manifest.destination[path] != nil { continue }
            guard SyncPlanner.isSame(src, dst) else { continue }
            let entry = ManifestEntry(relativePath: path, size: src.size, modified: src.modified,
                                      sha256: manifest.source[path]?.sha256 ?? "")
            manifest.source[path] = entry
            manifest.destination[path] = entry
        }

        // Prune entries for paths absent from both trees.
        if keepExisting {
            let union = Set(manifest.source.keys).union(manifest.destination.keys)
            for path in union where sourceMap[path] == nil && destMap[path] == nil {
                manifest.source.removeValue(forKey: path)
                manifest.destination.removeValue(forKey: path)
            }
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
        log(jobID: jobID, level: .error, "Sync failed: \(error.localizedDescription)")
    }

    private func finalizeCancelled(jobID: UUID, base: inout TransferProgress) {
        base.phase = .failed
        base.message = "Cancelled."
        base.error = "Cancelled"
        base.currentFile = nil
        base.bytesPerSecond = 0
        progressByJob[jobID] = base
        log(jobID: jobID, level: .warning, "Sync cancelled; partial files kept for resume.")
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
                await self.run(job: capturedJob)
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
                await self.run(job: capturedJob)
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

    init(manifest: SyncManifest) {
        self.manifest = manifest
    }

    func set(relativePath: String, source: ManifestEntry, destination: ManifestEntry) {
        var src = source; src.relativePath = relativePath
        var dst = destination; dst.relativePath = relativePath
        manifest.source[relativePath] = src
        manifest.destination[relativePath] = dst
    }

    func setEntry(relativePath: String, source: ManifestEntry, destination: ManifestEntry) {
        var src = source; src.relativePath = relativePath
        var dst = destination; dst.relativePath = relativePath
        manifest.source[relativePath] = src
        manifest.destination[relativePath] = dst
    }

    func remove(relativePath: String) {
        manifest.source.removeValue(forKey: relativePath)
        manifest.destination.removeValue(forKey: relativePath)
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
