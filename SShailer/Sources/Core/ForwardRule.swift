import Foundation

/// One port forward of a host, in the shape `ssh -L` / `ssh -D` uses.
public struct ForwardRule: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        /// Local listener → `direct-tcpip` to a fixed host:port through the server.
        case local
        /// Local SOCKS5 listener; each CONNECT becomes a `direct-tcpip` channel.
        case dynamic
        /// The server listens (`tcpip-forward`) and each connection comes back to this Mac.
        case remote

        public var label: String {
            switch self {
            case .local: "Local"
            case .dynamic: "SOCKS5"
            case .remote: "Remote"
            }
        }
    }

    public var id: UUID
    public var kind: Kind
    /// Address the listener binds to: on this Mac for local/dynamic, on the server for remote.
    /// Empty, `0.0.0.0` or `::` listen on every interface.
    public var bindHost: String
    /// Port the listener binds to; 0 picks a free one (the server picks for remote).
    public var localPort: Int
    /// Destination: as the server resolves it (local), or as this Mac does (remote).
    public var targetHost: String
    public var targetPort: Int
    public var enabled: Bool

    public init(id: UUID = UUID(), kind: Kind = .local, bindHost: String = "127.0.0.1", localPort: Int = 0,
                targetHost: String = "", targetPort: Int = 80, enabled: Bool = true) {
        self.id = id
        self.kind = kind
        self.bindHost = bindHost
        self.localPort = localPort
        self.targetHost = targetHost
        self.targetPort = targetPort
        self.enabled = enabled
    }

    /// "8080 → host:80", "1080 (SOCKS5)" or "server 8080 → host:80".
    public var summary: String {
        switch kind {
        case .local: "\(localPort) → \(targetHost):\(targetPort)"
        case .dynamic: "\(localPort) (SOCKS5)"
        case .remote: "server \(localPort) → \(targetHost):\(targetPort)"
        }
    }

    /// The equivalent line for an OpenSSH config `Host` block.
    public var configLine: String {
        let bind = bindHost.isEmpty ? "" : "\(bindHost):"
        return switch kind {
        case .local: "LocalForward \(bind)\(localPort) \(targetHost):\(targetPort)"
        case .dynamic: "DynamicForward \(bind)\(localPort)"
        case .remote: "RemoteForward \(bind)\(localPort) \(targetHost):\(targetPort)"
        }
    }
}
