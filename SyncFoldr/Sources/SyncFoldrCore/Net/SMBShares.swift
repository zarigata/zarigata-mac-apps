import Foundation

/// Lists the disk shares an SMB server offers, the way Finder's "Connect As Guest" does.
public enum SMBShares {
    /// `smbutil view -g //guest@host`. Returns [] when the server refuses guests or is unreachable.
    public static func list(host: String) async -> [String] {
        guard let result = try? await ProcessRunner.run(
            executable: "/usr/bin/smbutil",
            arguments: ["view", "-g", "//guest@\(host)"],
            timeout: 8
        ), result.status == 0 else { return [] }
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
