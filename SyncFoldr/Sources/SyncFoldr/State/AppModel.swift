import AppKit
import Combine
import SwiftUI
import SyncFoldrCore

/// Observable app state: wraps JobStore and SyncCoordinator, owns selection,
/// sheets and the small amount of UI-only state.
@MainActor
final class AppModel: ObservableObject {
    private static var sharedStorage: AppModel?

    static var shared: AppModel {
        if let existing = sharedStorage { return existing }
        let created = AppModel(store: JobStore.shared, coordinator: SyncCoordinator.shared)
        sharedStorage = created
        return created
    }

    let store: JobStore
    let coordinator: SyncCoordinator

    @Published var selectedJobID: UUID?
    @Published var showNewJobSheet = false
    @Published var editingJob: SyncJob?
    @Published var showSettings = false
    @Published var isLaunchAtLogin = LaunchAtLogin.isEnabled
    @Published var launchAtLoginError: String?
    @Published var isComposingNewJob = false
    @Published var previewingJobIDs: Set<UUID> = []
    @Published var profilingJobIDs: Set<UUID> = []
    @Published var lastError: String?
    @Published var isPreviewingInSheet = false
    @Published var sheetPlan: SyncPlan?
    @Published var sheetPlanError: String?
    /// The job currently expanded in the inline New Job composer (no job exists yet).
    @Published var draftJob = SyncJob(name: "", sourcePath: "", destination: Destination(kind: .local))

    private var cancellables: Set<AnyCancellable> = []
    private var didBootstrap = false
    /// Watcher signature per job, so edits restart a watcher only when watch-relevant fields change.
    private struct WatcherSignature: Equatable {
        let sourcePath: String
        let debounce: Double
        let fallback: Double
        let excludes: [String]
    }
    private var watchedSignatures: [UUID: WatcherSignature] = [:]
    /// Job IDs the user explicitly cancelled, so the "Cancelled" error is not surfaced as a failure.
    private var cancelledJobIDs: Set<UUID> = []
    /// Monotonic token so late sheet previews cannot overwrite newer ones.
    private var sheetPreviewToken = 0
    /// Running previews, cancelled when the user stops them or leaves the form.
    private var sheetPreviewTask: Task<Void, Never>?
    private(set) var sheetPreviewJobID: UUID?
    private var jobPreviewTasks: [UUID: Task<Void, Never>] = [:]

    init(store: JobStore? = nil, coordinator: SyncCoordinator? = nil) {
        let resolvedStore = store ?? JobStore.shared
        self.store = resolvedStore
        self.coordinator = coordinator ?? SyncCoordinator(store: resolvedStore)

        resolvedStore.$jobs
            .receive(on: RunLoop.main)
            .sink { [weak self] jobs in
                self?.reconcileWatchers(for: jobs)
            }
            .store(in: &cancellables)

        // Views observe only this model; pass engine updates through, at most 2 per second.
        self.coordinator.objectWillChange
            .throttle(for: .milliseconds(500), scheduler: RunLoop.main, latest: true)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
    }

    // MARK: - Lifecycle

    /// Called once from the main window's onAppear.
    func bootstrap() {
        // Dark warm graphite look, matching the app's neutral window backdrop.
        NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
        guard !didBootstrap else { return }
        didBootstrap = true
        if selectedJobID == nil { selectedJobID = store.jobs.first?.id }
        refreshLaunchAtLogin()
        reconcileWatchers(for: store.jobs)
        Task { await coordinator.loadSafeTotals() }
        // Catch up on whatever changed while the app was closed.
        for job in store.jobs where job.isEnabled && job.options.continuous {
            Task { await coordinator.run(job: job) }
        }
    }

    /// Starts watchers for continuous jobs not yet watched, restarts one only when
    /// its watch-relevant settings changed, and stops watchers for jobs that were
    /// disabled, switched to manual, or deleted.
    private func reconcileWatchers(for jobs: [SyncJob]) {
        guard didBootstrap else { return }
        let shouldWatch = Dictionary(
            uniqueKeysWithValues: jobs
                .filter { $0.isEnabled && $0.options.continuous }
                .map { ($0.id, WatcherSignature(sourcePath: $0.sourcePath, debounce: $0.options.debounceSeconds, fallback: $0.options.fallbackScanSeconds, excludes: $0.options.excludedPatterns)) }
        )
        for job in jobs {
            guard let signature = shouldWatch[job.id] else { continue }
            if watchedSignatures[job.id] != signature {
                coordinator.startWatching(job: job)
                watchedSignatures[job.id] = signature
            }
        }
        for id in Array(watchedSignatures.keys) where shouldWatch[id] == nil {
            coordinator.stopWatching(jobID: id)
            watchedSignatures.removeValue(forKey: id)
        }
        if !isComposingNewJob, let selectedJobID, !jobs.contains(where: { $0.id == selectedJobID }) {
            self.selectedJobID = jobs.first?.id
        }
    }

    // MARK: - Lookups

    var jobs: [SyncJob] { store.jobs }

    var selectedJob: SyncJob? {
        guard let selectedJobID else { return nil }
        return store.jobs.first { $0.id == selectedJobID }
    }

    func job(_ id: UUID) -> SyncJob? {
        store.jobs.first { $0.id == id }
    }

    func progress(for jobID: UUID) -> TransferProgress? {
        coordinator.progressByJob[jobID]
    }

    func phase(for jobID: UUID) -> SyncPhase {
        coordinator.progressByJob[jobID]?.phase ?? .idle
    }

    func isRunning(_ jobID: UUID) -> Bool {
        coordinator.isRunning(jobID: jobID)
    }

    func isTransferring(_ jobID: UUID) -> Bool {
        let phase = phase(for: jobID)
        return phase == .transferring || phase == .verifying
    }

    func logs(for jobID: UUID) -> [LogEntry] {
        coordinator.logsByJob[jobID] ?? []
    }

    func conflicts(for jobID: UUID) -> [ConflictInfo] {
        coordinator.conflictsByJob[jobID] ?? []
    }

    func profile(for jobID: UUID) -> LinkProfile? {
        coordinator.profilesByJob[jobID]
    }

    func plan(for jobID: UUID) -> SyncPlan? {
        coordinator.plansByJob[jobID]
    }

    func samples(for jobID: UUID) -> [ThroughputSample] {
        coordinator.throughputSamplesByJob[jobID] ?? []
    }

    func isPreviewing(_ jobID: UUID) -> Bool {
        previewingJobIDs.contains(jobID)
    }

    // MARK: - Job actions

    func select(_ jobID: UUID) {
        isComposingNewJob = false
        selectedJobID = jobID
    }

    func requestAddJob() {
        if isComposingNewJob { return }
        draftJob = SyncJob(name: "", sourcePath: "", destination: Destination(kind: .local))
        clearSheetPlan()
        isComposingNewJob = true
        selectedJobID = nil
    }

    func cancelNewJob() {
        isComposingNewJob = false
        clearSheetPlan()
        selectedJobID = store.jobs.first?.id
    }

    func openEditor(for job: SyncJob) {
        editingJob = job
    }

    func openEditorForSelectedOrNil() {
        editingJob = selectedJob
    }

    func closeEditor() {
        editingJob = nil
    }

    @discardableResult
    func saveDraft(_ job: SyncJob) -> Bool {
        var cleaned = job
        cleaned.name = cleaned.name.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try store.upsert(cleaned)
            selectedJobID = cleaned.id
            lastError = nil
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    func deleteJob(_ jobID: UUID) {
        coordinator.cancel(jobID: jobID)
        coordinator.stopWatching(jobID: jobID)
        watchedSignatures.removeValue(forKey: jobID)
        do {
            try store.remove(id: jobID)
            if selectedJobID == jobID {
                selectedJobID = store.jobs.first?.id
            }
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// `fullCheck` compares every file on the destination instead of trusting the saved record.
    func syncNow(_ job: SyncJob, fullCheck: Bool = false) {
        guard !coordinator.isRunning(jobID: job.id) else { return }
        cancelledJobIDs.remove(job.id)
        Task { [weak self] in
            guard let self else { return }
            await self.coordinator.run(job: job, fullCheck: fullCheck)
            // A user cancel reports "Cancelled" in progress.error; that is not an app error.
            guard !self.cancelledJobIDs.contains(job.id) else { return }
            if let error = self.coordinator.progressByJob[job.id]?.error, !error.isEmpty {
                self.lastError = error
            }
        }
    }

    func syncNowSelected() {
        guard let selectedJob else { return }
        syncNow(selectedJob)
    }

    func pause(_ jobID: UUID) {
        coordinator.pause(jobID: jobID)
    }

    func resume(_ jobID: UUID) {
        guard let job = job(jobID) else { return }
        if coordinator.isRunning(jobID: jobID) {
            coordinator.resume(jobID: jobID)
        } else {
            syncNow(job)
        }
    }

    func cancel(_ jobID: UUID) {
        cancelledJobIDs.insert(jobID)
        coordinator.cancel(jobID: jobID)
    }

    // MARK: - Watchers

    func setContinuous(_ enabled: Bool, for job: SyncJob) {
        var updated = job
        updated.options.continuous = enabled
        do {
            // The store's $jobs sink reconciles watchers from the persisted job.
            try store.upsert(updated)
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    func skipRebuildableFolders(for job: SyncJob) {
        var updated = job
        updated.options.excludedPatterns += job.options.missingRebuildableFolders
        do { try store.upsert(updated) } catch {
            lastError = error.localizedDescription
            return
        }
        guard coordinator.isRunning(jobID: job.id) else { return }
        // Restart with the shorter list; finished files are on record, so nothing is sent twice.
        cancel(job.id)
        Task {
            while coordinator.isRunning(jobID: job.id) { try? await Task.sleep(nanoseconds: 200_000_000) }
            syncNow(updated)
        }
    }

    func toggleContinuous(for job: SyncJob) {
        setContinuous(!job.options.continuous, for: job)
    }

    // MARK: - Plans and profiles

    func previewPlan(for job: SyncJob) async throws -> SyncPlan {
        try await coordinator.previewPlan(for: job)
    }

    func previewPlanInSheet(_ job: SyncJob) {
        sheetPreviewToken += 1
        let token = sheetPreviewToken
        isPreviewingInSheet = true
        sheetPlan = nil
        sheetPlanError = nil
        sheetPreviewTask?.cancel()
        sheetPreviewJobID = job.id
        sheetPreviewTask = Task { [weak self] in
            guard let self else { return }
            let outcome: Result<SyncPlan, Error>
            do {
                outcome = .success(try await self.coordinator.previewPlan(for: job))
            } catch {
                outcome = .failure(error)
            }
            guard token == self.sheetPreviewToken else { return }
            switch outcome {
            case .success(let plan):
                self.sheetPlan = plan
                self.sheetPlanError = nil
            case .failure(let error):
                self.sheetPlan = nil
                self.sheetPlanError = error.localizedDescription
            }
            self.isPreviewingInSheet = false
        }
    }

    func clearSheetPlan() {
        sheetPreviewTask?.cancel()
        sheetPreviewTask = nil
        sheetPreviewToken += 1
        sheetPlan = nil
        sheetPlanError = nil
        isPreviewingInSheet = false
    }

    func refreshPlan(for job: SyncJob) {
        guard !previewingJobIDs.contains(job.id) else { return }
        previewingJobIDs.insert(job.id)
        jobPreviewTasks[job.id] = Task { [weak self] in
            guard let self else { return }
            _ = try? await self.coordinator.previewPlan(for: job)
            self.previewingJobIDs.remove(job.id)
            self.jobPreviewTasks[job.id] = nil
        }
    }

    func cancelPlan(for jobID: UUID) {
        jobPreviewTasks[jobID]?.cancel()
    }

    /// Entries listed so far on the destination while previewing or syncing this job.
    func scanCount(_ jobID: UUID) -> Int? {
        coordinator.scanCountByJob[jobID]
    }

    func isProfiling(_ jobID: UUID) -> Bool {
        profilingJobIDs.contains(jobID)
    }

    func profileLink(for job: SyncJob) {
        guard !profilingJobIDs.contains(job.id) else { return }
        profilingJobIDs.insert(job.id)
        Task { [weak self] in
            guard let self else { return }
            let result = await self.coordinator.profileLink(for: job)
            self.profilingJobIDs.remove(job.id)
            if result == nil {
                self.lastError = "Could not profile the link for \(job.name)"
            }
        }
    }

    func clearLogs(for jobID: UUID) {
        coordinator.clearLogs(jobID: jobID)
    }

    // MARK: - Settings

    func refreshLaunchAtLogin() {
        isLaunchAtLogin = LaunchAtLogin.isEnabled
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            try LaunchAtLogin.set(enabled)
            launchAtLoginError = nil
        } catch {
            launchAtLoginError = error.localizedDescription
        }
        refreshLaunchAtLogin()
    }

    // MARK: - Window helpers

    /// Fronts the main window, or opens a new one: SwiftUI discards a closed window,
    /// so only `openWindow` can bring it back.
    func openMainWindow(_ openWindow: OpenWindowAction) {
        NSApp.activate(ignoringOtherApps: true)
        if let window = NSApp.windows.first(where: {
            $0.canBecomeMain && !($0 is NSPanel) && ($0.isVisible || $0.isMiniaturized)
        }) {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else {
            openWindow(id: "main")
        }
    }

    func dismissLastError() {
        lastError = nil
    }
}
