import SwiftUI
import SyncFoldrCore

/// Conflicts resolved during the last run, with the policy outcome and saved copy.
struct ConflictsView: View {
    @EnvironmentObject private var model: AppModel
    let job: SyncJob

    private var conflicts: [ConflictInfo] { model.conflicts(for: job.id) }

    var body: some View {
        SectionBox(padding: 20) {
            VStack(alignment: .leading, spacing: 14) {
                SectionHeader("Conflicts") {
                    if !conflicts.isEmpty {
                        MetaText("\(conflicts.count)")
                    }
                }

                if conflicts.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle")
                            .font(.system(size: 13, weight: .regular))
                            .foregroundStyle(Theme.textMuted)
                        Text("No conflicts in the last run")
                            .font(Theme.ui(13))
                            .foregroundStyle(Theme.textSecondary)
                    }
                    .padding(.vertical, 6)
                } else {
                    VStack(spacing: 0) {
                        ForEach(conflicts) { conflict in
                            row(conflict)
                            if conflict.id != conflicts.last?.id {
                                Rectangle()
                                    .fill(Theme.hairlineSubtle)
                                    .frame(height: 1)
                            }
                        }
                    }
                }
                Text("Policy: \(job.options.conflictPolicy.displayName). Losing versions are kept as sibling conflict copies.")
                    .font(Theme.ui(11))
                    .foregroundStyle(Theme.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func row(_ conflict: ConflictInfo) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.brass)
                    .frame(width: 16)
                Text(conflict.relativePath)
                    .font(Theme.mono(12))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(conflict.relativePath)
                Spacer(minLength: 8)
                Text(conflict.resolution)
                    .font(Theme.ui(12))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
            }

            HStack(alignment: .firstTextBaseline, spacing: 16) {
                MetaText("this Mac \(Fmt.stamp(conflict.sourceModified)) · \(Fmt.bytes(conflict.sourceSize))")
                MetaText("destination \(Fmt.stamp(conflict.destinationModified)) · \(Fmt.bytes(conflict.destinationSize))")
            }
            .padding(.leading, 26)

            if let savedAs = conflict.savedAs, !savedAs.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("Saved as")
                        .font(Theme.ui(11))
                        .foregroundStyle(Theme.textMuted)
                    Text(savedAs)
                        .font(Theme.mono(11))
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(savedAs)
                }
                .padding(.leading, 26)
            }
        }
        .padding(.vertical, 10)
    }
}
