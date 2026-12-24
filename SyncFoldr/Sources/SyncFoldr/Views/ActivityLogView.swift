import SwiftUI
import SyncFoldrCore

/// Timestamped activity log with level dots and a Clear action.
struct ActivityLogView: View {
    @EnvironmentObject private var model: AppModel
    let job: SyncJob

    /// Newest first, and only what fits a glance: every row is laid out on each update.
    private var entries: [LogEntry] { model.logs(for: job.id).suffix(100).reversed() }

    var body: some View {
        SectionBox(padding: 20) {
            VStack(alignment: .leading, spacing: 14) {
                SectionHeader("Activity") {
                    HStack(spacing: 10) {
                        if !entries.isEmpty {
                            MetaText("\(entries.count)")
                        }
                        Button("Clear") {
                            model.clearLogs(for: job.id)
                        }
                        .buttonStyle(GhostButtonStyle())
                        .disabled(entries.isEmpty)
                    }
                }

                if entries.isEmpty {
                    Text("Backup events appear here as jobs run.")
                        .font(Theme.ui(13))
                        .foregroundStyle(Theme.textSecondary)
                        .padding(.vertical, 6)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                            row(entry)
                            if index < entries.count - 1 {
                                Rectangle()
                                    .fill(Theme.hairlineSubtle)
                                    .frame(height: 1)
                            }
                        }
                    }
                }
            }
        }
    }

    private func row(_ entry: LogEntry) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(Fmt.clock(entry.date))
                .font(Theme.mono(11))
                .monospacedDigit()
                .foregroundStyle(Theme.textMuted)
                .frame(width: 62, alignment: .leading)
            Circle()
                .fill(entry.level.dotColor)
                .frame(width: 5, height: 5)
                .offset(y: -1)
            Text(entry.message)
                .font(Theme.ui(12))
                .foregroundStyle(entry.level == .error ? Theme.textPrimary : Theme.textSecondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 7)
    }
}
