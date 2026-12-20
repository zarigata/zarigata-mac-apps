import SwiftUI
import SyncFoldrCore

/// Main window: sidebar + fluid content capped at 1440 pt.
struct RootView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        HStack(spacing: 0) {
            SidebarView()

            Rectangle()
                .fill(Theme.hairline)
                .frame(width: 1)
                .ignoresSafeArea()

            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.bg)
        }
        .frame(minWidth: 980, minHeight: 640)
        .background(Theme.bg)
        .preferredColorScheme(.dark)
        .onAppear { model.bootstrap() }
        .sheet(item: $model.editingJob) { job in
            NewJobSheet(mode: .edit(job), inline: false)
                .environmentObject(model)
        }
        .alert(
            "Something needs attention",
            isPresented: Binding(
                get: { model.lastError != nil },
                set: { if !$0 { model.dismissLastError() } }
            )
        ) {
            Button("OK", role: .cancel) { model.dismissLastError() }
        } message: {
            Text(model.lastError ?? "")
        }
    }

    @ViewBuilder
    private var content: some View {
        if model.isComposingNewJob {
            NewJobSheet(mode: .createDraft, draft: $model.draftJob)
                .environmentObject(model)
                .id("composer")
        } else if let job = model.selectedJob {
            JobDetailView(job: job)
                .id(job.id)
        } else {
            EmptyStateView()
        }
    }
}

struct EmptyStateView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(spacing: 16) {
            LinkIndicator(
                sourceSymbol: "laptopcomputer",
                destinationSymbol: "externaldrive",
                isTransferring: false,
                boxSize: 38,
                symbolSize: 17,
                spacing: 8,
                tickWidth: 24
            )
            .padding(.bottom, 2)

            Text("Two-way folder sync for your Mac, NAS and external disks")
                .font(Theme.ui(15, .medium))
                .foregroundStyle(Theme.textPrimary)
                .multilineTextAlignment(.center)

            Text("SyncFoldr keeps a folder on this Mac and a second location in step in both directions, with conflicts saved rather than overwritten.")
                .font(Theme.ui(13))
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
                .fixedSize(horizontal: false, vertical: true)

            Button("Add a sync job") {
                model.requestAddJob()
            }
            .buttonStyle(PrimaryButtonStyle())
            .padding(.top, 6)
        }
        .padding(32)
        .frame(maxWidth: 720)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
