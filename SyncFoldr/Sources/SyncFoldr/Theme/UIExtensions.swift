import SwiftUI
import SyncFoldrCore

extension DestinationKind {
    var uiTitle: String {
        switch self {
        case .local: return "Local folder"
        case .smb: return "SMB share"
        case .sftp: return "SFTP"
        }
    }

    var uiSymbol: String {
        switch self {
        case .local: return "folder"
        case .smb: return "externaldrive"
        case .sftp: return "network"
        }
    }

    var segmentTitle: String {
        switch self {
        case .local: return "Local folder"
        case .smb: return "SMB"
        case .sftp: return "SFTP"
        }
    }
}

extension SyncActionKind {
    var uiSymbol: String {
        switch self {
        case .copyToDestination: return "arrow.right"
        case .copyToSource: return "arrow.left"
        case .deleteOnDestination, .deleteOnSource: return "trash"
        case .conflict: return "arrow.left.arrow.right"
        }
    }

    func uiTitle(keepDeletedVersions: Bool) -> String {
        switch self {
        case .copyToDestination: return "Copy to destination"
        case .copyToSource: return "Copy to this Mac"
        case .deleteOnDestination: return keepDeletedVersions ? "Trash on destination" : "Delete on destination"
        case .deleteOnSource: return keepDeletedVersions ? "Trash on this Mac" : "Delete on this Mac"
        case .conflict: return "Conflict"
        }
    }

    var summaryLabel: String {
        switch self {
        case .copyToDestination: return "To destination"
        case .copyToSource: return "To this Mac"
        case .deleteOnDestination: return "Trash on destination"
        case .deleteOnSource: return "Trash on this Mac"
        case .conflict: return "Conflicts"
        }
    }
}

extension SyncPhase {
    var uiTitle: String {
        switch self {
        case .idle: return "Idle"
        case .scanning: return "Scanning"
        case .planning: return "Planning"
        case .transferring: return "Transferring"
        case .verifying: return "Verifying"
        case .paused: return "Paused"
        case .completed: return "Completed"
        case .failed: return "Failed"
        }
    }

    var isInFlight: Bool {
        switch self {
        case .scanning, .planning, .transferring, .verifying: return true
        default: return false
        }
    }
}

extension LogLevel {
    var dotColor: Color {
        switch self {
        case .info: return Theme.textMuted
        case .warning: return Theme.brass
        case .error: return Theme.danger
        }
    }
}

/// Grouped, dry-run plan totals used by the sheet and the plan table.
struct PlanSummary {
    let totalActions: Int
    let totalBytes: Int64
    let counts: [(kind: SyncActionKind, label: String, count: Int)]
    let conflictCount: Int

    var headline: String {
        if totalActions == 0 { return "No changes to sync" }
        let changes = totalActions == 1 ? "1 change" : "\(totalActions) changes"
        if totalBytes > 0 {
            return "\(changes) · \(Fmt.bytes(totalBytes)) to transfer"
        }
        return changes
    }

    var breakdown: String {
        counts
            .filter { $0.count > 0 }
            .map { "\($0.label) \($0.count)" }
            .joined(separator: "  ·  ")
    }

    init(_ plan: SyncPlan) {
        totalActions = plan.actions.count
        totalBytes = plan.totalBytes
        let grouped = Dictionary(grouping: plan.actions, by: \.kind)
        let order: [SyncActionKind] = [.copyToDestination, .copyToSource, .deleteOnDestination, .deleteOnSource, .conflict]
        counts = order.map { kind in
            (kind: kind, label: kind.summaryLabel, count: grouped[kind]?.count ?? 0)
        }
        conflictCount = grouped[.conflict]?.count ?? 0
    }
}
