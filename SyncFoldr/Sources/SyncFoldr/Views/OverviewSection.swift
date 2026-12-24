import SwiftUI
import SyncFoldrCore

/// The answer to "is my stuff safe?": one sentence, what is stored, and progress while copying.
struct BackupStatusView: View {
    @EnvironmentObject private var model: AppModel
    let job: SyncJob

    private var progress: TransferProgress? { model.progress(for: job.id) }
    private var phase: SyncPhase { model.phase(for: job.id) }
    private var safe: SyncCoordinator.SafeTotals? { model.coordinator.safeByJob[job.id] }
    private var isCopying: Bool { [.transferring, .verifying, .waiting, .paused].contains(phase) }

    var body: some View {
        SectionBox(padding: 24) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Image(systemName: symbol)
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(tint)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(headline)
                            .font(Theme.ui(20, .semibold))
                            .foregroundStyle(Theme.textPrimary)
                        Text(storedLine)
                            .font(Theme.ui(13))
                            .monospacedDigit()
                            .foregroundStyle(Theme.textSecondary)
                    }
                }

                if let progress, isCopying, progress.totalFiles > 0 {
                    ProgressView(value: progress.fraction)
                        .tint(phase == .transferring ? Theme.brass : Theme.textMuted)
                        .accessibilityLabel("Backup progress")
                    HStack(spacing: 12) {
                        Text("\(progress.completedFiles.formatted()) of \(progress.totalFiles.formatted()) files · " +
                             "\(Fmt.bytes(progress.transferredBytes)) of \(Fmt.bytes(progress.totalBytes))")
                            .foregroundStyle(Theme.textSecondary)
                        Spacer(minLength: 8)
                        if phase == .transferring {
                            Text(Fmt.rate(progress.bytesPerSecond))
                                .foregroundStyle(Theme.textMuted)
                        }
                    }
                    .font(Theme.ui(12))
                    .monospacedDigit()
                    if let file = progress.currentFile, !file.isEmpty {
                        MetaText(file)
                    }
                }

                if let detail {
                    Text(detail)
                        .font(Theme.ui(12))
                        .foregroundStyle(Theme.textSecondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Text("Files are never deleted. When a file changes, the old one is kept in “\(Trash.destinationFolderName)”.")
                    .font(Theme.ui(11))
                    .foregroundStyle(Theme.textMuted)
            }
        }
    }

    private var headline: String {
        switch phase {
        case .scanning, .planning: return "Looking for changes"
        case .transferring, .verifying:
            guard let left = progress?.secondsLeft() else { return "Backing up" }
            return "Backing up, \(Fmt.timeLeft(left)) left"
        case .waiting: return "Waiting for \(destinationName)"
        case .paused: return "Paused"
        case .failed: return progress?.error == "Cancelled" ? "Stopped before finishing" : "Needs your attention"
        case .completed: return "Everything is backed up"
        case .idle:
            guard let safe, safe.files > 0 else { return "Not backed up yet" }
            return "Ready"
        }
    }

    private var storedLine: String {
        var parts: [String] = []
        if let safe, safe.files > 0 {
            parts.append("\(safe.files.formatted()) files (\(Fmt.bytes(safe.bytes))) on \(destinationName)")
        }
        if phase == .scanning, let count = model.scanCount(job.id) {
            parts.append("\(count.formatted()) items checked so far")
        }
        parts.append(job.lastRunAt.map { "last finished \(Fmt.relative($0))" } ?? "no backup has finished yet")
        return parts.joined(separator: " · ")
    }

    /// Only what needs explaining: an error, or why it is waiting.
    private var detail: String? {
        if phase == .failed, progress?.error != "Cancelled" { return progress?.error }
        return phase == .waiting ? progress?.message : nil
    }

    private var destinationName: String {
        switch job.destination.kind {
        case .local: return ((job.destination.localPath ?? "") as NSString).lastPathComponent
        case .smb: return job.destination.smb?.share ?? "the NAS"
        case .sftp: return job.destination.sftp?.host ?? "the server"
        }
    }

    private var symbol: String {
        switch phase {
        case .completed: return "checkmark.shield"
        case .failed: return "exclamationmark.triangle"
        case .waiting: return "wifi.exclamationmark"
        case .paused: return "pause.circle"
        case .idle: return "externaldrive"
        default: return "arrow.up.circle"
        }
    }

    private var tint: Color {
        switch phase {
        case .completed: return Theme.success
        case .failed: return Theme.danger
        case .waiting, .paused: return Theme.warning
        case .idle: return Theme.textMuted
        default: return Theme.brass
        }
    }
}

/// Offered to jobs made before these folders were skipped by default.
struct SkipRebuildableView: View {
    @EnvironmentObject private var model: AppModel
    let job: SyncJob

    var body: some View {
        SectionBox(padding: 16) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Make this backup much smaller")
                        .font(Theme.ui(13, .medium))
                        .foregroundStyle(Theme.textPrimary)
                    Text("Skip folders your tools can recreate: \(job.options.missingRebuildableFolders.joined(separator: ", ")). Copies already made stay.")
                        .font(Theme.ui(12))
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Button("Skip them") { model.skipRebuildableFolders(for: job) }
                    .buttonStyle(SecondaryButtonStyle())
            }
        }
    }
}

/// Quiet facts about the job: endpoints, options, last run.
struct JobFactsView: View {
    @EnvironmentObject private var model: AppModel
    let job: SyncJob

    var body: some View {
        SectionBox(padding: 20) {
            VStack(alignment: .leading, spacing: 14) {
                SectionHeader("Job details")

                LazyVGrid(
                    columns: [
                        GridItem(.flexible(minimum: 240), spacing: 28, alignment: .leading),
                        GridItem(.flexible(minimum: 240), spacing: 28, alignment: .leading),
                    ],
                    alignment: .leading,
                    spacing: 12
                ) {
                    ReadingRow(symbol: "folder", label: "This Mac", value: job.sourcePath, secondary: nil)
                    ReadingRow(symbol: job.destination.kind.uiSymbol, label: "Destination", value: job.destination.displayPath)
                    ReadingRow(symbol: "arrow.left", label: "Edits on destination",
                               value: job.options.pullDestinationEdits == true ? "Copied back" : "Left there")
                    ReadingRow(symbol: "clock", label: "Last run", value: job.lastRunAt.map { Fmt.relative($0) } ?? "Never")
                    ReadingRow(
                        symbol: "checkmark.shield",
                        label: "Checksum verification",
                        value: job.options.verifyChecksums ? "On" : "Off"
                    )
                    ReadingRow(
                        symbol: "bolt.horizontal",
                        label: "Automatic",
                        value: job.options.continuous ? "On" : "Off",
                        secondary: job.options.continuous ? "\(Fmt.editableSeconds(job.options.debounceSeconds)) s debounce" : nil
                    )
                    ReadingRow(
                        symbol: "square.stack.3d.up",
                        label: "Max concurrency",
                        value: job.options.maxConcurrency.map { "\($0)" } ?? "Automatic"
                    )
                }

                if !job.options.excludedPatterns.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Skipped")
                            .font(Theme.ui(12))
                            .foregroundStyle(Theme.textMuted)
                        Text(job.options.excludedPatterns.joined(separator: "  "))
                            .font(Theme.mono(11))
                            .foregroundStyle(Theme.textSecondary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }
}
