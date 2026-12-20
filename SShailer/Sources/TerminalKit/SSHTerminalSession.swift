import Core
import Foundation
import SSHCore
import SwiftTerm

/// One terminal tab: pumps an SSH shell channel into a SwiftTerm view and sends the view's
/// keystrokes back. Delegate callbacks arrive on the main actor; the read loop runs off it.
@MainActor
public final class SSHTerminalSession: NSObject, TerminalViewDelegate {
    /// OSC 0/2 title from the remote side.
    public var onTitleChange: ((String) -> Void)?
    /// Fires once when the shell ends: nil = clean EOF, otherwise the transport error.
    public var onDisconnect: ((SSHError?) -> Void)?
    /// Everything the server sent, chunk by chunk (the session timeline listens here).
    public var onOutput: ((Data) -> Void)?
    /// Everything typed or pasted (the timeline's command list).
    public var onInput: ((Data) -> Void)?
    /// Command Guard: a destructive line waits for `confirmCommand` before Return goes out.
    public var isCommandGuardEnabled: () -> Bool = { true }
    public var confirmCommand: ((_ line: String, _ risk: String) async -> Bool)?

    private var channel: SSHChannel?
    private var writeChain: Task<Void, Never>?

    /// Starts reading `shell` into `terminal`. Must be called before the user can type.
    public func attach(_ shell: SSHChannel, to terminal: TerminalView) {
        channel = shell
        let feed = terminal.feedSender
        Task.detached(priority: .userInitiated) { [weak self] in
            var failure: SSHError?
            while true {
                do {
                    let data = try await shell.read()
                    if data.isEmpty { break }
                    feed.feed(byteArray: ArraySlice(data))
                    await self?.deliverOutput(data)
                } catch {
                    failure = error as? SSHError ?? .channelClosed
                    break
                }
            }
            await self?.ended(failure)
        }
    }

    /// Closes the shell channel. Safe to call more than once.
    public func close() async {
        let shell = channel
        channel = nil
        writeChain = nil
        await shell?.close()
    }

    // MARK: - TerminalViewDelegate

    public func send(source: TerminalView, data: ArraySlice<UInt8>) {
        let bytes = Data(data)
        // Return is CR (or LF from Ctrl+J); under the kitty keyboard protocol Shift+Return is `CSI 13;…u`.
        let kittyReturn = bytes.starts(with: [0x1B, 0x5B, 0x31, 0x33]) && bytes.last == 0x75
        if isCommandGuardEnabled(), bytes == Data([0x0d]) || bytes == Data([0x0a]) || kittyReturn {
            // The screen shows a line only after the round trip to the server, so a Return that
            // follows the last character quickly is checked against the locally typed line.
            let shown = Self.currentLine(of: source) ?? ""  // includes the prompt
            let line = typedStale || typedLine.isEmpty ? shown : typedLine
            if let risk = InputGuard.commandRisk(line) {
                // Hold the Return until the user answers; a refusal leaves the line on screen to edit.
                Task { @MainActor in
                    if await confirmCommand?(line, risk) ?? true { forward(bytes) }
                }
                return
            }
        }
        forward(bytes)
    }

    private func forward(_ bytes: Data) {
        noteTyped(bytes)
        onInput?(bytes)
        enqueue { try await $0.write(bytes) }
    }

    /// The current command line as typed locally. Printable text builds it, Return clears it, and a
    /// bracketed paste keeps its newlines because the shell runs the whole buffer on Return.
    private var typedLine = ""
    /// Set by input the local copy cannot follow (Tab, arrow keys); until Return the screen line is used.
    private var typedStale = false
    private var escape = ""
    private var inPaste = false

    private func noteTyped(_ bytes: Data) {
        for scalar in String(decoding: bytes, as: UTF8.self).unicodeScalars {
            if !escape.isEmpty || scalar == "\u{1B}" {
                escape.unicodeScalars.append(scalar)
                if escape.unicodeScalars.count > 1, scalar.value >= 0x40 {
                    if escape == "\u{1B}[200" { inPaste = true }
                    else if escape == "\u{1B}[201" { inPaste = false }
                    else if escape.hasPrefix("\u{1B}[13") { if inPaste { typedLine += "\n" } else { typedLine = ""; typedStale = false } }
                    else { typedStale = true }
                    escape = ""
                }
                continue
            }
            switch scalar {
            case "\r", "\n":
                if inPaste { typedLine += "\n" } else { typedLine = ""; typedStale = false }
            case "\u{03}":
                // Ctrl+C: the shell shows a fresh prompt, so the line starts over (the screen line is just the prompt).
                typedLine = ""; typedStale = false
            case "\u{7F}", "\u{08}":
                if !typedLine.isEmpty { typedLine.removeLast() }
            case let other where other.value < 0x20 || (0x7F...0x9F).contains(other.value):
                typedStale = true  // Tab completion, Ctrl+W…: the screen line is the reliable one
            default:
                typedLine.unicodeScalars.append(scalar)
            }
        }
    }

    private func deliverOutput(_ data: Data) {
        onOutput?(data)
    }

    /// The text between the prompt and the cursor, or nil in a full-screen program (vim, less, top).
    public static func currentLine(of terminal: TerminalView) -> String? {
        guard let snapshot = terminal.terminalContentSnapshot(region: .history(maximumScrollbackRows: -1)),
              !snapshot.inputState.isAlternateBuffer,
              let row = snapshot.rows.first(where: { $0.absoluteRow == snapshot.cursorRow }) else { return nil }
        let line = row.text.trimmingCharacters(in: CharacterSet.whitespaces)
        return line.isEmpty ? nil : line
    }

    public func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        enqueue { try await $0.resize(cols: newCols, rows: newRows) }
    }

    public func setTerminalTitle(source: TerminalView, title: String) {
        onTitleChange?(title)
    }

    public func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    public func scrolled(source: TerminalView, position: Double) {}
    public func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}

    // MARK: - Helpers

    /// Writes and resizes share one chain so their order on the wire is the order the user produced them.
    private func enqueue(_ operation: @escaping @Sendable (SSHChannel) async throws -> Void) {
        guard let channel else { return }
        writeChain = Task { [previous = writeChain] in
            await previous?.value
            // A dead channel is reported by the read loop; nothing to do here.
            try? await operation(channel)
        }
    }

    private func ended(_ error: SSHError?) {
        guard channel != nil else { return } // closed by us
        channel = nil
        onDisconnect?(error)
    }
}
