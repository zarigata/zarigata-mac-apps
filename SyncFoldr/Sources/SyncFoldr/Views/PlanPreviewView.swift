import SwiftUI
import SyncFoldrCore

/// Dry-run plan preview: grouped counts, total bytes and the action table.
struct PlanPreviewView: View {
    @EnvironmentObject private var model: AppModel
    let job: SyncJob

    private var plan: SyncPlan? { model.plan(for: job.id) }
    private var isPreviewing: Bool { model.isPreviewing(job.id) }
    private var isRunning: Bool { model.isRunning(job.id) }

    var body: some View {
        SectionBox(padding: 20) {
            VStack(alignment: .leading, spacing: 14) {
                header

                if let plan {
                    summary(plan)
                    if let warning = plan.warning, !warning.isEmpty {
                        warningRow(warning)
                    }
                    if plan.actions.isEmpty {
                        emptyPlan
                    } else {
                        table(plan)
                    }
                } else if isPreviewing {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                            .tint(Theme.textMuted)
                        Text(scanText(model.scanCount(job.id), long: true))
                            .font(Theme.ui(13))
                            .monospacedDigit()
                            .foregroundStyle(Theme.textSecondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 16)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Not checked yet")
                            .font(Theme.ui(13, .medium))
                            .foregroundStyle(Theme.textSecondary)
                        Text("Lists what the next backup would copy, without writing anything.")
                            .font(Theme.ui(12))
                            .foregroundStyle(Theme.textMuted)
                    }
                    .padding(.vertical, 6)
                }
            }
        }
    }

    private var header: some View {
        SectionHeader("What would be copied") {
            Button {
                if isPreviewing { model.cancelPlan(for: job.id) } else { model.refreshPlan(for: job) }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isPreviewing ? "stop" : "eye")
                        .font(.system(size: 12, weight: .regular))
                    Text(isPreviewing ? "Stop" : "Check now")
                }
            }
            .buttonStyle(SecondaryButtonStyle())
            .disabled(isRunning)
            .help("Dry run: scans both sides and lists actions without writing files")
        }
    }

    private func summary(_ plan: SyncPlan) -> some View {
        let summary = PlanSummary(plan)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(summary.headline)
                    .font(Theme.ui(13, .medium))
                    .foregroundStyle(Theme.textPrimary)
                if summary.breakdown.isEmpty == false {
                    Text(summary.breakdown)
                        .font(Theme.mono(11))
                        .monospacedDigit()
                        .foregroundStyle(Theme.textMuted)
                }
            }
        }
    }

    private func warningRow(_ warning: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 12, weight: .regular))
                .foregroundStyle(Theme.brass)
            Text(warning)
                .font(Theme.ui(12))
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var emptyPlan: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle")
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(Theme.success)
            Text("Everything is already backed up.")
                .font(Theme.ui(13))
                .foregroundStyle(Theme.textSecondary)
        }
        .padding(.vertical, 6)
    }

    // MARK: Table

    private func table(_ plan: SyncPlan) -> some View {
        // First rows only: the totals above cover the rest, and a list of 100k+ rows stalls the window.
        let rows = Array(plan.actions.prefix(200))
        return VStack(spacing: 0) {
            tableHeader
            Hairline()
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(rows) { action in
                        tableRow(action)
                        if action.id != rows.last?.id {
                            Rectangle()
                                .fill(Theme.hairlineSubtle)
                                .frame(height: 1)
                        }
                    }
                }
            }
            .frame(maxHeight: 228)
            .scrollIndicators(.visible)
            if plan.actions.count > rows.count {
                Hairline()
                MetaText("and \((plan.actions.count - rows.count).formatted()) more")
                    .padding(8)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous)
                .fill(Theme.inset)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous)
                .strokeBorder(Theme.hairlineSubtle, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous))
    }

    private var tableHeader: some View {
        HStack(spacing: 10) {
            Text("Action")
                .frame(width: 152, alignment: .leading)
            Text("Path")
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("Size")
                .frame(width: 84, alignment: .trailing)
            Text("Reason")
                .frame(width: 168, alignment: .leading)
        }
        .font(Theme.ui(11, .medium))
        .foregroundStyle(Theme.textMuted)
        .padding(.horizontal, 12)
        .frame(height: 30)
    }

    private func tableRow(_ action: SyncAction) -> some View {
        HStack(spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: action.kind.uiSymbol)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(action.kind == .conflict ? Theme.brass : Theme.textSecondary)
                    .frame(width: 16)
                Text(action.kind.uiTitle)
                    .font(Theme.ui(12))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
            }
            .frame(width: 152, alignment: .leading)

            Text(action.relativePath)
                .font(Theme.mono(11))
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(action.relativePath)

            Text(action.byteSize > 0 ? Fmt.bytes(action.byteSize) : "—")
                .font(Theme.mono(11))
                .monospacedDigit()
                .foregroundStyle(action.byteSize > 0 ? Theme.textSecondary : Theme.textMuted)
                .lineLimit(1)
                .frame(width: 84, alignment: .trailing)

            Text(action.reason)
                .font(Theme.ui(11))
                .foregroundStyle(Theme.textMuted)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: 168, alignment: .leading)
                .help(action.reason)
        }
        .padding(.horizontal, 12)
        .frame(height: 28)
    }
}

/// Compact preview block shown inside the job sheet.
struct PlanPreviewSummary: View {
    let plan: SyncPlan?
    let error: String?
    let isPreviewing: Bool
    var scanned: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if isPreviewing {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Theme.textMuted)
                    Text(scanText(scanned, long: false))
                        .font(Theme.ui(12))
                        .monospacedDigit()
                        .foregroundStyle(Theme.textSecondary)
                }
            } else if let error, !error.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(Theme.danger)
                    Text(error)
                        .font(Theme.ui(12))
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if let plan {
                let summary = PlanSummary(plan)
                VStack(alignment: .leading, spacing: 4) {
                    Text(summary.headline)
                        .font(Theme.ui(13, .medium))
                        .foregroundStyle(Theme.textPrimary)
                    if !summary.breakdown.isEmpty {
                        Text(summary.breakdown)
                            .font(Theme.mono(11))
                            .monospacedDigit()
                            .foregroundStyle(Theme.textMuted)
                    }
                    if let warning = plan.warning, !warning.isEmpty {
                        Text(warning)
                            .font(Theme.ui(12))
                            .foregroundStyle(Theme.brass)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !plan.actions.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(plan.actions.prefix(4)) { action in
                                HStack(spacing: 8) {
                                    Image(systemName: action.kind.uiSymbol)
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundStyle(Theme.textMuted)
                                        .frame(width: 14)
                                    Text(action.relativePath)
                                        .font(Theme.mono(11))
                                        .foregroundStyle(Theme.textSecondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Spacer(minLength: 6)
                                    Text(action.reason)
                                        .font(Theme.ui(11))
                                        .foregroundStyle(Theme.textMuted)
                                        .lineLimit(1)
                                }
                            }
                            if plan.actions.count > 4 {
                                Text("and \(plan.actions.count - 4) more")
                                    .font(Theme.mono(10))
                                    .foregroundStyle(Theme.textMuted)
                            }
                        }
                        .padding(.top, 4)
                    }
                }
            } else {
                Text("Run a preview to see what would change.")
                    .font(Theme.ui(12))
                    .foregroundStyle(Theme.textMuted)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// "Scanning both sides", then a live count once the destination walk reports one.
func scanText(_ scanned: Int?, long: Bool) -> String {
    guard let scanned else { return long ? "Scanning both sides for changes" : "Scanning both sides" }
    return "Scanning: \(scanned.formatted()) items so far"
}
