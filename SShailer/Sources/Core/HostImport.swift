import Foundation

/// Brings hosts in from other tools: an OpenSSH `config` file and PuTTY sessions exported as a
/// Windows `.reg` file. Best effort: options SShailer has no equivalent for are skipped.
public enum HostImport {
    public struct Result: Sendable {
        public var hosts: [HostProfile] = []
        /// Blocks that could not be imported, with the reason.
        public var skipped: [String] = []
        /// Options that were read but not applied, per host (shown as notes).
        public init() {}
    }

    // MARK: - OpenSSH config

    /// Parses `~/.ssh/config`. `Host` blocks with wildcards and everything after a `Match` are
    /// skipped, because what they match depends on the connection.
    public static func sshConfig(_ text: String) -> Result {
        var result = Result()
        var current: HostProfile?
        var currentName = ""
        var matched = false
        var keyFiles: [String] = []

        func close() {
            guard var host = current else { return }
            if host.hostname.isEmpty { host.hostname = currentName }
            host.name = currentName
            if !keyFiles.isEmpty { host.auth = keyFiles.map { AuthChoice.keyFile(path: $0) } + [.password, .keyboardInteractive] }
            keyFiles = []
            if !host.hostname.isEmpty { result.hosts.append(host) }
            current = nil
        }

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            guard let space = line.firstIndex(where: { $0 == " " || $0 == "\t" || $0 == "=" }) else { continue }
            let key = line[..<space].lowercased()
            let value = line[line.index(after: space)...].trimmingCharacters(in: .whitespaces)
            let args = value.split(separator: " ").map(String.init)

            switch key {
            case "host":
                close()
                let patterns = args
                matched = false
                if patterns.contains(where: { $0.contains("*") || $0.contains("?") || $0.hasPrefix("!") }) {
                    result.skipped.append("Host \(value): patterns depend on the connection")
                    current = nil
                    currentName = ""
                } else if let first = patterns.first {
                    current = HostProfile(group: "Imported", notes: "Imported from ssh config")
                    currentName = first
                }
            case "match":
                close()
                matched = true
                result.skipped.append("Match \(value): conditions depend on the connection")
            case "include":
                result.skipped.append("Include \(value): include the files one by one")
            default:
                guard var host = current, !matched else { continue }
                switch key {
                case "hostname": host.hostname = value
                case "user": host.username = value
                case "port": host.port = Int(value) ?? 22
                case "identityfile":
                    keyFiles.append((value.replacingOccurrences(of: "%d", with: NSHomeDirectory()) as NSString).expandingTildeInPath)
                case "localforward", "remoteforward", "dynamicforward":
                    if let rule = forward(kind: key, args: args) { host.forwards.append(rule) }
                    else { result.skipped.append("\(key) \(value): could not read") }
                case "proxyjump":
                    host.notes += "\nProxyJump \(value) (jump hosts are not imported)"
                default:
                    break // Cipher, ForwardAgent, ServerAliveInterval, …: SShailer decides these itself.
                }
                current = host
            }
        }
        close()
        return result
    }

    /// `LocalForward [bind:]port host:port`, `RemoteForward` likewise, `DynamicForward [bind:]port`.
    static func forward(kind: String, args: [String]) -> ForwardRule? {
        let (bind, port) = bindPort(args.first ?? "")
        guard port > 0 else { return nil }
        switch kind {
        case "dynamicforward":
            return ForwardRule(kind: .dynamic, bindHost: bind, localPort: port)
        case "localforward", "remoteforward":
            let (targetHost, targetPort) = bindPort(args.dropFirst().first ?? "")
            guard port > 0, targetPort > 0, !targetHost.isEmpty else { return nil }
            return ForwardRule(kind: kind == "localforward" ? .local : .remote, bindHost: bind, localPort: port,
                               targetHost: targetHost, targetPort: targetPort)
        default:
            return nil
        }
    }

    /// Splits `[bind]:port`, `bind:port` or `port` into its bind address and port. An empty bind,
    /// `*` and `::` mean loopback, as in OpenSSH (a bare `DynamicForward 1080` is not a LAN proxy).
    public static func bindPort(_ text: String) -> (String, Int) {
        guard let colon = text.lastIndex(of: ":"), let port = Int(text[text.index(after: colon)...]), port > 0 else {
            return ("127.0.0.1", Int(text) ?? 0)
        }
        var bind = String(text[..<colon])
        if bind.hasPrefix("["), bind.hasSuffix("]") { bind = String(bind.dropFirst().dropLast()) }
        return (bind.isEmpty || bind == "*" || bind == "::" ? "127.0.0.1" : bind, port)
    }

    // MARK: - PuTTY sessions

    /// Parses the sessions of a PuTTY registry export (`putty.reg`): the `Sessions` subkeys with
    /// `HostName`, `PortNumber`, `UserName` and `Protocol`. Only SSH sessions are imported; the key
    /// paths are Windows paths and do not carry over.
    public static func puttyRegistry(_ text: String) -> Result {
        var result = Result()
        var current: HostProfile?
        let sessions = "[HKEY_CURRENT_USER\\Software\\SimonTatham\\PuTTY\\Sessions\\".lowercased()
        let lines = text.components(separatedBy: .newlines) + ["["]
        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                if let host = current, !host.hostname.isEmpty {
                    result.hosts.append(host)
                } else if current != nil {
                    result.skipped.append("\(current?.name ?? "session"): no host name")
                }
                current = nil
                guard line.lowercased().hasPrefix(sessions), line.hasSuffix("]") else { continue }
                let name = String(line.dropFirst(sessions.count).dropLast())
                current = HostProfile(name: decodePuttyName(name), group: "Imported", notes: "Imported from PuTTY")
                continue
            }
            guard var host = current, let equals = line.firstIndex(of: "=") else { continue }
            let key = line[..<equals].trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
            var value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            if value.hasPrefix("\"") {
                value = String(value.dropFirst().replacingOccurrences(of: "\\\\\"", with: "\"").dropLast())
            } else if value.lowercased().hasPrefix("dword:") {
                value = String(Int(value.dropFirst(6), radix: 16) ?? 0)
            } else if value.lowercased().hasPrefix("hex:") {
                value = decodePuttyHex(String(value.dropFirst(4)))
            }
            switch key {
            case "HostName": host.hostname = value
            case "PortNumber": host.port = Int(value) ?? 22
            case "UserName": host.username = value
            case "Protocol":
                if value != "5" { // 5 = SSH; raw, telnet, rlogin and serial have no place here.
                    result.skipped.append("\(host.name): protocol is not SSH")
                    current = nil
                    continue
                }
            default: break
            }
            if current != nil { current = host }
        }
        return result
    }

    /// PuTTY encodes session names like URLs: `My%20Server`.
    static func decodePuttyName(_ name: String) -> String {
        name.replacingOccurrences(of: "%20", with: " ").removingPercentEncoding ?? name
    }

    /// `hex:` values are byte pairs ending in `00`.
    public static func decodePuttyHex(_ hex: String) -> String {
        var bytes: [UInt8] = []
        for pair in hex.split(separator: ":") {
            guard let byte = UInt8(pair, radix: 16) else { break }
            if byte == 0 { break }
            bytes.append(byte)
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}
