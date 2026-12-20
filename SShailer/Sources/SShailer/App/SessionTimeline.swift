import AIKit
import Foundation
import Observation

/// What a session sent and received, in order: the Session Timeline. Kept in memory (1 MiB of
/// output, oldest dropped) and exported as an asciinema cast, plain text or a Markdown runbook.
/// Output is masked as it arrives when the Secret Masker is on, so a secret never enters the timeline.
@MainActor
@Observable
final class SessionTimeline {
    enum Kind: String { case output, input, connected, disconnected }

    struct Event: Identifiable {
        let id: UUID
        let at: Date
        let kind: Kind
        /// `var`: typing grows the open input event a keystroke at a time.
        var text: String
    }

    private(set) var events: [Event] = []
    /// Output bytes kept (the cap applies to output only; the command list is small).
    private(set) var bytesStored = 0
    let started = Date()
    static let byteLimit = 1_048_576

    var ended: Date? { events.last(where: { $0.kind == .disconnected })?.at }

    func connected() {
        events.append(Event(id: UUID(), at: Date(), kind: .connected, text: ""))
    }

    func disconnected(_ reason: String?) {
        flush()
        events.append(Event(id: UUID(), at: Date(), kind: .disconnected, text: reason ?? ""))
    }

    /// Output since the last newline; SSH chunks can split a line (and a secret) anywhere, so lines
    /// are masked whole.
    private var pending = Data()
    private var pendingMask = true

    /// `mask` replaces secrets before they are stored. Returns how many it replaced.
    func recordOutput(_ data: Data, mask: Bool) -> Int {
        pending.append(data)
        pendingMask = mask
        guard let end = pending.lastIndex(of: 0x0A) else { return 0 }
        let complete = pending[pending.startIndex..<end]
        pending = Data(pending[end...])
        return store(String(decoding: complete, as: UTF8.self), mask: mask)
    }

    /// Stores the output that has no newline yet.
    func flush() {
        guard !pending.isEmpty else { return }
        let rest = pending
        pending = Data()
        _ = store(String(decoding: rest, as: UTF8.self), mask: pendingMask)
    }

    private func store(_ text: String, mask: Bool) -> Int {
        var text = text
        var masked = 0
        if mask {
            let result = Redactor.redact(text)
            (text, masked) = (result.text, result.count)
        }
        events.append(Event(id: UUID(), at: Date(), kind: .output, text: text))
        bytesStored += text.utf8.count
        while bytesStored > Self.byteLimit, let index = events.firstIndex(where: { $0.kind == .output }) {
            bytesStored -= events[index].text.utf8.count
            events.remove(at: index)
        }
        return masked
    }

    /// Typing arrives a keystroke at a time, so chunks join the open input event until Return.
    func recordInput(_ data: Data, mask: Bool) {
        let chunk = String(decoding: data, as: UTF8.self)
        var text: String
        var index = openInput.flatMap { id in events.firstIndex { $0.id == id } }
        if let index { text = events[index].text + chunk } else {
            text = chunk
            index = events.count
            events.append(Event(id: UUID(), at: Date(), kind: .input, text: ""))
        }
        if mask { text = Redactor.redact(text).text }
        events[index!].text = text
        if chunk.contains("\r") { openInput = nil }
    }

    private var openInput: UUID?

    /// The commands the user ran, in order (pastes keep their line breaks as separate commands).
    func commands() -> [Event] {
        events.filter { $0.kind == .input }
            .flatMap { event in
                event.text.replacingOccurrences(of: "\u{1b}[200~", with: "")
                    .replacingOccurrences(of: "\u{1b}[201~", with: "")
                    .components(separatedBy: .newlines)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                    .map { Event(id: UUID(), at: event.at, kind: .input, text: $0) }
            }
    }

    func search(_ query: String) -> [Event] {
        flush()
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return [] }
        return events.filter { $0.kind == .output && $0.text.range(of: needle, options: .caseInsensitive) != nil }
    }

    /// The output as it was received, escape sequences included (what a terminal would replay).
    var rawText: String {
        flush()
        return events.filter { $0.kind == .output }.map(\.text).joined()
    }

    // MARK: - Exports

    /// asciinema v2; `asciinema play session.cast` replays it with the original timing.
    func asciinemaCast(host: String, cols: Int, rows: Int) -> String {
        flush()
        var lines: [String] = []
        let header: [String: Any] = ["version": 2, "width": cols, "height": rows,
                                     "timestamp": Int(started.timeIntervalSince1970),
                                     "title": "SShailer \(host)", "env": ["TERM": "xterm-256color"]]
        if let data = try? JSONSerialization.data(withJSONObject: header) { lines.append(String(decoding: data, as: UTF8.self)) }
        for event in events where event.kind == .output || event.kind == .input {
            let t = event.at.timeIntervalSince(started)
            let frame: [Any] = [(t * 1_000_000).rounded() / 1_000_000, event.kind == .output ? "o" : "i", event.text]
            guard let data = try? JSONSerialization.data(withJSONObject: frame) else { continue }
            lines.append(String(decoding: data, as: UTF8.self))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Output without escape sequences, as plain text.
    func plainText() -> String {
        Self.plain(rawText)
    }

    /// A Markdown runbook: the commands that worked, in order, with when they ran.
    func runbook(host: String, endpoint: String) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        let end = ended ?? Date()
        let minutes = Int(end.timeIntervalSince(started) / 60)
        var lines = ["# Runbook: \(host)", "",
                     "Session on \(endpoint), \(formatter.string(from: started)), \(minutes) min.", "",
                     "## Commands", ""]
        for (number, command) in commands().enumerated() {
            let time = formatter.string(from: command.at)
            lines.append("\(number + 1). `\(command.text)` — \(time)")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Removes ANSI escape sequences (CSI, OSC and the two-byte forms).
    static func plain(_ text: String) -> String {
        let patterns = ["\\x1b\\][^\\x07\\x1b]*(\\x07|\\x1b\\\\)", "\\x1b\\[[0-?]*[ -/]*[@-~]", "\\x1b[@-Z\\\\-_]"]
        var result = text
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            result = regex.stringByReplacingMatches(in: result, range: NSRange(result.startIndex..., in: result), withTemplate: "")
        }
        return result.replacingOccurrences(of: "\r\n", with: "\n")
    }
}
