import Foundation

/// One consistent format for every figure shown in the app.
enum Fmt {
    private static let byteUnits = ["B", "KB", "MB", "GB", "TB", "PB"]

    static func bytes(_ value: Int64) -> String {
        bytes(Double(max(0, value)))
    }

    static func bytes(_ value: Double) -> String {
        var v = max(0, value)
        var index = 0
        while v >= 1024 && index < byteUnits.count - 1 {
            v /= 1024
            index += 1
        }
        let unit = byteUnits[index]
        if index == 0 { return String(format: "%.0f %@", v, unit) }
        if v >= 100 { return String(format: "%.0f %@", v, unit) }
        if v >= 10 { return String(format: "%.1f %@", v, unit) }
        if v == v.rounded() { return String(format: "%.0f %@", v, unit) }
        if (v * 10).rounded() == v * 10 { return String(format: "%.1f %@", v, unit) }
        return String(format: "%.2f %@", v, unit)
    }

    static func rate(_ bytesPerSecond: Double) -> String {
        guard bytesPerSecond >= 1 else { return "0 B/s" }
        return bytes(bytesPerSecond) + "/s"
    }

    /// MB/s with a fixed number of significant decimals per magnitude.
    static func mbps(_ value: Double) -> String {
        if value >= 100 { return String(format: "%.0f", value) }
        if value >= 10 { return String(format: "%.1f", value) }
        return String(format: "%.2f", value)
    }

    static func latency(_ ms: Double) -> String {
        if ms >= 100 { return String(format: "%.0f", ms) }
        if ms >= 10 { return String(format: "%.1f", ms) }
        return String(format: "%.2f", ms)
    }

    static func linkSpeedParts(_ mbps: Double) -> (value: String, unit: String)? {
        guard mbps > 0 else { return nil }
        if mbps >= 1000 {
            let gbps = mbps / 1000
            let value = gbps == gbps.rounded() ? String(format: "%.0f", gbps) : String(format: "%.1f", gbps)
            return (value, "Gb/s")
        }
        return (String(format: "%.0f", mbps), "Mb/s")
    }

    static func axisMBps(_ value: Double) -> String {
        if value >= 10 { return String(format: "%.0f", value) }
        if value >= 1 { return String(format: "%.1f", value) }
        return String(format: "%.2f", value)
    }

    private static let clockFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    private static let stampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MMM d, HH:mm"
        return formatter
    }()

    static func clock(_ date: Date) -> String {
        clockFormatter.string(from: date)
    }

    static func stamp(_ date: Date) -> String {
        stampFormatter.string(from: date)
    }

    static func relative(_ date: Date, now: Date = Date()) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 45 { return "just now" }
        if seconds < 3600 { return "\(Int((seconds / 60).rounded())) min ago" }
        if seconds < 86400 { return "\(Int((seconds / 3600).rounded())) h ago" }
        return stamp(date)
    }

    /// Rounded on purpose: the pace of a slow NAS varies too much for minutes on a day-long run.
    static func timeLeft(_ seconds: TimeInterval) -> String {
        if seconds < 60 { return "less than a minute" }
        if seconds < 3600 { return "about \(Int((seconds / 60).rounded(.up))) min" }
        if seconds < 48 * 3600 { return "about \(Int((seconds / 3600).rounded())) h" }
        return "about \(Int((seconds / 86400).rounded())) days"
    }

    static func editableSeconds(_ value: Double) -> String {
        if value == value.rounded() { return String(format: "%.0f", value) }
        var text = String(format: "%.2f", value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }
}
