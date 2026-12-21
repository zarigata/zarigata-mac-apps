import Foundation

/// Lists the disk shares an SMB server offers, as a guest or with a login.
public enum SMBShares {
    public enum Failure: Error, LocalizedError, Equatable {
        case loginRejected
        case unreachable(String)

        public var errorDescription: String? {
            switch self {
            case .loginRejected: return "The server refused this login. Check the username and password."
            case .unreachable(let detail): return detail.isEmpty ? "Could not reach the server." : detail
            }
        }
    }

    /// `smbutil view`: guest when there is no username (or "guest") and no password, else a login.
    public static func list(host: String, username: String = "", password: String = "") async throws -> [String] {
        let user = username.trimmingCharacters(in: .whitespaces)
        let isGuest = password.isEmpty && (user.isEmpty || user.lowercased() == "guest")
        let target: String
        if isGuest {
            target = "//guest@\(host)"
        } else {
            let auth = SMBBackend.encodeCredential(user) +
                (password.isEmpty ? "" : ":" + SMBBackend.encodeCredential(password))
            target = "//\(auth)@\(host)"
        }
        let result: ProcessResult
        do {
            result = try await ProcessRunner.run(executable: "/usr/bin/smbutil",
                                                 arguments: ["view", isGuest ? "-g" : "-N", target],
                                                 timeout: 15)
        } catch {
            // Almost always a timeout: nothing answered at that address.
            throw Failure.unreachable("No answer from \(host). Check the address and that the server is on.")
        }
        guard result.status == 0 else {
            let stderr = SMBBackend.redact(result.stderrText, secret: password)
            if stderr.localizedCaseInsensitiveContains("authentication") { throw Failure.loginRejected }
            throw Failure.unreachable(stderr.replacingOccurrences(of: "smbutil: ", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return parse(result.stdoutText)
    }

    /// Parses `smbutil view` output: `<share name, may contain spaces>  Disk  <comment>`.
    /// Pipes (IPC$) and printers are skipped, as are hidden admin shares ending in `$`.
    static func parse(_ output: String) -> [String] {
        output.split(separator: "\n").compactMap { line in
            guard let range = line.range(of: #"\s+Disk(\s|$)"#, options: .regularExpression) else { return nil }
            let name = line[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
            return name.isEmpty || name.hasSuffix("$") ? nil : name
        }
    }
}
