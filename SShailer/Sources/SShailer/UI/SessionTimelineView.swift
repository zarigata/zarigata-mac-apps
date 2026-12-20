import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The Session Timeline sheet: the commands of a session in order, a search over everything that
/// was printed, and exports (asciinema cast, text, Markdown runbook).
struct SessionTimelineView: View {
    let tab: SessionTab
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var failure: String?

    private var timeline: SessionTimeline { tab.timeline }

    var body: some View {
        NavigationStack {
            List {
                if query.isEmpty {
                    Section("Commands") {
                        ForEach(timeline.commands()) { command in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(command.text).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                                Text(Self.time.string(from: command.at)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if tab.maskedSecrets > 0 {
                        Section {
                            Label("\(tab.maskedSecrets) secret\(tab.maskedSecrets == 1 ? "" : "s") masked by the Secret Masker", systemImage: "eye.slash")
                                .foregroundStyle(.secondary)
                        }
                    }
                } else {
                    Section("\(matches.count) match\(matches.count == 1 ? "" : "es")") {
                        ForEach(matches) { line in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(line.text).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                                Text(Self.time.string(from: line.at)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .overlay {
                if timeline.commands().isEmpty, query.isEmpty {
                    ContentUnavailableView("No commands yet", systemImage: "clock",
                                           description: Text("Everything you run in this session is listed here."))
                }
            }
            .searchable(text: $query, prompt: "Search the output")
            .navigationTitle(tab.host.displayName)
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    Menu("Export") {
                        Button("asciinema cast (.cast)") { export("cast") }
                        Button("Text (.txt)") { export("txt") }
                        Button("Runbook (.md)") { export("md") }
                    }
                    .disabled(timeline.events.isEmpty)
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .alert("Cannot export", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("OK") { failure = nil }
            } message: { Text(failure ?? "") }
        }
        .frame(minWidth: 620, minHeight: 440)
    }

    /// Printed lines that contain the search text, with the time their chunk arrived.
    private struct Match: Identifiable {
        let id = UUID()
        let at: Date
        let text: String
    }

    private var matches: [Match] {
        timeline.search(query).flatMap { event in
            SessionTimeline.plain(event.text).components(separatedBy: "\n")
                .filter { $0.range(of: query, options: .caseInsensitive) != nil }
                .prefix(3)
                .map { Match(at: event.at, text: $0.trimmingCharacters(in: CharacterSet.whitespaces)) }
        }
    }

    private static let time: DateFormatter = {
        let formatter = DateFormatter()
        formatter.timeStyle = .medium
        return formatter
    }()

    private func export(_ kind: String) {
        let dims = tab.terminal.terminalDimensions
        let host = tab.host.displayName.replacingOccurrences(of: "/", with: "-")
        let name = "\(host)-\(Int(timeline.started.timeIntervalSince1970)).\(kind)"
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.allowedContentTypes = [UTType(filenameExtension: kind) ?? .data]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let text: String
        switch kind {
        case "cast": text = timeline.asciinemaCast(host: tab.host.displayName, cols: dims.cols, rows: dims.rows)
        case "txt": text = timeline.plainText()
        default: text = timeline.runbook(host: tab.host.displayName, endpoint: tab.host.endpoint)
        }
        do { try text.write(to: url, atomically: true, encoding: .utf8) } catch { failure = "\(error)" }
    }
}
