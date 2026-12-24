import SwiftUI
import SyncFoldrCore

/// Job detail: header, transport controls, sections.
struct JobDetailView: View {
    @EnvironmentObject private var model: AppModel
    let job: SyncJob

    @State private var entrance = false
    @State private var confirmingDelete = false
    @State private var showsDetails = false

    private var phase: SyncPhase { model.phase(for: job.id) }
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
                    BackupStatusView(job: job)
                    if !job.options.missingRebuildableFolders.isEmpty {
                        SkipRebuildableView(job: job)
                    }
                    if !model.conflicts(for: job.id).isEmpty {
                        ConflictsView(job: job)
                    }
                    if !running {
                        PlanPreviewView(job: job)
                    }
                    ActivityLogView(job: job)
                    DisclosureGroup(isExpanded: $showsDetails) {
                        VStack(alignment: .leading, spacing: 16) {
                            LinkMeterView(job: job)
                            JobFactsView(job: job)
                        }
                        .padding(.top, 12)
                    } label: {
                        Text("Speed and settings")
                            .font(Theme.ui(13, .medium))
                            .foregroundStyle(Theme.textSecondary)
                    }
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
                Text(job.name)
                    .font(Theme.ui(19, .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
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
            .help("Edit backup")
            .accessibilityLabel("Edit backup")

            Button(role: .destructive) {
                confirmingDelete = true
            } label: {
                Image(systemName: "trash")
                    .frame(width: 16, height: 16)
            }
            .buttonStyle(IconButtonStyle(size: 30))
            .help("Remove backup job")
            .accessibilityLabel("Remove backup job")
            .confirmationDialog(
                "Remove \(job.name)?",
                isPresented: $confirmingDelete,
                titleVisibility: .visible
            ) {
                Button("Remove job", role: .destructive) {
                    model.deleteJob(job.id)
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The backup stops. Your files, the copies and old versions all stay where they are.")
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

            if !running {
                Button("Check every file") {
                    model.syncNow(job, fullCheck: true)
                }
                .buttonStyle(SecondaryButtonStyle())
                .help("Compares every file on the destination, then copies what is missing. Slow on a NAS; runs by itself once a week.")

                Button {
                    model.syncNow(job)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 12, weight: .medium))
                        Text("Back up now")
                    }
                }
                .buttonStyle(PrimaryButtonStyle())
                .help("Copy new and changed files to the destination")
            }
        }
        .fixedSize()  // the paths truncate, never the buttons
    }
}
