import SwiftUI

// MARK: - Button styles

struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: ButtonStyleConfiguration) -> some View {
        PrimaryBody(configuration: configuration, isEnabled: isEnabled)
    }

    struct PrimaryBody: View {
        let configuration: ButtonStyleConfiguration
        let isEnabled: Bool
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(Theme.ui(13, .medium))
                .foregroundStyle(Theme.onBrass.opacity(isEnabled ? 1 : 0.6))
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(
                    RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
                        .fill(background)
                )
                .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
                .opacity(configuration.isPressed ? 0.9 : 1)
                .onHover { hovering = $0 }
        }

        private var background: Color {
            if !isEnabled { return Theme.brass.opacity(0.32) }
            if configuration.isPressed { return Theme.brassPressed }
            if hovering { return Theme.brassHover }
            return Theme.brass
        }
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    var tint: Color = Theme.textPrimary
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: ButtonStyleConfiguration) -> some View {
        SecondaryBody(configuration: configuration, isEnabled: isEnabled, tint: tint)
    }

    struct SecondaryBody: View {
        let configuration: ButtonStyleConfiguration
        let isEnabled: Bool
        let tint: Color
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(Theme.ui(13, .medium))
                .foregroundStyle(tint.opacity(isEnabled ? 1 : 0.4))
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(
                    RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
                        .fill(configuration.isPressed ? Theme.control : (hovering ? Theme.controlHover : Theme.control))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
                        .strokeBorder(Theme.hairline, lineWidth: 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
                .opacity(configuration.isPressed ? 0.92 : 1)
                .onHover { hovering = $0 && isEnabled }
        }
    }
}

struct GhostButtonStyle: ButtonStyle {
    var tint: Color = Theme.textSecondary
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: ButtonStyleConfiguration) -> some View {
        GhostBody(configuration: configuration, isEnabled: isEnabled, tint: tint)
    }

    struct GhostBody: View {
        let configuration: ButtonStyleConfiguration
        let isEnabled: Bool
        let tint: Color
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(Theme.ui(12, .medium))
                .foregroundStyle(isEnabled ? (hovering ? Theme.textPrimary : tint) : Theme.textMuted.opacity(0.5))
                .padding(.horizontal, 8)
                .frame(height: 26)
                .background(
                    RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
                        .fill(hovering && isEnabled ? Theme.hover : Color.clear)
                )
                .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
                .opacity(configuration.isPressed ? 0.8 : 1)
                .onHover { hovering = $0 && isEnabled }
        }
    }
}

struct IconButtonStyle: ButtonStyle {
    var size: CGFloat = 24
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: ButtonStyleConfiguration) -> some View {
        IconBody(configuration: configuration, isEnabled: isEnabled, size: size)
    }

    struct IconBody: View {
        let configuration: ButtonStyleConfiguration
        let isEnabled: Bool
        let size: CGFloat
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(hovering && isEnabled ? Theme.textPrimary : Theme.textSecondary)
                .frame(width: size, height: size)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(hovering && isEnabled ? Theme.hover : Color.clear)
                )
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .opacity(configuration.isPressed ? 0.75 : 1)
                .onHover { hovering = $0 && isEnabled }
        }
    }
}

// MARK: - Primitives

struct Hairline: View {
    var body: some View {
        Rectangle()
            .fill(Theme.hairline)
            .frame(height: 1)
    }
}

/// A quiet surface container with nested radius and a hairline border.
struct SectionBox<Content: View>: View {
    var padding: CGFloat = 20
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                    .fill(Theme.raised)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                    .strokeBorder(Theme.hairline, lineWidth: 1)
            )
    }
}

/// Section header: sentence case title with optional trailing accessories.
struct SectionHeader<Trailing: View>: View {
    let title: String
    @ViewBuilder var trailing: Trailing

    init(_ title: String, @ViewBuilder trailing: () -> Trailing = { EmptyView() }) {
        self.title = title
        self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Text(title)
                .font(Theme.ui(14, .medium))
                .foregroundStyle(Theme.textPrimary)
            Spacer(minLength: 8)
            trailing
        }
    }
}

/// A labelled reading with leading icon, used in the LinkMeter and summaries.
struct ReadingRow: View {
    let symbol: String
    let label: String
    let value: String
    var secondary: String? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(Theme.textMuted)
                .frame(width: 18, alignment: .center)
                .accessibilityHidden(true)
            Text(label)
                .font(Theme.ui(13))
                .foregroundStyle(Theme.textSecondary)
            Spacer(minLength: 12)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(value)
                    .font(Theme.mono(13, .medium))
                    .monospacedDigit()
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(value)
                if let secondary {
                    Text(secondary)
                        .font(Theme.mono(11, .medium))
                        .foregroundStyle(Theme.textMuted)
                        .lineLimit(1)
                        .layoutPriority(1)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Quiet meta text in mono muted.
struct MetaText: View {
    let text: String
    var size: CGFloat = 11

    init(_ text: String, size: CGFloat = 11) {
        self.text = text
        self.size = size
    }

    var body: some View {
        Text(text)
            .font(Theme.mono(size, .regular))
            .monospacedDigit()
            .foregroundStyle(Theme.textMuted)
            .lineLimit(1)
            .truncationMode(.middle)
    }
}

/// Label + control row used in the job sheet.
struct FormRow<Content: View>: View {
    let label: String
    var alignment: VerticalAlignment = .center
    @ViewBuilder var content: Content

    var body: some View {
        HStack(alignment: alignment, spacing: 16) {
            Text(label)
                .font(Theme.ui(13))
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 148, alignment: .leading)
            content
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Group container for form sections.
struct FormGroup<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(Theme.ui(12, .medium))
                .foregroundStyle(Theme.textMuted)
            VStack(alignment: .leading, spacing: 12) {
                content
            }
        }
    }
}
