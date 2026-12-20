import AppKit
import ServiceManagement

final class App: NSObject, NSApplicationDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let toggle = NSMenuItem(title: "", action: #selector(flip), keyEquivalent: "")
    let sleeping = frames("sleep", 2), crazy = frames("crazy", 4)
    var caffeinate: Process?
    var timer: Timer?
    var frame = 0

    static func frames(_ name: String, _ count: Int) -> [NSImage] {
        (1...count).map {
            let img = NSImage(contentsOf: Bundle.main.url(forResource: "\(name)-\($0)", withExtension: "svg")!)!
            img.size = NSSize(width: 28, height: 18)
            img.isTemplate = true // follows the menu bar's light/dark color
            return img
        }
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        try? SMAppService.mainApp.register() // start with the Mac; turn off in System Settings > Login Items
        let menu = NSMenu()
        toggle.target = self
        menu.addItem(toggle)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit", action: #selector(NSApp.terminate), keyEquivalent: "q")
        item.menu = menu
        render()
    }

    @objc func flip() {
        if let p = caffeinate {
            p.terminate()
            caffeinate = nil
        } else {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/caffeinate")
            // -w: caffeinate exits by itself if this app dies, so the Mac never stays awake by accident
            p.arguments = ["-di", "-w", "\(getpid())"]
            do { try p.run(); caffeinate = p } catch { NSSound.beep() }
        }
        render()
    }

    func render() {
        let on = caffeinate != nil
        let images = on ? crazy : sleeping
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: on ? 0.15 : 0.9, repeats: true) { [weak self] _ in
            guard let self else { return }
            frame = (frame + 1) % images.count
            item.button?.image = images[frame]
        }
        timer?.tolerance = 0.05
        frame = 0
        item.button?.image = images[0]
        item.button?.setAccessibilityLabel(on ? "Caffeinate on" : "Caffeinate off")
        toggle.title = on ? "Turn off" : "Turn on"
        toggle.state = on ? .on : .off
    }

    func applicationWillTerminate(_ n: Notification) { caffeinate?.terminate() }
}

let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.accessory) // menu bar only, no Dock icon
app.run()
