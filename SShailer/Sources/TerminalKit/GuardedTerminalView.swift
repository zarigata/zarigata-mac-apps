import AppKit
import Core
import SwiftTerm

/// A `TerminalView` with the Paste Guardian: a paste that carries more than one line, hidden
/// characters or a destructive command is shown to the user first (this defeats pastejacking,
/// where a web page hides commands in what looks like a one-line copy).
open class GuardedTerminalView: TerminalView {
    public var isPasteGuardEnabled: () -> Bool = { true }
    /// Asks the user; return true to paste.
    public var reviewPaste: ((_ text: String, _ report: InputGuard.PasteReport) async -> Bool)?

    public override func paste(_ sender: Any) {
        let text = NSPasteboard.general.string(forType: .string) ?? ""
        guard let report = review(text) else {
            super.paste(sender)
            return
        }
        Task { @MainActor in
            if await reviewPaste?(text, report) ?? true { super.paste(sender) }
        }
    }

    /// Text input clients (IME, dictation) commit through here rather than `paste`; text that carries
    /// a line break gets the same review, because a line break runs the line.
    public override func insertText(_ string: Any, replacementRange: NSRange) {
        guard let text = string as? String, let report = review(text) else {
            super.insertText(string, replacementRange: replacementRange)
            return
        }
        Task { @MainActor in
            if await reviewPaste?(text, report) ?? true { super.insertText(string, replacementRange: replacementRange) }
        }
    }

    /// The report to review, or nil when the text needs none.
    private func review(_ text: String) -> InputGuard.PasteReport? {
        guard isPasteGuardEnabled() else { return nil }
        let report = InputGuard.pasteReport(text)
        return report.needsReview ? report : nil
    }
}
