import SwiftUI
import SyncFoldrCore

/// Job detail: header, transport controls, sections.
struct JobDetailView: View {
    @EnvironmentObject private var model: AppModel
    let job: SyncJob

    @State private var entrance = false
    @State private var confirmingDelete = false

    private var phase: SyncPhase { model.phase(for: job.id) }
    private var progress: TransferProgress? { model.progress(for: job.id) }
    private var running: Bool { model.isRunning(job.id) }

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 0) {
                header
                    .padding(.horizontal, 28)
                    .padding(.top, 26)
                    .padding(.bottom, 20)

                Hairline()
                    .padding(.horizontal, 28)

                VStack(alignment: .leading, spacing: 16) {
                    OverviewSection(job: job)
                    PlanPreviewView(job: job)
                    ConflictsView(job: job)
                    ActivityLogView(job: job)
                }
                .padding(.horizontal, 28)
                .padding(.top, 20)
                .padding(.bottom, 32)
            }
            .frame(maxWidth: 1440, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .scrollIndicators(.automatic)
        .background(Theme.bg)
        .opacity(entrance ? 1 : 0)
        .offset(y: entrance ? 0 : 4)
        .animation(.easeOut(duration: 0.18), value: entrance)
        .onAppear { entrance = true }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            LinkIndicator(
                sourceSymbol: "laptopcomputer",
                destinationSymbol: job.destination.kind.uiSymbol,
                isTransferring: phase == .transferring,
                boxSize: 38,
                symbolSize: 17,
                spacing: 7,
                tickWidth: 22
            )
            .padding(.top, 2)

            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(job.name)
                        .font(Theme.ui(19, .semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    StatusLine(phase: phase, job: job)
                }
                HStack(spacing: 8) {
                    Text(job.sourcePath)
                        .font(Theme.mono(11))
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(job.sourcePath)
                    Image(systemName: "arrow.right")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Theme.textMuted)
                    Text(job.destination.displayPath)
                        .font(Theme.mono(11))
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(job.destination.displayPath)
                }
            }

            Spacer(minLength: 12)

            headerActions
        }
    }

    private var headerActions: some View {
        HStack(spacing: 8) {
            Button {
                model.openEditor(for: job)
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .frame(width: 16, height: 16)
            }
            .buttonStyle(IconButtonStyle(size: 30))
            .help("Edit job")
            .accessibilityLabel("Edit job")

            Button(role: .destructive) {
                confirmingDelete = true
            } label: {
                Image(systemName: "trash")
                    .frame(width: 16, height: 16)
            }
            .buttonStyle(IconButtonStyle(size: 30))
            .help("Delete job")
            .accessibilityLabel("Delete job")
            .confirmationDialog(
                "Delete \(job.name)?",
                isPresented: $confirmingDelete,
                titleVisibility: .visible
            ) {
                Button("Delete job", role: .destructive) {
                    model.deleteJob(job.id)
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Removes the job and its watch. Folders and synced files stay untouched.")
            }

            if running && phase != .paused {
                Button("Cancel") {
                    model.cancel(job.id)
                }
                .buttonStyle(SecondaryButtonStyle())
            }

            if running && phase != .paused {
                Button("Pause") {
                    model.pause(job.id)
                }
                .buttonStyle(SecondaryButtonStyle())
            } else if phase == .paused {
                Button("Resume") {
                    model.resume(job.id)
                }
                .buttonStyle(SecondaryButtonStyle())
            }

            Button {
                model.syncNow(job)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 12, weight: .medium))
                    Text("Sync now")
                }
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(running)
            .help("Run a two-way sync for this job")
        }
    }
}

/// Status text with a small dot, quiet by default and brass while active.
struct StatusLine: View {
    @EnvironmentObject private var model: AppModel
    let phase: SyncPhase
    let job: SyncJob

    var body: some View {
        HStack(spacing: 6) {
            if phase.isInFlight && phase != .paused {
                PulsingDot(color: Theme.brass)
            } else {
                Circle()
                    .fill(dotColor)
                    .frame(width: 6, height: 6)
            }
            Text(label)
                .font(Theme.mono(11, .medium))
                .foregroundStyle(phase.isInFlight ? Theme.textSecondary : Theme.textMuted)
        }
        .accessibilityElement(children: .combine)
    }

    private var label: String {
        if phase == .idle {
            return job.isEnabled ? "Idle" : "Idle · disabled"
        }
        if phase == .scanning, let count = model.scanCount(job.id) {
            return "Scanning · \(count.formatted()) items"
        }
        return phase.uiTitle
    }

    private var dotColor: Color {
        switch phase {
        case .completed: return Theme.success
        case .failed: return Theme.danger
        case .paused: return Theme.warning
        case .idle: return Theme.textMuted.opacity(job.isEnabled ? 0.7 : 0.35)
        default: return Theme.brass
        }
    }
}
