import SwiftUI

/// Warm graphite palette, spacing and type scale for SyncFoldr.
/// One brass accent; everything else lives on a single neutral ramp.
enum Theme {
    // MARK: Surfaces
    static let bg = Color(hex: 0x1B1A18)
    static let sidebar = Color(hex: 0x171614)
    static let inset = Color(hex: 0x1F1D1B)
    static let raised = Color(hex: 0x232120)
    static let hover = Color(hex: 0x211F1D)
    static let active = Color(hex: 0x2A2826)
    static let control = Color(hex: 0x2B2927)
    static let controlHover = Color(hex: 0x34312E)
    static let track = Color(hex: 0x2C2A27)

    // MARK: Text
    static let textPrimary = Color(hex: 0xECEAE6)
    static let textSecondary = Color(hex: 0xA8A49C)
    static let textMuted = Color(hex: 0x7A766F)

    // MARK: Brass accent
    static let brass = Color(hex: 0xC9A227)
    static let brassHover = Color(hex: 0xD5B13A)
    static let brassPressed = Color(hex: 0xB28F20)
    static let onBrass = Color(hex: 0x1B1A18)

    // MARK: Semantic (toned down)
    static let success = Color(hex: 0x86A87F)
    static let danger = Color(hex: 0xC77B6E)
    static let warning = Color(hex: 0xC9A227)

    // MARK: Lines and chart
    static let hairline = Color.white.opacity(0.08)
    static let hairlineStrong = Color.white.opacity(0.16)
    static let hairlineSubtle = Color.white.opacity(0.05)
    static let chartGrid = Color.white.opacity(0.07)
    static let chartFill = Color(hex: 0xC9A227).opacity(0.12)
    static let focusRing = Color(hex: 0xC9A227).opacity(0.55)

    enum Radius {
        static let control: CGFloat = 8
        static let panel: CGFloat = 10
        static let card: CGFloat = 12
    }

    // MARK: Type
    static func ui(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight)
    }

    static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}

extension Color {
    init(hex: UInt32) {
        let r = Double((hex >> 16) & 0xFF) / 255
        let g = Double((hex >> 8) & 0xFF) / 255
        let b = Double(hex & 0xFF) / 255
        self.init(.sRGB, red: r, green: g, blue: b, opacity: 1)
    }
}
