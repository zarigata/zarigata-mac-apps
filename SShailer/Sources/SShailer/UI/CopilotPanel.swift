import Core
import SwiftUI
import SwiftTerm

/// Right-hand inspector: what the model will see, the one-click actions, and the answers.
/// Answers never type into the terminal by themselves; "Insert at prompt" puts one line at the cursor.
struct CopilotPanel: View {
    @Environment(AppModel.self) private var model
    let tab: SessionTab
    @State private var question = ""

    var body: some View {
        VStack(spacing: 0) {
            contextChips
            actionGrid
            questionField
            Divider()
            answers
        }
        .navigationTitle("Copilot")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if model.copilot.isWorking {
                    Button { model.copilot.stop() } label: { Image(systemName: "stop.fill") }
                        .help("Stop the answer")
                }
                Button { model.copilot.clear() } label: { Image(systemName: "trash") }
                    .help("Clear history")
                    .disabled(model.copilot.history.isEmpty)
            }
        }
    }

    private var contextChips: some View {
        let context = Copilot.context(for: tab, lines: model.settings.value.ai.contextLines)
        let ai = model.settings.value.ai
        return HStack(spacing: 6) {
            Chip(context.host)
            Chip(context.hasSelection ? "selection" : "last \(context.lines) lines")
            Chip(ai.model.isEmpty ? "auto model" : ai.model)
            if ai.localOnly { Chip("local only") }
        }
        .font(.caption)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
    }

    private var actionGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
            ForEach(Copilot.Action.grid) { action in
                Button {
                    model.copilot.run(action, tab: tab)
                } label: {
                    VStack(spacing: 2) {
                        Text(action.label).font(.callout)
                        Text(action.hint).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                }
                .controlSize(.large)
                .help(action.hint)
                .disabled(model.copilot.isWorking)
            }
        }
        .padding(.horizontal, 8)
    }

    private var questionField: some View {
        HStack {
            TextField("Ask about this session, or describe a command…", text: $question, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...3)
                .onSubmit { ask() }
            Button { ask() } label: { Image(systemName: "paperplane.fill") }
                .disabled(question.trimmingCharacters(in: .whitespaces).isEmpty || model.copilot.isWorking)
                .help("Send")
        }
        .padding(8)
    }

    private func ask() {
        let text = question.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        model.copilot.run(.ask, question: text, tab: tab)
        question = ""
    }

    private var answers: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if let error = model.copilot.error {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.secondary)
                            .font(.callout)
                    }
                    ForEach(model.copilot.history) { exchange in
                        ExchangeView(exchange: exchange, tab: tab)
                            .id(exchange.id)
                    }
                }
                .padding(10)
            }
            .onChange(of: model.copilot.current?.answer.count ?? 0) { _, _ in
                if let last = model.copilot.history.last { proxy.scrollTo(last.id, anchor: .bottom) }
            }
            .onChange(of: model.copilot.history.count) { _, _ in
                if let last = model.copilot.history.last { proxy.scrollTo(last.id, anchor: .bottom) }
            }
            .overlay {
                if model.copilot.history.isEmpty {
                    ContentUnavailableView("No answers yet", systemImage: "sparkles",
                                           description: Text("Explain, Fix or Summarize the session. Secrets are redacted before anything leaves this Mac."))
                }
            }
        }
    }
}

private struct Chip: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(.quaternary, in: Capsule())
            .lineLimit(1)
    }
}

/// One question and its streaming answer.
private struct ExchangeView: View {
    @Environment(AppModel.self) private var model
    let exchange: Copilot.Exchange
    let tab: SessionTab
    @State private var showActions = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(exchange.action).font(.caption).fontWeight(.semibold)
                Text(exchange.host).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text("redacted \(exchange.redacted)")
                    .font(.caption2)
                    .foregroundStyle(exchange.redacted > 0 ? .orange : .secondary)
                    .help("Secrets replaced with [redacted] before the text was sent")
            }
            if !exchange.question.isEmpty {
                Text(exchange.question).font(.caption).italic().lineLimit(2)
            }
            if let markdown = Self.plainAnswer(exchange.answer) {
                Text(markdown).textSelection(.enabled).font(.callout)
            } else {
                Text(exchange.answer.isEmpty && !exchange.failed ? "…" : exchange.answer)
                    .textSelection(.enabled).font(.callout)
            }
            if let command = Copilot.insertableCommand(from: exchange.answer), !exchange.failed {
                HStack {
                    Button("Insert at prompt") { insert(command) }
                        .controlSize(.small)
                        .help("Types the first command at the cursor; press Return yourself to run it")
                    Text(command).font(.caption2).lineLimit(1).foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 10) {
                if !exchange.answer.isEmpty {
                    Button("Copy") { copyToPasteboard(exchange.answer) }
                }
                if exchange.answer.contains("```") {
                    Button("Copy code") { copyToPasteboard(codeBlocks(exchange.answer)) }
                }
                Spacer()
                Button { model.copilot.remove(exchange) } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain)
            }
            .controlSize(.small)
            .font(.caption)
        }
        .padding(10)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }

    /// The answer is model output over untrusted terminal text: its links stay plain text.
    private static func plainAnswer(_ text: String) -> AttributedString? {
        guard var markdown = try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) else { return nil }
        for run in markdown.runs where run.link != nil { markdown[run.range].link = nil }
        return markdown
    }

    private func insert(_ command: String) {
        tab.terminal.send(data: Array(command.utf8)[...])
        tab.terminal.window?.makeFirstResponder(tab.terminal)
    }

    /// Bodies of the fenced code blocks, without their language tags.
    private func codeBlocks(_ answer: String) -> String {
        answer.components(separatedBy: "```").enumerated()
            .filter { $0.offset % 2 == 1 }
            .map { _, block in
                let lines = block.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
                // A first line without spaces is the language tag (`bash`).
                return lines.first.map { $0.contains(" ") || $0.isEmpty } == true ? block : lines.dropFirst().joined()
            }
            .joined(separator: "\n")
    }
}
