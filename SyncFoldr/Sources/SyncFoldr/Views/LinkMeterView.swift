import Charts
import SwiftUI
import SyncFoldrCore

/// The one rich instrument panel on screen: live throughput chart paired with
/// the measured link readings. Flat fills, muted grid, a single brass accent.
struct LinkMeterView: View {
    @EnvironmentObject private var model: AppModel
    let job: SyncJob

    private var profile: LinkProfile? { model.profile(for: job.id) }
    private var samples: [ThroughputSample] { model.samples(for: job.id) }
    private var phase: SyncPhase { model.phase(for: job.id) }
    private var isProfiling: Bool { model.isProfiling(job.id) }

    var body: some View {
        SectionBox(padding: 20) {
            VStack(alignment: .leading, spacing: 16) {
                header
                chartBlock
                Hairline()
                readings
            }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            Text("Link meter")
                .font(Theme.ui(14, .medium))
                .foregroundStyle(Theme.textPrimary)

            if let captured = profile?.capturedAt {
                MetaText("measured \(Fmt.relative(captured))")
            }

            Spacer(minLength: 8)

            Button {
                model.profileLink(for: job)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "dial.medium")
                        .font(.system(size: 12, weight: .regular))
                    Text(isProfiling ? "Profiling" : "Profile link")
                }
            }
            .buttonStyle(SecondaryButtonStyle())
            .disabled(isProfiling || model.isRunning(job.id))
        }
    }

    // MARK: Chart

    @ViewBuilder
    private var chartBlock: some View {
        let series = samples.map { (date: $0.timestamp, mbps: max(0, $0.bytesPerSecond) / 1_000_000) }

        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(liveRateText)
                    .font(Theme.mono(22, .medium))
                    .monospacedDigit()
                    .foregroundStyle(series.isEmpty ? Theme.textMuted : Theme.textPrimary)
                    .contentTransition(.numericText())
                Text("throughput")
                    .font(Theme.ui(12))
                    .foregroundStyle(Theme.textMuted)
                Spacer(minLength: 8)
                MetaText(windowLabel)
            }

            if series.count < 2 {
                chartPlaceholder
            } else {
                chart(series: series)
            }
        }
    }

    private var liveRateText: String {
        if let last = samples.last, phase.isInFlight || phase == .paused || phase == .completed {
            return Fmt.rate(last.bytesPerSecond)
        }
        if let progress = model.progress(for: job.id), progress.phase.isInFlight || progress.phase == .paused {
            return Fmt.rate(progress.bytesPerSecond)
        }
        return "0 B/s"
    }

    private var windowLabel: String {
        guard let first = samples.first?.timestamp, let last = samples.last?.timestamp else {
            return "no samples yet"
        }
        return "\(Fmt.clock(first)) – \(Fmt.clock(last))"
    }

    private var chartPlaceholder: some View {
        ZStack {
            RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
                .fill(Theme.inset)
            RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
                .strokeBorder(Theme.hairlineSubtle, lineWidth: 1)
            VStack(spacing: 6) {
                Text("Throughput appears here while a transfer runs")
                    .font(Theme.ui(12))
                    .foregroundStyle(Theme.textMuted)
                Text("one sample per second, last 120 kept")
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.textMuted.opacity(0.75))
            }
        }
        .frame(height: 168)
    }

    private func chart(series: [(date: Date, mbps: Double)]) -> some View {
        let peak = series.map(\.mbps).max() ?? 1
        let top = niceCeiling(peak * 1.18)
        let lower = series.first?.date ?? Date()
        let upper = series.last?.date ?? Date()
        let span = max(upper.timeIntervalSince(lower), 2)
        let domainLower = lower.addingTimeInterval(-span * 0.02)
        let domainUpper = upper.addingTimeInterval(span * 0.02)

        return Chart {
            ForEach(Array(series.enumerated()), id: \.offset) { _, point in
                AreaMark(
                    x: .value("Time", point.date),
                    y: .value("MB/s", point.mbps)
                )
                .interpolationMethod(.monotone)
                .foregroundStyle(Theme.chartFill)

                LineMark(
                    x: .value("Time", point.date),
                    y: .value("MB/s", point.mbps)
                )
                .interpolationMethod(.monotone)
                .foregroundStyle(Theme.brass)
                .lineStyle(StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            }
        }
        .chartXScale(domain: domainLower...domainUpper)
        .chartYScale(domain: 0...top)
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 5)) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0))
                AxisTick(stroke: StrokeStyle(lineWidth: 0))
                AxisValueLabel {
                    if let date = value.as(Date.self) {
                        Text(Fmt.clock(date))
                            .font(Theme.mono(10))
                            .monospacedDigit()
                            .foregroundStyle(Theme.textMuted)
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 1))
                    .foregroundStyle(Theme.chartGrid)
                AxisTick(stroke: StrokeStyle(lineWidth: 0))
                AxisValueLabel {
                    if let mbps = value.as(Double.self) {
                        Text(Fmt.axisMBps(mbps))
                            .font(Theme.mono(10))
                            .monospacedDigit()
                            .foregroundStyle(Theme.textMuted)
                    }
                }
            }
        }
        .chartPlotStyle { plotArea in
            plotArea
                .background(Theme.inset)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
                        .strokeBorder(Theme.hairlineSubtle, lineWidth: 1)
                )
        }
        .frame(height: 168)
        .accessibilityLabel("Transfer throughput over time")
    }

    private func niceCeiling(_ value: Double) -> Double {
        guard value > 0 else { return 1 }
        for step in [0.5, 1, 2, 5, 10, 20, 50, 100, 200, 500, 1000, 2000] as [Double] where value <= step {
            return step
        }
        return (value / 500).rounded(.up) * 500
    }

    // MARK: Readings

    private var readings: some View {
        let columns = [
            GridItem(.flexible(minimum: 220), spacing: 28, alignment: .leading),
            GridItem(.flexible(minimum: 220), spacing: 28, alignment: .leading),
        ]

        return LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
            ReadingRow(
                symbol: "arrow.up.to.line",
                label: "Write",
                value: profile.map { Fmt.mbps($0.measuredWriteMBps) } ?? "—",
                secondary: profile == nil ? nil : "MB/s"
            )
            ReadingRow(
                symbol: "arrow.down.to.line",
                label: "Read",
                value: profile.map { Fmt.mbps($0.measuredReadMBps) } ?? "—",
                secondary: profile == nil ? nil : "MB/s"
            )
            ReadingRow(
                symbol: "timer",
                label: "Latency",
                value: profile.map { Fmt.latency($0.latencyMs) } ?? "—",
                secondary: profile == nil ? nil : "ms"
            )
            ReadingRow(
                symbol: "link",
                label: "Link class",
                value: profile?.linkClass.displayName ?? "Not profiled"
            )
            linkSpeedReading
            ReadingRow(
                symbol: "internaldrive",
                label: "Free space",
                value: profile.map { Fmt.bytes($0.freeBytes) } ?? "—",
                secondary: profile.map { "of \(Fmt.bytes($0.totalBytes))" }
            )
            ReadingRow(
                symbol: "square.stack.3d.up",
                label: "Recommended concurrency",
                value: profile.map { "\($0.recommendedConcurrency)" } ?? "—",
                secondary: profile == nil ? nil : "workers"
            )
            ReadingRow(
                symbol: "cube",
                label: "Chunk size",
                value: profile.map { Fmt.bytes(Int64($0.recommendedChunkBytes)) } ?? "—"
            )
        }
    }

    @ViewBuilder
    private var linkSpeedReading: some View {
        if let speed = profile?.linkSpeedMbps, let parts = Fmt.linkSpeedParts(speed) {
            let interface = profile?.interfaceName ?? "interface"
            ReadingRow(
                symbol: "cable.connector",
                label: "Link speed",
                value: parts.value,
                secondary: "\(parts.unit) · \(interface)"
            )
        } else {
            ReadingRow(
                symbol: "cable.connector",
                label: "Link speed",
                value: "—",
                secondary: profile?.interfaceName
            )
        }
    }
}
