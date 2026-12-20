import SwiftUI
import SyncFoldrCore

/// Overview: current activity, link meter, and job facts.
struct OverviewSection: View {
    @EnvironmentObject private var model: AppModel
    let job: SyncJob

    private var progress: TransferProgress? { model.progress(for: job.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let progress {
                ProgressPanel(job: job, progress: progress)
            }
            LinkMeterView(job: job)
            JobFactsView(job: job)
        }
    }
}

/// Live progress for the running or last run.
struct ProgressPanel: View {
    @EnvironmentObject private var model: AppModel
    let job: SyncJob
    let progress: TransferProgress

    private var fraction: Double {
        guard progress.totalBytes > 0 else { return 0 }
        return min(1, max(0, Double(progress.transferredBytes) / Double(progress.totalBytes)))
    }

    var body: some View {
        SectionBox(padding: 20) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(progress.phase.uiTitle)
                        .font(Theme.ui(14, .medium))
                        .foregroundStyle(Theme.textPrimary)
                    if progress.totalFiles > 0 {
                        MetaText("\(progress.completedFiles) of \(progress.totalFiles) files")
                    }
                    Spacer(minLength: 8)
                    if progress.phase == .transferring || progress.phase == .verifying {
                        MetaText(Fmt.rate(progress.bytesPerSecond))
                    }
                }

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(Theme.track)
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(progress.phase == .failed ? Theme.danger : Theme.brass)
                            .frame(width: max(0, geo.size.width * (progress.phase == .completed ? 1 : fraction)))
                    }
                }
                .frame(height: 6)
                .animation(.easeOut(duration: 0.18), value: fraction)

                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    if let current = progress.currentFile, !current.isEmpty {
                        Text(current)
                            .font(Theme.mono(11))
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    } else if let message = progress.message, !message.isEmpty {
                        Text(message)
                            .font(Theme.ui(12))
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    if progress.totalBytes > 0 {
                        Text("\(Fmt.bytes(progress.transferredBytes)) of \(Fmt.bytes(progress.totalBytes))")
                            .font(Theme.mono(11))
                            .monospacedDigit()
                            .foregroundStyle(Theme.textMuted)
                    }
                }

                if let error = progress.error, !error.isEmpty {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 12, weight: .regular))
                            .foregroundStyle(Theme.danger)
                        Text(error)
                            .font(Theme.ui(12))
                            .foregroundStyle(Theme.textSecondary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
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
                    ReadingRow(symbol: "arrow.triangle.branch", label: "Conflict policy", value: job.options.conflictPolicy.displayName)
                    ReadingRow(symbol: "clock", label: "Last run", value: job.lastRunAt.map { Fmt.relative($0) } ?? "Never")
                    ReadingRow(
                        symbol: "trash",
                        label: "Deleted versions",
                        value: job.options.keepDeletedVersions ? "Kept in trash" : "Removed"
                    )
                    ReadingRow(
                        symbol: "checkmark.shield",
                        label: "Checksum verification",
                        value: job.options.verifyChecksums ? "On" : "Off"
                    )
                    ReadingRow(
                        symbol: "bolt.horizontal",
                        label: "Continuous sync",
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
                        Text("Excluded patterns")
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
