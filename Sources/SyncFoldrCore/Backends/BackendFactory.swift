import Foundation

public enum BackendFactory {
    public static func make(for destination: Destination) throws -> SyncBackend {
        switch destination.kind {
        case .local:
            guard let localPath = destination.localPath,
                  !localPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw BackendError.missingLocalPath
            }
            let expanded = (localPath as NSString).expandingTildeInPath
            return LocalBackend(root: URL(fileURLWithPath: expanded))
        case .smb:
            guard let smb = destination.smb else { throw BackendError.missingSMBConfig }
            return SMBBackend(config: smb)
        case .sftp:
            guard let sftp = destination.sftp else { throw BackendError.missingSFTPConfig }
            return SFTPBackend(config: sftp)
        }
    }
}

/// Internal capability for backends whose partial-size lookup benefits from an async path.
protocol AsyncPartialSizing: AnyObject {
    func partialSizeAsync(for relativePath: String) async -> Int64
}
