import Foundation

/// The Paste Guardian and Command Guard: decides which typed lines and pasted text deserve a second look.
/// Pure functions, no AppKit, so `sshail guard` can test them.
public enum InputGuard {
    /// Destructive commands, with the reason shown in the confirmation. Case-insensitive, matched per segment.
    public static let patterns: [(regex: String, risk: String)] = [
        (#"^\s*(sudo\s+|doas\s+)?rm\s+(-\S+\s+)*-\S*[rR]\S*\s+(/|/\*|~|~/\*|\$HOME|\$\{HOME\}|\*|\.|\./)(\s|$)"#,
         "deletes a whole directory tree"),
        (#"^\s*(sudo\s+|doas\s+)?mkfs(\.\w+)?\s"#, "formats a file system"),
        (#"\bdd\b.*of=/dev/(r?disk|sd|nvme|hd|mmcblk)"#, "writes to a raw disk"),
        (#">\s*/dev/(r?disk|sd|nvme|hd|mmcblk)"#, "writes to a raw disk"),
        (#":\(\)\s*\{\s*:\s*\|\s*:\s*&\s*\}\s*;\s*:"#, "is a fork bomb"),
        (#"^\s*(sudo\s+|doas\s+)?chmod\s+(-\S+\s+)*0?[0-7]?777\s+(/|/\*|~|\$HOME|\*)(\s|$)"#,
         "opens a system directory to everyone"),
        (#"^\s*(sudo\s+|doas\s+)?(shutdown|reboot|halt|poweroff)\b"#, "shuts the machine down or reboots it"),
        (#"^\s*(sudo\s+|doas\s+)?init\s+[06]\s*$"#, "changes the run level"),
        (#"\bgit\s+push\b(?![^\n]*--force-with-lease)[^\n]*(--force\b|\s-f\b)"#, "force-pushes (overwrites remote history)"),
        (#"\bgit\s+reset\s+--hard\b"#, "discards uncommitted changes"),
        (#"\bgit\s+branch\s+-[a-zA-Z]*(?-i:D)"#, "deletes a branch that is not merged"),
        (#"\bgit\s+clean\s+-\S*[fFxX]"#, "deletes untracked files"),
        (#"\bdrop\s+(database|table|schema)\b"#, "drops a database object"),
        (#"\btruncate\s+table\b"#, "empties a table"),
        (#"\bdelete\s+from\s+\w+\s*(;|$)"#, "deletes every row of a table"),
        (#"\bcrontab\s+-r\b"#, "removes all cron jobs"),
        (#"\b(systemctl\s+(stop|disable|mask)\s+sshd?|service\s+sshd?\s+stop)\b"#, "stops the SSH server you may be using"),
        (#"\bflushall\b|\bflushdb\b"#, "flushes a Redis database"),
        (#"^\s*(sudo\s+|doas\s+)?(kill|pkill)\s+(-9\s+|-KILL\s+)?(-1|1)\s*$"#, "kills every process"),
        (#"^\s*(sudo\s+|doas\s+)?chown\s+-R\s+\S+\s+/"#, "changes the owner of a system directory tree"),
    ]

    private static let expressions: [(NSRegularExpression, String)] = patterns.map {
        (try! NSRegularExpression(pattern: $0.regex, options: [.caseInsensitive, .anchorsMatchLines]), $0.risk)
    }

    /// The reason a typed line is risky, or nil when it looks safe.
    public static func commandRisk(_ line: String) -> String? {
        for segment in segments(line) {
            if let risk = firstMatch(segment) { return risk }
        }
        return nil
    }

    public struct PasteReport: Sendable {
        public let lines: Int
        public let controlCharacters: Int
        /// Zero-width and bidi characters: invisible in an editor, and they can hide a command.
        public let hiddenCharacters: Int
        public let risks: [String]

        public var needsReview: Bool { lines > 1 || controlCharacters > 0 || hiddenCharacters > 0 || !risks.isEmpty }
    }

    public static func pasteReport(_ text: String) -> PasteReport {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        var control = 0, hidden = 0
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x20, 0x09, 0x0A, 0x0D: break
            case ..<0x20, 0x7F...0x9F: control += 1
            case 0x200B, 0x200E, 0x200F, 0x202A...0x202E, 0x2060...0x2064, 0x2066...0x2069, 0xFEFF: hidden += 1
            default: break
            }
        }
        var risks: [String] = []
        for line in lines {
            for segment in segments(String(line)) {
                if let risk = firstMatch(segment), !risks.contains(risk) { risks.append(risk) }
            }
        }
        return PasteReport(lines: lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.count,
                           controlCharacters: control, hiddenCharacters: hidden, risks: risks)
    }

    /// Splits a line into commands: `;`, `&&`, `||` and `|` separate them.
    static func segments(_ line: String) -> [String] {
        line.components(separatedBy: CharacterSet(charactersIn: ";\n"))
            .flatMap { $0.components(separatedBy: "&&") }
            .flatMap { $0.components(separatedBy: "||") }
            .flatMap { $0.components(separatedBy: "|") }
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
    }

    private static func firstMatch(_ segment: String) -> String? {
        let range = NSRange(segment.startIndex..., in: segment)
        for (expression, risk) in expressions where expression.firstMatch(in: segment, range: range) != nil {
            return risk
        }
        return nil
    }
}
