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
        let report = InputGuard.pasteReport(text)
        guard isPasteGuardEnabled(), report.needsReview else {
            super.paste(sender)
            return
        }
        Task { @MainActor in
            if await reviewPaste?(text, report) ?? true { super.paste(sender) }
        }
    }
}
