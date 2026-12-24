import SwiftUI
import SyncFoldrCore

/// Overall status glyph for the menu bar extra. MenuBarExtra label views do
/// not always inherit the environment object, so the model is passed directly.
struct MenuBarStatusIcon: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Image(systemName: symbolName)
            .accessibilityLabel(accessibilityText)
    }

    private var activePhases: [SyncPhase] {
        model.jobs.map { model.phase(for: $0.id) }.filter { $0.isInFlight && $0 != .paused }
    }

    private var hasFailure: Bool {
        model.jobs.contains { model.phase(for: $0.id) == .failed }
    }

    private var symbolName: String {
        if !activePhases.isEmpty { return "arrow.triangle.2.circlepath" }
        if hasFailure { return "exclamationmark.triangle" }
        return "arrow.triangle.2.circlepath"
    }

    private var accessibilityText: String {
        if !activePhases.isEmpty { return "SyncFoldr, backing up" }
        if hasFailure { return "SyncFoldr, a backup needs attention" }
        return "SyncFoldr, idle"
    }
}

/// Menu bar panel: overall status, per-job controls, open and quit.
struct MenuBarContentView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 10)

            Divider()
                .overlay(Theme.hairline)

            if model.jobs.isEmpty {
                Text("No backups yet")
                    .font(Theme.ui(12))
                    .foregroundStyle(Theme.textMuted)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 14)
            } else {
                ScrollView(.vertical) {
                    VStack(spacing: 0) {
                        ForEach(model.jobs) { job in
                            MenuBarJobRow(job: job)
                            if job.id != model.jobs.last?.id {
                                Rectangle()
                                    .fill(Theme.hairlineSubtle)
                                    .frame(height: 1)
                                    .padding(.horizontal, 14)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
                .frame(maxHeight: 320)
            }

            Divider()
                .overlay(Theme.hairline)

            VStack(alignment: .leading, spacing: 2) {
                MenuBarAction(title: "Open SyncFoldr", symbol: "macwindow") {
                    model.openMainWindow(openWindow)
                }
                MenuBarAction(title: "Add backup", symbol: "plus") {
                    model.openMainWindow(openWindow)
                    model.requestAddJob()
                }
                MenuBarAction(title: "Quit SyncFoldr", symbol: "power") {
                    NSApp.terminate(nil)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 6)
        }
        .frame(width: 320)
        .background(Theme.raised)
        .preferredColorScheme(.dark)
    }

    private var header: some View {
        HStack(spacing: 10) {
            LinkIndicator(
                sourceSymbol: "laptopcomputer",
                destinationSymbol: "externaldrive",
                isTransferring: model.jobs.contains { model.phase(for: $0.id) == .transferring },
                boxSize: 24,
                symbolSize: 11,
                spacing: 4,
                tickWidth: 12
            )
            VStack(alignment: .leading, spacing: 1) {
                Text("SyncFoldr")
                    .font(Theme.ui(13, .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Text(overallStatus)
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.textMuted)
            }
            Spacer(minLength: 0)
        }
    }

    private var overallStatus: String {
        let running = model.jobs.filter { model.isRunning($0.id) }.count
        let watching = model.jobs.filter { $0.isEnabled && $0.options.continuous }.count
        if running > 0 { return "\(running) backing up" }
        if watching > 0 { return "\(watching) watching" }
        return model.jobs.isEmpty ? "idle" : "idle · \(model.jobs.count) jobs"
    }
}

struct MenuBarJobRow: View {
    @EnvironmentObject private var model: AppModel
    let job: SyncJob

    private var phase: SyncPhase { model.phase(for: job.id) }
    private var running: Bool { model.isRunning(job.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                if phase.isInFlight && phase != .paused {
                    PulsingDot(color: Theme.brass)
                } else {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 6, height: 6)
                }
                Text(job.name)
                    .font(Theme.ui(13, .medium))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 6)
                Text(phase.uiTitle)
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.textMuted)
            }

            HStack(spacing: 8) {
                if running && phase != .paused {
                    Button("Pause") {
                        model.pause(job.id)
                    }
                    .buttonStyle(MenuBarButtonStyle())
                } else if phase == .paused {
                    Button("Resume") {
                        model.resume(job.id)
                    }
                    .buttonStyle(MenuBarButtonStyle())
                } else {
                    Button("Back up now") {
                        model.syncNow(job)
                    }
                    .buttonStyle(MenuBarButtonStyle())
                }
                Spacer(minLength: 0)
                if job.options.continuous {
                    MetaText("continuous")
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var dotColor: Color {
        switch phase {
        case .completed: return Theme.success
        case .failed: return Theme.danger
        case .paused: return Theme.warning
        case .idle: return Theme.textMuted.opacity(0.7)
        default: return Theme.brass
        }
    }
}

struct MenuBarButtonStyle: ButtonStyle {
    func makeBody(configuration: ButtonStyleConfiguration) -> some View {
        MenuBarButtonBody(configuration: configuration)
    }

    struct MenuBarButtonBody: View {
        let configuration: ButtonStyleConfiguration
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(Theme.ui(12, .medium))
                .foregroundStyle(hovering ? Theme.textPrimary : Theme.textSecondary)
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(hovering ? Theme.controlHover : Theme.control)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(Theme.hairline, lineWidth: 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .opacity(configuration.isPressed ? 0.85 : 1)
                .onHover { hovering = $0 }
        }
    }
}

struct MenuBarAction: View {
    let title: String
    let symbol: String
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 16)
                Text(title)
                    .font(Theme.ui(13))
                    .foregroundStyle(Theme.textPrimary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(hovering ? Theme.active : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
