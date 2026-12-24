# SyncFoldr Core API contract (v1)

This file is the single source of truth for the boundary between `SyncFoldrCore` (worker 1) and the SwiftUI app `SyncFoldr` (worker 2). Both workers run concurrently and must follow these names and signatures exactly. Do not rename anything here without updating this file and the other side.

## Package layout and toolchain

- `Package.swift`: `swift-tools-version: 5.10`, `platforms: [.macOS(.v14)]`, `swiftLanguageVersions: [.v5]` (Swift 5 language mode for lenient concurrency checking under Swift 6.4).
- Library product/target `SyncFoldrCore` at `Sources/SyncFoldrCore`.
- Executable product/target `SyncFoldr` at `Sources/SyncFoldr`, depends on `SyncFoldrCore`.
- Test target `SyncFoldrCoreTests` at `Tests/SyncFoldrCoreTests`, depends on `SyncFoldrCore`.
- App Support root: `~/Library/Application Support/SyncFoldr/` (jobs.json, manifests/<jobID>.json, mounts/<hash>, trash/<jobID>/<timestamp>/).

## Models (all `public`, all `Sendable`; structs `Codable, Hashable`)

```swift
public enum DestinationKind: String, Codable, CaseIterable, Sendable { case local, smb, sftp }

public struct SMBConfig: Codable, Hashable, Sendable {
    public var host: String
    public var share: String
    public var username: String
    public var subpath: String          // path inside share, may be ""
    public init(host: String, share: String, username: String, subpath: String = "")
}

public struct SFTPConfig: Codable, Hashable, Sendable {
    public var host: String
    public var port: Int                // default 22
    public var username: String
    public var remotePath: String       // absolute remote path
    public var identityFile: String?    // optional private key path
    public init(host: String, port: Int = 22, username: String, remotePath: String, identityFile: String? = nil)
}

public struct Destination: Codable, Hashable, Sendable {
    public var kind: DestinationKind
    public var localPath: String?       // .local only
    public var smb: SMBConfig?          // .smb only
    public var sftp: SFTPConfig?        // .sftp only
    public init(kind: DestinationKind, localPath: String? = nil, smb: SMBConfig? = nil, sftp: SFTPConfig? = nil)
}

public extension Destination {
    var displayPath: String { get }     // For .local: localPath
                                        // For .smb: "smb://host/share/subpath"
                                        // For .sftp: "user@host:remotePath"
}

public enum ConflictPolicy: String, Codable, CaseIterable, Sendable {
    case keepBoth, preferSource, preferDestination, newestWins
    public var displayName: String { get } // "Keep both", "Prefer this Mac", "Prefer destination", "Newest wins"
}

public struct JobOptions: Codable, Hashable, Sendable {
    public var conflictPolicy: ConflictPolicy   // default .newestWins
    public var pullDestinationEdits: Bool?      // default nil = pure backup
    public var excludedPatterns: [String]       // default systemNoise + rebuildableFolders
    public var continuous: Bool                 // default false
    public var debounceSeconds: Double          // default 2.0
    public var fallbackScanSeconds: Double      // default 300
    public var verifyChecksums: Bool            // default true
    public var maxConcurrency: Int?             // default nil = automatic
    public init(conflictPolicy: ConflictPolicy = .newestWins,
                pullDestinationEdits: Bool? = nil,
                excludedPatterns: [String] = JobOptions.systemNoise + JobOptions.rebuildableFolders,
                continuous: Bool = false,
                debounceSeconds: Double = 2.0,
                fallbackScanSeconds: Double = 300,
                verifyChecksums: Bool = true,
                maxConcurrency: Int? = nil)
}

public struct SyncJob: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var sourcePath: String
    public var destination: Destination
    public var options: JobOptions
    public var createdAt: Date
    public var lastRunAt: Date?
    public var isEnabled: Bool
    public init(id: UUID = UUID(), name: String, sourcePath: String,
                destination: Destination, options: JobOptions = JobOptions(),
                createdAt: Date = Date(), lastRunAt: Date? = nil, isEnabled: Bool = true)
}
```

## Scan, plan, progress, link, log types

```swift
public struct FileEntry: Codable, Hashable, Sendable {
    public var relativePath: String
    public var isDirectory: Bool
    public var isSymlink: Bool
    public var size: Int64
    public var modified: Date
    public init(relativePath: String, isDirectory: Bool = false, isSymlink: Bool = false, size: Int64 = 0, modified: Date = .distantPast)
}

public struct DiskSpace: Codable, Hashable, Sendable {
    public var freeBytes: Int64
    public var totalBytes: Int64
    public init(freeBytes: Int64, totalBytes: Int64)
}

public enum SyncActionKind: String, Codable, Sendable {
    case copyToDestination, copyToSource, conflict
}

public struct SyncAction: Codable, Hashable, Sendable, Identifiable {
    public var id: String { kind.rawValue + ":" + relativePath }
    public var kind: SyncActionKind
    public var relativePath: String
    public var byteSize: Int64
    public var reason: String
    public init(kind: SyncActionKind, relativePath: String, byteSize: Int64 = 0, reason: String = "")
}

public struct SyncPlan: Codable, Sendable {
    public var jobID: UUID
    public var actions: [SyncAction]
    public var totalBytes: Int64
    public var warning: String?
    public init(jobID: UUID, actions: [SyncAction], totalBytes: Int64 = 0, warning: String? = nil)
}

public struct ConflictInfo: Codable, Hashable, Sendable, Identifiable {
    public var id: String { relativePath }
    public var relativePath: String
    public var sourceModified: Date
    public var destinationModified: Date
    public var sourceSize: Int64
    public var destinationSize: Int64
    public var resolution: String       // "Kept both", "Took this Mac's version", "Took destination's version", "Newer version wins"
    public var savedAs: String?         // conflict-copy relative path, if any
    public init(relativePath: String, sourceModified: Date, destinationModified: Date,
                sourceSize: Int64, destinationSize: Int64, resolution: String, savedAs: String? = nil)
}

public enum SyncPhase: String, Codable, Sendable {
    case idle, scanning, planning, transferring, verifying, paused, completed, failed
}

public struct TransferProgress: Codable, Hashable, Sendable {
    public var jobID: UUID
    public var phase: SyncPhase
    public var completedFiles: Int
    public var totalFiles: Int
    public var transferredBytes: Int64
    public var totalBytes: Int64
    public var bytesPerSecond: Double
    public var currentFile: String?
    public var message: String?
    public var error: String?
    public init(jobID: UUID, phase: SyncPhase = .idle, completedFiles: Int = 0, totalFiles: Int = 0,
                transferredBytes: Int64 = 0, totalBytes: Int64 = 0, bytesPerSecond: Double = 0,
                currentFile: String? = nil, message: String? = nil, error: String? = nil)
}

public struct ThroughputSample: Codable, Hashable, Sendable, Identifiable {
    public var id: Date { timestamp }
    public var timestamp: Date
    public var bytesPerSecond: Double
    public init(timestamp: Date = Date(), bytesPerSecond: Double)
}

public enum LinkClass: String, Codable, Sendable {
    case localSSD, localHDD, smbLAN, sftp, slow, unknown
    public var displayName: String { get } // e.g. "Local SSD", "Local disk", "SMB share", "SFTP", "Slow link", "Unknown"
}

public struct LinkProfile: Codable, Hashable, Sendable {
    public var backendKind: DestinationKind
    public var interfaceName: String?
    public var linkSpeedMbps: Double?       // from getifaddrs AF_LINK baudrate if available, else nil
    public var measuredWriteMBps: Double
    public var measuredReadMBps: Double
    public var latencyMs: Double
    public var freeBytes: Int64
    public var totalBytes: Int64
    public var recommendedConcurrency: Int
    public var recommendedChunkBytes: Int
    public var linkClass: LinkClass
    public var capturedAt: Date
    public init(backendKind: DestinationKind, interfaceName: String? = nil, linkSpeedMbps: Double? = nil,
                measuredWriteMBps: Double, measuredReadMBps: Double, latencyMs: Double,
                freeBytes: Int64, totalBytes: Int64, recommendedConcurrency: Int,
                recommendedChunkBytes: Int, linkClass: LinkClass, capturedAt: Date = Date())
}

public enum LogLevel: String, Codable, Sendable { case info, warning, error }

public struct LogEntry: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var date: Date
    public var level: LogLevel
    public var message: String
    public init(date: Date = Date(), level: LogLevel = .info, message: String)
}

public struct ManifestEntry: Codable, Hashable, Sendable {
    public var relativePath: String
    public var size: Int64
    public var modified: Date
    public var sha256: String
    public init(relativePath: String, size: Int64, modified: Date, sha256: String = "")
}

public struct SyncManifest: Codable, Sendable {
    public var jobID: UUID
    public var lastSyncedAt: Date?
    public var source: [String: ManifestEntry]       // keyed by relativePath
    public var destination: [String: ManifestEntry]  // keyed by relativePath
    public init(jobID: UUID, lastSyncedAt: Date? = nil,
                source: [String: ManifestEntry] = [:], destination: [String: ManifestEntry] = [:])
}
```

## Backends

Backends address files by POSIX relative path from the backend root, using `/` separators. Local root = `sourcePath`? No: destination local root = `destination.localPath`; source scanning is local via `LocalScanner`. SMB root = mount point + `subpath`; SFTP root = `remotePath`. A backend instance is created per sync and connected before use, disconnected when done (SMB unmounts its private mount).

```swift
public protocol SyncBackend: AnyObject {
    var kind: DestinationKind { get }
    var displayPath: String { get }
    func connect() async throws
    func disconnect() async
    /// Recursive file list (files only, relative paths). May include hidden files; the planner filters.
    func listTree() async throws -> [FileEntry]
    func diskSpace() async throws -> DiskSpace
    /// Partial path for relativePath, e.g. "dir/.<hash>.syncfoldr-part".
    func partialPath(for relativePath: String) -> String
    /// Size in bytes of an existing partial file, 0 if none.
    func partialSize(for relativePath: String) -> Int64
    /// Stream localURL into the backend partial file for relativePath. If a partial exists and
    /// resumeOffset > 0, append starting at resumeOffset; otherwise start over. Calls progress
    /// with cumulative bytes written. Does NOT rename to the final path.
    func upload(_ localURL: URL, to relativePath: String, resumeOffset: Int64,
                progress: @escaping @Sendable (Int64) -> Void) async throws
    /// Stream backend file relativePath into localTempURL (partial local file). Resume at resumeOffset
    /// (append) when > 0, else overwrite. Calls progress with cumulative bytes written.
    /// Does NOT move the temp file into the source folder.
    func download(_ relativePath: String, to localTempURL: URL, resumeOffset: Int64,
                  progress: @escaping @Sendable (Int64) -> Void) async throws
    /// SHA-256 hex of the backend PARTIAL file for relativePath. Throws if the partial does not exist.
    func sha256(partialFor relativePath: String) async throws -> String
    /// fsync/close and atomically rename the partial file over the final relativePath.
    func commitPartial(_ relativePath: String) async throws
    func moveItem(from: String, to: String) async throws
    func removeItem(_ relativePath: String) async throws
    func createDirectory(_ relativePath: String) async throws
    func removeDirectory(_ relativePath: String) async throws
}

public enum BackendFactory {
    public static func make(for destination: Destination) throws -> SyncBackend
}

public enum LocalScanner {
    /// Recursive scan of files under root (skips directories, symlinks flagged). Applies exclude patterns.
    public static func scan(root: URL, excludedPatterns: [String]) throws -> [FileEntry]
    /// Same for a single tree without excludes, used by LocalBackend.
    public static func scanTree(root: URL) throws -> [FileEntry]
}

public enum PathValidator {
    /// Rejects empty/missing paths, source that is not a directory, source == destination,
    /// destination inside source or source inside destination, missing SMB/SFTP fields.
    public static func validate(sourcePath: String, destination: Destination) throws
}

public enum Keychain {
    public static let smbService = "com.syncfoldr.smb"
    public static let sftpService = "com.syncfoldr.sftp"
    public static func smbAccount(_ config: SMBConfig) -> String  // "user@host/share"
    public static func setPassword(_ password: String, service: String, account: String) throws
    public static func password(service: String, account: String) throws -> String?
    public static func deletePassword(service: String, account: String) throws
}
```

Backend notes:
- `LocalBackend`: root is an absolute folder path. Upload writes partial via FileHandle, resumes, fsyncs; commit is `rename(2)` / `FileManager.replaceItemAt`; sha256 streams the file in chunks.
- `SMBBackend`: `connect()` reads the password via `Keychain.password(service: Keychain.smbService, account: Keychain.smbAccount(config))`, creates `~/Library/Application Support/SyncFoldr/mounts/<sha256-prefix>` if needed, mounts with `/sbin/mount_smbfs //user:password@host/share <mount>` when not already mounted, then delegates everything to a `LocalBackend` rooted at `<mount>/<subpath>`. `disconnect()` unmounts with `/usr/bin/umount` if it mounted it (ignore "not mounted" errors). Never log the password.
- `SFTPBackend`: uses `/usr/bin/ssh` and `/usr/bin/sftp` with `-o BatchMode=yes -o ConnectTimeout=10`, optional `-p port` and `-i identityFile`. Upload uses sftp `reput` (resumes remote partial automatically); download uses `reget` into `localTempURL` (resume); sha256 of partial via `ssh ... 'shasum -a 256 -- <quoted path>'`; commit via sftp `rename`; list via `ssh ... 'find <root> -type f ...'` or `ls -lR`; disk space via `df -kP`. Quote all remote paths for the remote shell. If a partial does not exist, `partialSize` returns 0. Password auth is not supported (SSH keys/agent only) — surface a clear error.

## JobStore, coordinator, watcher

```swift
@MainActor
public final class JobStore: ObservableObject {
    public static let shared: JobStore
    @Published public var jobs: [SyncJob]
    public let baseDirectory: URL
    public init(baseDirectory: URL? = nil)                 // default App Support/SyncFoldr
    public func upsert(_ job: SyncJob) throws
    public func remove(id: UUID) throws
    public func save() throws
    public func loadManifest(for jobID: UUID) -> SyncManifest
    public func saveManifest(_ manifest: SyncManifest, for jobID: UUID) throws
}

@MainActor
public final class SyncCoordinator: ObservableObject {
    public static let shared: SyncCoordinator
    @Published public private(set) var progressByJob: [UUID: TransferProgress]
    @Published public private(set) var plansByJob: [UUID: SyncPlan]
    @Published public private(set) var conflictsByJob: [UUID: [ConflictInfo]]
    @Published public private(set) var profilesByJob: [UUID: LinkProfile]
    @Published public private(set) var logsByJob: [UUID: [LogEntry]]
    @Published public private(set) var throughputSamplesByJob: [UUID: [ThroughputSample]]
    public init(store: JobStore = .shared)
    /// Dry scan + plan only. Connects the backend (mounts SMB), never writes files.
    public func previewPlan(for job: SyncJob) async throws -> SyncPlan
    /// Full sync. Measures the link (updates profilesByJob), plans, transfers with retries,
    /// resolves conflicts, moves deletions to trash when enabled, updates manifest and
    /// job.lastRunAt in the store, updates all published state and logs.
    public func run(job: SyncJob, dryRun: Bool = false) async
    /// Measures the link and stores it in profilesByJob. Returns nil on failure.
    public func profileLink(for job: SyncJob) async -> LinkProfile?
    public func pause(jobID: UUID)
    public func resume(jobID: UUID)
    public func cancel(jobID: UUID)
    public func isRunning(jobID: UUID) -> Bool
    /// FSEvents watcher on sourcePath with debounce + fallback timer; triggers run(job:) when idle.
    public func startWatching(job: SyncJob)
    public func stopWatching(jobID: UUID)
    public func clearLogs(jobID: UUID)
}
```

## Sync semantics (must be implemented and tested)

Backup. Base = manifest of what was already copied. Files are compared by size + modified date (mtime tolerance 1s). If only the date changed and the SHA-256 still matches the manifest, nothing is sent. Any path ending in `.syncfoldr-part` is always excluded.

**No action ever deletes a file on either side.** Per file:
- In source only -> `copyToDestination`, whether it is new or went missing on the destination.
- In destination only -> no action. With `pullDestinationEdits`, a file that is new or changed there -> `copyToSource`; one that was deleted on this Mac stays on the destination and is not copied back.
- Both exist: source changed, or both differ -> `copyToDestination`; only destination changed -> no action. With `pullDestinationEdits`: only destination changed -> `copyToSource`; both changed -> `conflict`.
- Source == destination: plan has no actions and a warning.

Destination record: a run walks the destination when there is no record, when the last walk is over 7 days old, when `fullCheck` is set, with `pullDestinationEdits`, or when any of 8 random recorded files is missing or has another size. Otherwise the manifest stands in for the listing.

Conflict execution (never lose data):
- `keepBoth`: keep source version at relPath on both sides; move the destination version to a sibling conflict copy named `<stem> (conflict YYYY-MM-DD HH-mm-ss).<ext>` (no extension -> no trailing dot) on both sides.
- `preferSource`: overwrite destination with source. No sibling copy; the old version is kept as above.
- `preferDestination`: overwrite source with destination. No sibling copy; the old version is kept as above.
- `newestWins`: newer mtime becomes the main version on both sides; the older version is saved as a conflict copy on both sides.
- Record a `ConflictInfo` in `conflictsByJob[job.id]` for every conflict.

Old versions (never pruned):
- Destination: before a new version lands, whatever is at that path moves to `_SyncFoldr Versions/<job name>/<YYYY-MM-DD HH-mm-ss>/<relPath>`.
- This Mac: before a file is replaced, it is copied to `~/Library/Application Support/SyncFoldr/trash/<jobID>/<timestamp>/<relPath>`.

Transfers:
- Upload: local file -> backend partial (resumed from `partialSize` capped at local size) -> compute local SHA-256 -> `sha256(partialFor:)` -> if verifyChecksums and mismatch, remove partial and retry once; else `commitPartial`. Never overwrite the final destination path until verification passes.
- Download: backend file -> local temp in the source directory (`.<name>.syncfoldr-part` or similar, excluded from scans) resumed from existing temp size, verify local SHA-256 against `backend.sha256(partialFor:)`? For destination final hash, compute destination hash before download via backend by... Backend has no `sha256(of:)` for final. Add `func sha256(of relativePath: String) async throws -> String` to the protocol too (hash of final file). Then verify temp local hash == remote final hash, then atomically rename temp over local source path.
- Retries: up to 2 retries with short backoff per file; failures are logged and reported in `progress.error` at the end without aborting other files.
- Concurrency: worker pool sized from LinkProfile.recommendedConcurrency (or `job.options.maxConcurrency`), with a minimum of 1. Transfers run as a task group; progress is aggregated and published on the main actor at most ~10x/second; a 1s timer appends a `ThroughputSample` while transferring (keep last 120).
- Pause/cancel: cooperative; pause waits for in-flight chunk operations and leaves partial files for resume. `resume(jobID:)` continues the pending plan (or simply re-runs the job). `cancel` stops and leaves partials.
- Order: files edited in the last 30 days first, then small before large.
- Lost destination: phase `waiting`, reconnect with backoff (5 s to 5 min) until it works or the user cancels, then carry on. A file gets 3 such retries. A full destination stops the run.
- Manifest: each finished file is appended to `manifests/<jobID>.journal`, so a crash or quit loses no progress. Runs that walked the destination fold the journal into the JSON file. `lastSyncedAt` on completion. Update `store.upsert(job)` with `lastRunAt`.
- Path safety: every action.relativePath is validated to stay inside the root (no absolute paths, no `..` components, no NUL); reject otherwise.
- First run on existing identical trees records baseline without copying.

## Link profiling and tuning

- `LinkProfiler`: `getifaddrs` AF_LINK for interface name + baudrate (when available); `statfs` for free/total (via backend.diskSpace); latency from a tiny round-trip (write/fsync/read of a small file in a temporary hidden folder `.syncfoldr-probe`, removed afterward; for SFTP use ssh round-trip time); write benchmark ~4 MiB sequential with fsync; read benchmark reading it back. Derive `LinkClass` and `AdaptiveTuning` recommendation: local SSD 4-8 workers / 4 MiB chunks, local HDD 2 / 1 MiB, SMB LAN 4 / 1-2 MiB, SFTP 2-4 / 512 KiB-1 MiB, slow (<5 MB/s or latency >150ms) 1-2 / 256-512 KiB. Keep the probe small and fast (<3s typical); cap worker count to 1-8 and chunk 256 KiB-8 MiB.
- Profiling failure (e.g. no write permission) must not crash; log warning and return nil.

## Watcher

- `FolderWatcher` (FSEvents via `FSEventStreamCreate` on `sourcePath`, latency ~0.3s, debounce `job.options.debounceSeconds`) calls `onChange` on a background queue; `SyncCoordinator.startWatching(job:)` creates watcher + DispatchSourceTimer fallback every `fallbackScanSeconds`; triggers `run(job:)` only when that job is not already running, coalescing bursts.

## Testing (worker 1)

Use Swift Testing (`import Testing`, `@Test`, `#expect`) or XCTest — either is fine. Temp dirs via `FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)`. Required coverage:
- Planner: new/changed/deleted on both sides, conflict, first-run baseline, excludes and `.syncfoldr-part`, unchanged no-op.
- Conflict naming, each policy outcome.
- Deletions on either side never propagate; replaced versions are kept.
- LocalBackend: upload resume from partial, sha256 verify, commit, download, move/remove, disk space.
- Coordinator end-to-end with local temp source + destination: initial copy, bidirectional edits, conflict copy, missing files, destination lost mid-run, manifest persistence, pause/cancel not corrupting files.
- AdaptiveTuning ranges and LinkClass mapping.
- PathValidator rejects source == destination, destination inside source, missing SMB/SFTP fields.
- Keychain round-trip under a unique test service (clean up), skipped if Keychain is unavailable.
- SFTP command/quoting builder unit test if shell builders are separated.

Run `swift build --target SyncFoldrCore` and `swift test` (Swift tests only build Core + tests; the executable may be mid-write by worker 2, so if the executable target fails to compile, do not touch `Sources/SyncFoldr` — run `swift test --filter SyncFoldrCoreTests` or `swift build --target SyncFoldrCore` instead). Report a concise summary: files, test count, anything left.

## Known non-goals (v1)

No block-level delta sync, no cloud providers, no SFTP password auth, no background LaunchAgent (menu-bar app + Launch at Login only), no SMB1, no sandboxing, no iOS app.
