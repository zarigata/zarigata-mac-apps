import SwiftUI

/// Signature indicator: a source node linked to a destination node with three
/// packet ticks. Ticks travel only while a transfer is in flight (the timeline
/// is paused otherwise); resting ticks are dim dots. No looping decoration.
struct LinkIndicator: View {
    let sourceSymbol: String
    let destinationSymbol: String
    let isTransferring: Bool
    var boxSize: CGFloat = 26
    var symbolSize: CGFloat = 13
    var spacing: CGFloat = 5
    var tickWidth: CGFloat = 14
    var showsTicks: Bool = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var animates: Bool { isTransferring && !reduceMotion }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 18.0, paused: !animates)) { context in
            HStack(spacing: spacing) {
                node(sourceSymbol)
                if showsTicks {
                    ticks(at: context.date)
                }
                node(destinationSymbol)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(isTransferring ? "Transferring" : "Linked")
    }

    private func node(_ symbol: String) -> some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(Theme.inset)
            .frame(width: boxSize, height: boxSize)
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Theme.hairline, lineWidth: 1)
            )
            .overlay(
                Image(systemName: symbol)
                    .font(.system(size: symbolSize, weight: .regular))
                    .foregroundStyle(Theme.textSecondary)
            )
    }

    private func ticks(at date: Date) -> some View {
        let count = 3
        let travel = spacing * 0.5 + (tickWidth - 5) / 2
        let time = animates ? date.timeIntervalSinceReferenceDate : 0

        return ZStack {
            ForEach(0..<count, id: \.self) { index in
                let phase = Double(index) / Double(count)
                let wave = (phase + time * 0.9).truncatingRemainder(dividingBy: 1)
                let offset = animates ? (wave * 2 - 1) * travel : (Double(index) - 1) * 3
                let fade = max(0, sin(wave * .pi))
                RoundedRectangle(cornerRadius: 1, style: .continuous)
                    .fill(Theme.brass)
                    .frame(width: 5, height: 2)
                    .opacity(animates ? 0.18 + 0.82 * fade : 0.32)
                    .offset(x: offset)
            }
        }
        .frame(width: tickWidth, height: 10)
    }
}
