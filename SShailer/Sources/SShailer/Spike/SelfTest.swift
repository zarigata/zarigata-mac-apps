import AIKit
import AppKit
import ApplicationServices
import Core
import SwiftTerm

// Regression checks that drive the real app (the window, SessionTab, ConnectionPool, PromptCenter) and exit.
// Run them with SSHAILER_DATA_DIR pointing at a scratch directory so user data is never touched.

extension AppModel {
    /// Called once the main window is on screen; runs the test mode named on the command line.
    func windowReady() {
        guard let testMode else { return }
        setvbuf(stdout, nil, _IONBF, 0)
        switch testMode {
        case "--self-test": Task { await runSelfTest() }
        default: Task { await runLaunchCheck() }
        }
    }

    // MARK: - A1 self-test (window renders, typing works, settled phys_footprint ≤ 80 MB)

    private func runSelfTest() async {
        var checks = Checks()
        let env = ProcessInfo.processInfo.environment
        guard let portText = env["SPIKE_PORT"], let port = Int(portText), let user = env["SPIKE_USER"],
              let keyPath = env["SPIKE_KEY"] else {
            print("SPIKE_PORT, SPIKE_USER and SPIKE_KEY are required")
            exit(2)
        }
        prompts.autoAnswer = { _ in [] }  // trusts the unknown host key without a sheet
        let profile = HostProfile(name: "A1 self-test", hostname: "127.0.0.1", port: port, username: user,
                                  auth: [.keyFile(path: keyPath)])
        // The memory gate is measured at the standard window size; macOS otherwise restores the last frame.
        NSApp.windows.first { $0.isVisible }?.setContentSize(NSSize(width: 1000, height: 640))
        // The Copilot inspector stays open for the whole run, so its views are part of the memory gate.
        showCopilot = true
        let tab = connect(to: profile)
        let connected = await waitFor("connection") { tab.phase == .connected }
        checks.check("connects through the app path (key file, TOFU)", connected, connected ? tab.host.endpoint : SelfTest.describe(tab.phase))
        guard connected else { finish("A1 SELF-TEST", checks) }

        let terminal = tab.terminal
        func screen() -> String { terminal.visibleRowsText(0..<terminal.terminalDimensions.rows).joined(separator: "\n") }
        let window = NSApp.windows.first { $0.isVisible }
        func pressReturn() {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                         timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window?.windowNumber ?? 0,
                                         context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                                         isARepeat: false, keyCode: 36)!
            terminal.keyDown(with: event)
        }

        // A login shell may discard typeahead that lands before its first prompt: wait for output first.
        let dims = terminal.terminalDimensions
        let prompted = await waitFor("first prompt") { !screen().trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        checks.check("shell output reaches the screen (\(dims.cols)x\(dims.rows))", prompted)
        guard prompted else { finish("A1 SELF-TEST", checks) }
        try? await Task.sleep(for: .milliseconds(200))

        // The command line goes in through the view's inputSender (the paste path), the Return key through
        // the view's keyDown (the path every physical key press takes).
        terminal.inputSender.send(data: ArraySlice("echo SPIKE_OK $((40+2)) size=$(stty size)".utf8))
        pressReturn()
        let expected = "SPIKE_OK 42 size=\(dims.rows) \(dims.cols)"
        let typed = await waitFor("echo output") { screen().contains(expected) }
        checks.check("typing works", typed, "\"\(expected)\" on screen: \(typed)")

        // Phase 7: the Copilot reads the live terminal and redacts what it sends; with SPIKE_AI_LIVE=1 it also
        // streams one answer from the local Ollama.
        let context = Copilot.context(for: tab, lines: 40)
        checks.check("copilot context comes from the terminal", context.lines > 0 && context.text.contains("SPIKE_OK"),
                     "\(context.lines) lines")
        let redacted = Redactor.redact("PASSWORD=hunter2 " + context.text)
        checks.check("copilot redacts secrets", redacted.count == 1 && !redacted.text.contains("hunter2"),
                     "\(redacted.count) items")
        let insertable = Copilot.insertableCommand(from: "Run this:\n```bash\nls -la\nrm -rf /\n```") == "ls -la"
            && Copilot.insertableCommand(from: "Run:\n```bash\nls -la\r\n```") == "ls -la"  // the CR is dropped, not typed
            && Copilot.insertableCommand(from: "$ sudo apt install -y curl\r") == "sudo apt install -y curl"
        checks.check("copilot keeps commands single-line on insert", insertable)
        if env["SPIKE_AI_LIVE"] == "1" {
            copilot.run(.ask, question: "Reply with the single word OK.", tab: tab)
            let answered = await waitFor("copilot answer", timeout: 120) { [weak self] in
                guard let self, let last = self.copilot.history.last, !self.copilot.isWorking else { return false }
                return !last.answer.isEmpty || last.failed
            }
            let answer = copilot.history.last?.answer ?? ""
            checks.check("copilot streams an answer", answered && !answer.isEmpty,
                         String(answer.prefix(60)) + (copilot.error.map { " error: \($0)" } ?? ""))
        }

        // Phase 8: the Command Guard holds a destructive Return until confirmed, the Paste Guardian shows a
        // multi-line paste first, the timeline and the Secret Masker see what went past, the Host Radar probes.
        let risky = "git branch -D never_exists"
        prompts.autoAnswer = { _ in nil }  // refuse
        terminal.inputSender.send(data: ArraySlice(risky.utf8))
        pressReturn()
        try? await Task.sleep(for: .milliseconds(800))
        let held = !screen().contains("fatal:")
        checks.check("command guard holds a destructive command", held, held ? "Return waited" : "it ran anyway")
        prompts.autoAnswer = { _ in [] }  // confirm
        pressReturn()
        let ran = await waitFor("guarded command") { screen().contains("fatal:") }
        checks.check("command guard runs it after confirmation", ran)
        checks.check("timeline records commands and output",
                     tab.timeline.commands().contains { $0.text == risky } && tab.timeline.events.contains { $0.kind == .output && $0.text.contains("SPIKE_OK") })
        terminal.inputSender.send(data: ArraySlice("echo PASSWORD=hunter2".utf8))
        pressReturn()
        let leaked = await waitFor("secret on screen") { screen().contains("hunter2") }
        checks.check("secret masker keeps it out of the timeline",
                     leaked && tab.maskedSecrets > 0 && !tab.timeline.rawText.contains("hunter2"), "\(tab.maskedSecrets) masked")
        // clearContents first: a plain setString can leave the previous owner's content in place.
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("echo PASTE_A\necho PASTE_B", forType: .string)
        prompts.autoAnswer = { _ in nil }
        terminal.paste(NSPasteboard.general)
        try? await Task.sleep(for: .milliseconds(600))
        checks.check("paste guardian holds a multi-line paste", !screen().contains("PASTE_B"))
        prompts.autoAnswer = { _ in [] }
        terminal.paste(NSPasteboard.general)
        let pasted = await waitFor("paste") { screen().contains("PASTE_B") }
        checks.check("paste guardian pastes after confirmation", pasted)
        pressReturn()  // a bracketed paste waits for Return before the shell runs it
        try? await Task.sleep(for: .milliseconds(400))
        checks.check("paste guardian passes a single line through", !InputGuard.pasteReport("ls").needsReview)
        let live = await HostRadar.probe(profile)
        let dead = await HostRadar.probe(HostProfile(name: "closed", hostname: "127.0.0.1", port: 1, username: user, auth: []))
        checks.check("host radar tells an open port from a closed one",
                     live.reachable && live.latencyMS != nil && !dead.reachable,
                     "ssh \(live.latencyMS ?? -1) ms, port 1 \(dead.reachable ? "open" : "closed")")
        checks.check("update checker compares date versions",
                     UpdateChecker.isNewer("2026.12.21", than: "2026.12.20")
                        && UpdateChecker.isNewer("2027.1.1", than: "2026.12.20")
                        && !UpdateChecker.isNewer("2026.12.20", than: "2026.12.20")
                        && !UpdateChecker.isNewer("2026.9.1", than: "2026.10.1"))
        // Voice Over names: every button in the window's accessibility tree must carry one (the Xcode
        // accessibility auditor needs Xcode, which this machine lacks, so the self-test covers the naming
        // part of the plan's audit). SwiftUI builds its tree only once an assistive client asks, so this
        // goes through the system accessibility API on our own process, as Voice Over does.
        let app = AXUIElementCreateApplication(getpid())
        AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        try? await Task.sleep(for: .milliseconds(500))
        func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
            var value: CFTypeRef?
            return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
        }
        func buttons(in element: AXUIElement, depth: Int) -> [AXUIElement] {
            guard depth < 30 else { return [] }
            let own = (attribute(element, kAXRoleAttribute) as? String) == kAXButtonRole ? [element] : []
            let children = (attribute(element, kAXChildrenAttribute) as? [AXUIElement]) ?? []
            return own + children.flatMap { buttons(in: $0, depth: depth + 1) }
        }
        // The traffic lights are named by their subrole (Voice Over says "close button" from it).
        let trafficLights: Set<String> = [kAXCloseButtonSubrole, kAXMinimizeButtonSubrole, kAXZoomButtonSubrole]
        let found = buttons(in: app, depth: 0).filter { !trafficLights.contains(attribute($0, kAXSubroleAttribute) as? String ?? "") }
        let names = found.map { (attribute($0, kAXDescriptionAttribute) as? String ?? "") + (attribute($0, kAXTitleAttribute) as? String ?? "") }
        checks.check("buttons are named for Voice Over", found.count >= 4 && names.allSatisfy { !$0.isEmpty },
                     "\(found.count) buttons: " + names.joined(separator: ", "))

        // The gate is phys_footprint (Activity Monitor's Memory column): `ps -o rss=` also counts shared
        // system-framework pages and the window's IOSurface backing store (docs/spike-results.md). First paint
        // warms CoreText and friends; sample each second until two samples differ by less than 1 MB.
        // SPIKE_HOLD=<seconds> adds a fixed wait first.
        if let hold = env["SPIKE_HOLD"], let seconds = UInt32(hold) {
            print("holding \(seconds)s before the memory check…"); try? await Task.sleep(for: .seconds(seconds))
        }
        var previous: UInt64 = 0
        var samples = 0
        for _ in 0..<15 {
            try? await Task.sleep(for: .seconds(1))
            let current = currentFootprintBytes() ?? 0
            samples += 1
            if current > 0, abs(Int64(current) - Int64(previous)) < 1_048_576 { break }
            previous = current
        }
        let size = window.map { "\(Int($0.frame.width))x\(Int($0.frame.height))" } ?? "?"
        if let kb = currentRSSKB() {
            print(String(format: "  ps -o rss= %d KB = %.1f MB at %@ (reported, not gated)", kb, Double(kb) / 1024, size))
        }
        if let bytes = currentFootprintBytes() {
            let mb = Double(bytes) / 1_048_576
            checks.check("phys_footprint ≤ 80 MB", bytes <= 80 * 1_048_576, String(format: "%.1f MB after %d s settled, window %@", mb, samples, size))
        } else {
            checks.check("phys_footprint ≤ 80 MB", false, "task_info unavailable")
        }

        // Measured before the render check: that offscreen bitmap is test instrumentation, not app memory.
        let rendered = SelfTest.rendersContent(in: terminal)
        checks.check("window renders", rendered, rendered ? "offscreen bitmap has text pixels" : "offscreen bitmap is blank")

        guard let window else { finish("A1 SELF-TEST", checks) }
        let before = terminal.terminalDimensions
        let current = window.contentRect(forFrameRect: window.frame).size
        window.setContentSize(NSSize(width: current.width - 160, height: current.height - 120))
        let resized = await waitFor("view resize") { terminal.terminalDimensions != before }
        if resized {
            // The pty-req is chained ahead of the next write, so a short pause is only for the server's sake.
            try? await Task.sleep(for: .milliseconds(250))
            let now = terminal.terminalDimensions
            terminal.inputSender.send(data: ArraySlice("stty size".utf8))
            pressReturn()
            let reached = await waitFor("stty after resize") { screen().contains("\(now.rows) \(now.cols)") }
            checks.check("resize reaches the PTY", reached, "\(before.cols)x\(before.rows) → \(now.cols)x\(now.rows)")
        } else {
            checks.check("resize reaches the PTY", false)
        }
        traceRSS("after resize")
        finish("A1 SELF-TEST", checks)
    }

    // MARK: - A8 launch check (launches from Finder: `open SShailer.app --args --launch-check`)

    private func runLaunchCheck() async {
        var checks = Checks()
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        let tab = openTab(for: HostProfile(name: "launch check", hostname: "localhost", port: 22, username: NSUserName(), auth: []))
        tab.terminal.feed(text: "SShailer \(version) launch check from \(Bundle.main.bundlePath)\r\n")
        try? await Task.sleep(for: .milliseconds(500))
        checks.check("running from an .app bundle", Bundle.main.bundleURL.pathExtension == "app", Bundle.main.bundlePath)
        checks.check("window is on screen", NSApp.windows.contains { $0.isVisible })
        let rendered = SelfTest.rendersContent(in: tab.terminal)
        checks.check("terminal paints", rendered, rendered ? "offscreen bitmap has text pixels" : "offscreen bitmap is blank")
        traceRSS("launch check")
        finish("A8 LAUNCH CHECK", checks)
    }
}

enum SelfTest {
    /// Draws the view offscreen and looks for more than one colour: proof that AppKit paints the view.
    @MainActor
    static func rendersContent(in view: NSView) -> Bool {
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds),
              let pixels = bitmap.bitmapData, bitmap.bitsPerPixel == 32 else { return false }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        var colours = Set<UInt32>()
        for y in stride(from: 0, to: bitmap.pixelsHigh, by: 8) {
            for x in stride(from: 0, to: bitmap.pixelsWide, by: 8) {
                let o = y * bitmap.bytesPerRow + x * 4
                colours.insert(UInt32(pixels[o]) << 24 | UInt32(pixels[o + 1]) << 16 | UInt32(pixels[o + 2]) << 8 | UInt32(pixels[o + 3]))
            }
        }
        return colours.count > 1
    }

    @MainActor
    static func describe(_ phase: SessionTab.Phase) -> String {
        switch phase {
        case .idle: return "idle"
        case .connecting: return "still connecting"
        case .connected: return "connected"
        case .ended(let reason): return "ended: \(reason ?? "closed")"
        }
    }
}
