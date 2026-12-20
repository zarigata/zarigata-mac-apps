import Core
import Foundation

/// Key Health: what looks wrong about the saved keys, and which hosts use each of them.
public enum KeyHealth {
    public struct Finding: Identifiable, Sendable {
        public let key: URL?
        public let text: String
        /// A problem to act on; otherwise a note.
        public let warning: Bool
        public var id: String { "\(key?.path ?? "-")|\(text)" }
    }

    public static func findings(keys: [SSHKey.FileKey], hosts: [HostProfile]) -> [Finding] {
        var findings: [Finding] = []
        for key in keys {
            let name = key.url.lastPathComponent
            if key.info.kind == .rsa, key.info.bits < 2048 {
                findings.append(Finding(key: key.url, text: "\(name): RSA-\(key.info.bits) is weak. Generate an Ed25519 key.", warning: true))
            }
            // Report each pair once: only the copy that sorts first speaks.
            if let twin = keys.first(where: { $0.url.path > key.url.path && $0.info.fingerprint == key.info.fingerprint }) {
                findings.append(Finding(key: key.url, text: "\(name) and \(twin.url.lastPathComponent) are the same key.", warning: true))
            }
            if hostsUsing(key, among: hosts).isEmpty {
                findings.append(Finding(key: key.url, text: "\(name) is not used by any host.", warning: false))
            }
            let attributes = try? key.url.resourceValues(forKeys: [.contentModificationDateKey])
            if let date = attributes?.contentModificationDate, Date().timeIntervalSince(date) > 2 * 365 * 24 * 3600 {
                let formatter = DateFormatter()
                formatter.dateStyle = .medium
                findings.append(Finding(key: key.url, text: "\(name) was generated \(formatter.string(from: date)). Rotate it if it still works.", warning: true))
            }
        }
        return findings
    }

    /// Saved hosts that authenticate with `key`.
    public static func hostsUsing(_ key: SSHKey.FileKey, among hosts: [HostProfile]) -> [HostProfile] {
        hosts.filter { host in
            host.auth.contains { choice in
                guard case .keyFile(let path) = choice else { return false }
                return normalized(path) == normalized(key.url.path)
            }
        }
    }

    static func normalized(_ path: String) -> String {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL.path
    }
}
