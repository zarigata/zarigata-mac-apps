import SwiftUI
import SyncFoldrCore

/// Minimal settings: version, launch at login, data folder, and job management.
struct SettingsView: View {
    @EnvironmentObject private var model: AppModel

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0"
    }

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 16) {
                about
                launchAtLogin
                storage
            }
            .padding(24)
            .frame(maxWidth: 620, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Theme.bg)
        .preferredColorScheme(.dark)
        .onAppear { model.refreshLaunchAtLogin() }
    }

    private var about: some View {
        SectionBox(padding: 20) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    LinkIndicator(
                        sourceSymbol: "laptopcomputer",
                        destinationSymbol: "externaldrive",
                        isTransferring: false,
                        boxSize: 28,
                        symbolSize: 13,
                        spacing: 5,
                        tickWidth: 14
                    )
                    VStack(alignment: .leading, spacing: 2) {
                        Text("SyncFoldr")
                            .font(Theme.ui(15, .semibold))
                            .foregroundStyle(Theme.textPrimary)
                        MetaText("Version \(version)")
                    }
                    Spacer(minLength: 0)
                }
                Text("Backs up folders from this Mac to another disk, a NAS or an SFTP host. It never deletes files on either side, and keeps the old version of anything it replaces.")
                    .font(Theme.ui(12))
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var launchAtLogin: some View {
        SectionBox(padding: 20) {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader("General")
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Launch at login")
                            .font(Theme.ui(13))
                            .foregroundStyle(Theme.textPrimary)
                        Text("Start SyncFoldr in the menu bar when you sign in. Continuous jobs resume watching.")
                            .font(Theme.ui(11))
                            .foregroundStyle(Theme.textMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 12)
                    Toggle("", isOn: Binding(
                        get: { model.isLaunchAtLogin },
                        set: { model.setLaunchAtLogin($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(Theme.brass)
                    .accessibilityLabel("Launch at login")
                }
                if let error = model.launchAtLoginError {
                    Text(error)
                        .font(Theme.ui(11))
                        .foregroundStyle(Theme.danger)
                        .fixedSize(horizontal: false, vertical: true)
                } else if LaunchAtLogin.needsApproval {
                    Text("Allow SyncFoldr in System Settings > General > Login Items to finish enabling this.")
                        .font(Theme.ui(11))
                        .foregroundStyle(Theme.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var storage: some View {
        SectionBox(padding: 20) {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader("Storage")
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: "internaldrive")
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(Theme.textMuted)
                        .frame(width: 18)
                    Text("Base data folder")
                        .font(Theme.ui(13))
                        .foregroundStyle(Theme.textSecondary)
                    Spacer(minLength: 12)
                    Text(model.store.baseDirectory.path)
                        .font(Theme.mono(11))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(model.store.baseDirectory.path)
                }
                Text("Holds jobs.json, backup records, SMB mount points and old versions of files replaced on this Mac.")
                    .font(Theme.ui(11))
                    .foregroundStyle(Theme.textMuted)
                HStack(spacing: 8) {
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([model.store.baseDirectory])
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    Spacer(minLength: 0)
                }
            }
        }
    }
}
