import SwiftUI
import SyncFoldrCore

/// 260 pt sidebar: wordmark, job rows, and the Add job action.
struct SidebarView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            wordmark
                .padding(.horizontal, 16)
                .padding(.top, 18)
                .padding(.bottom, 14)

            Hairline()

            jobsArea
                .padding(.top, 10)

            Spacer(minLength: 0)

            Hairline()

            addJobButton
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
        }
        .frame(width: 260)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.sidebar)
    }

    private var wordmark: some View {
        HStack(spacing: 10) {
            LinkIndicator(
                sourceSymbol: "laptopcomputer",
                destinationSymbol: "externaldrive",
                isTransferring: false,
                boxSize: 26,
                symbolSize: 12,
                spacing: 4,
                tickWidth: 12
            )
            Text("SyncFoldr")
                .font(Theme.ui(15, .semibold))
                .foregroundStyle(Theme.textPrimary)
            Spacer(minLength: 0)
            MetaText("\(model.jobs.count)")
                .accessibilityLabel("\(model.jobs.count) jobs")
        }
    }

    @ViewBuilder
    private var jobsArea: some View {
        if model.jobs.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("No sync jobs yet")
                    .font(Theme.ui(13, .medium))
                    .foregroundStyle(Theme.textSecondary)
                Text("Add a folder pair to begin.")
                    .font(Theme.ui(12))
                    .foregroundStyle(Theme.textMuted)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
        } else {
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(model.jobs) { job in
                        SidebarRow(
                            job: job,
                            phase: model.phase(for: job.id),
                            isSelected: model.selectedJobID == job.id && !model.isComposingNewJob,
                            onSelect: { model.select(job.id) },
                            onSyncNow: { model.syncNow(job) },
                            onPause: { model.pause(job.id) },
                            onResume: { model.resume(job.id) }
                        )
                        .contextMenu {
                            Button("Sync now") { model.syncNow(job) }
                                .disabled(model.isRunning(job.id))
                            if model.phase(for: job.id) == .paused {
                                Button("Resume") { model.resume(job.id) }
                            } else if model.isRunning(job.id) {
                                Button("Pause") { model.pause(job.id) }
                                Button("Cancel") { model.cancel(job.id) }
                            }
                            Divider()
                            Button(job.options.continuous ? "Stop watching" : "Watch for changes") {
                                model.toggleContinuous(for: job)
                            }
                            Divider()
                            Button("Edit job") { model.openEditor(for: job) }
                            Button("Delete job", role: .destructive) { model.deleteJob(job.id) }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
            }
            .scrollIndicators(.never)
        }
    }

    private var addJobButton: some View {
        Button {
            model.requestAddJob()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "plus")
                    .font(.system(size: 12, weight: .medium))
                Text("Add job")
                Spacer(minLength: 0)
            }
        }
        .buttonStyle(SidebarAddButtonStyle())
    }
}

// MARK: - Rows

struct SidebarRow: View {
    let job: SyncJob
    let phase: SyncPhase
    let isSelected: Bool
    let onSelect: () -> Void
    let onSyncNow: () -> Void
    let onPause: () -> Void
    let onResume: () -> Void

    @State private var hovering = false

    private var isRunning: Bool {
        phase.isInFlight && phase != .paused
    }

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 10) {
                LinkIndicator(
                    sourceSymbol: "laptopcomputer",
                    destinationSymbol: job.destination.kind.uiSymbol,
                    isTransferring: phase == .transferring,
                    boxSize: 22,
                    symbolSize: 11,
                    spacing: 3,
                    tickWidth: 10
                )
                VStack(alignment: .leading, spacing: 1) {
                    Text(job.name.isEmpty ? "Untitled job" : job.name)
                        .font(Theme.ui(13, .medium))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text(subtitle)
                        .font(Theme.mono(10, .regular))
                        .foregroundStyle(Theme.textMuted)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 6)
                trailingControl
            }
            .padding(.horizontal, 10)
            .frame(height: 34)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
                    .fill(background)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
                    .strokeBorder(isSelected ? Theme.hairlineStrong : Color.clear, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(subtitle)
        .accessibilityLabel("\(job.name), \(subtitle)")
    }

    @ViewBuilder
    private var trailingControl: some View {
        if hovering {
            Button {
                if isRunning { onPause() } else if phase == .paused { onResume() } else { onSyncNow() }
            } label: {
                Image(systemName: isRunning ? "pause" : (phase == .paused ? "play" : "arrow.triangle.2.circlepath"))
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 20, height: 20)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(Theme.control)
                    )
            }
            .buttonStyle(.plain)
            .help(isRunning ? "Pause" : (phase == .paused ? "Resume" : "Sync now"))
            .accessibilityLabel(isRunning ? "Pause" : (phase == .paused ? "Resume" : "Sync now"))
        } else {
            statusDot
        }
    }

    private var background: Color {
        if isSelected { return Theme.active }
        if hovering { return Theme.hover }
        return Color.clear
    }

    private var subtitle: String {
        let path = job.destination.displayPath
        if isRunning {
            return phase.uiTitle
        }
        if job.options.continuous {
            return path + " · watching"
        }
        return path
    }

    @ViewBuilder
    private var statusDot: some View {
        if isRunning {
            PulsingDot(color: Theme.brass, animated: phase == .transferring || phase == .scanning || phase == .verifying)
        } else {
            Circle()
                .fill(dotColor)
                .frame(width: 6, height: 6)
        }
    }

    private var dotColor: Color {
        switch phase {
        case .completed: return Theme.success
        case .failed: return Theme.danger
        case .paused: return Theme.warning
        default: return job.isEnabled ? Theme.textMuted.opacity(0.7) : Theme.textMuted.opacity(0.35)
        }
    }
}

/// Small status dot that breathes only while work is in flight.
struct PulsingDot: View {
    let color: Color
    let animated: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 12.0, paused: !(animated && !reduceMotion))) { context in
            let t = animated && !reduceMotion ? context.date.timeIntervalSinceReferenceDate : 0
            let alpha = animated && !reduceMotion ? 0.55 + 0.45 * (0.5 + 0.5 * sin(t * 4.2)) : 1
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
                .opacity(alpha)
        }
    }
}

struct SidebarAddButtonStyle: ButtonStyle {
    func makeBody(configuration: ButtonStyleConfiguration) -> some View {
        SidebarAddBody(configuration: configuration)
    }

    struct SidebarAddBody: View {
        let configuration: ButtonStyleConfiguration
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(Theme.ui(13, .medium))
                .foregroundStyle(hovering ? Theme.textPrimary : Theme.textSecondary)
                .padding(.horizontal, 10)
                .frame(height: 32)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
                        .fill(hovering ? Theme.active : Color.clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
                        .strokeBorder(Theme.hairline, style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                )
                .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
                .opacity(configuration.isPressed ? 0.8 : 1)
                .onHover { hovering = $0 }
        }
    }
}
