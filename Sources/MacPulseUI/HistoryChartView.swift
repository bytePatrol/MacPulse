// The 60-second history charts. `HistoryChartView` is the generic card (title, current
// value, area + line chart on a fixed 0–100% axis); `CPUHistoryChartView` and
// `MemoryHistoryChartView` are thin wrappers that pick its title, icon and colour.

import SwiftUI
import Charts
import MacPulseCore

// MARK: - Generic chart card

/// A Swift Charts line/area chart displaying metric history over a sliding time window.
public struct HistoryChartView: View {
    public let title: String
    public let icon: String
    public let tintColor: Color
    public let samples: [MetricSample]
    public let historyWindow: TimeInterval

    public init(
        title: String,
        icon: String,
        tintColor: Color = .accentColor,
        samples: [MetricSample],
        historyWindow: TimeInterval = 60
    ) {
        self.title = title
        self.icon = icon
        self.tintColor = tintColor
        self.samples = samples
        self.historyWindow = max(1, historyWindow)
    }

    /// The newest sample; its value is shown in the header.
    private var currentSample: MetricSample? {
        samples.last
    }

    /// Always exactly `historyWindow` seconds wide, ending at the newest sample, so the
    /// chart scrolls smoothly instead of stretching while history fills up.
    private var xDomain: ClosedRange<Date> {
        let end = currentSample?.timestamp ?? Date()
        let start = end.addingTimeInterval(-historyWindow)
        return start...end
    }

    /// Fill under the line: the tint fading to almost transparent.
    private var gradient: LinearGradient {
        LinearGradient(
            colors: [tintColor.opacity(0.35), tintColor.opacity(0.02)],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            headerView

            if samples.isEmpty {
                emptyStateView
            } else {
                chartView
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity)
        .cardBackground()
    }

    // MARK: Pieces

    /// Icon, title and the current value.
    private var headerView: some View {
        HStack(spacing: 8) {
            IconBadge(icon: icon, color: tintColor)

            Text(title)
                .font(.headline)
                .foregroundStyle(.primary)

            Spacer()

            if let current = currentSample {
                Text(formatPercent(current.value))
                    .font(.title3.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
            }
        }
    }

    /// Shown before the first sample arrives.
    private var emptyStateView: some View {
        VStack(spacing: 8) {
            Spacer()
            Image(systemName: "chart.xyaxis.line")
                .font(.largeTitle)
                .foregroundStyle(.tertiary)
            Text("No history samples yet")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .frame(maxWidth: .infinity, minHeight: 180)
    }

    /// Area + line marks, dashed grid lines, % labels on Y and clock times on X.
    private var chartView: some View {
        Chart {
            ForEach(samples) { (sample: MetricSample) in
                AreaMark(
                    x: .value("Time", sample.timestamp),
                    y: .value("Percentage", sample.value)
                )
                .foregroundStyle(gradient)
                .interpolationMethod(.monotone)

                LineMark(
                    x: .value("Time", sample.timestamp),
                    y: .value("Percentage", sample.value)
                )
                .foregroundStyle(tintColor)
                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                .interpolationMethod(.monotone)
            }
        }
        .chartYScale(domain: 0...100)
        .chartXScale(domain: xDomain)
        .chartYAxis {
            AxisMarks(values: [0, 25, 50, 75, 100]) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 3]))
                    .foregroundStyle(Color(nsColor: .separatorColor).opacity(0.4))
                AxisValueLabel {
                    if let intVal = value.as(Int.self) {
                        Text("\(intVal)%")
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 5)) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 3]))
                    .foregroundStyle(Color(nsColor: .separatorColor).opacity(0.4))
                AxisValueLabel {
                    if let date = value.as(Date.self) {
                        Text(date, format: .dateTime.hour().minute().second())
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .frame(minHeight: 180)
        .animation(.easeInOut(duration: 0.25), value: samples)
    }
}

// MARK: - CPU and memory variants

/// Swift Charts line/area chart specialized for CPU history.
public struct CPUHistoryChartView: View {
    public let samples: [MetricSample]
    public let historyWindow: TimeInterval

    public init(samples: [MetricSample], historyWindow: TimeInterval = 60) {
        self.samples = samples
        self.historyWindow = historyWindow
    }

    public var body: some View {
        HistoryChartView(
            title: "CPU History",
            icon: "chart.line.uptrend.xyaxis",
            tintColor: .blue,
            samples: samples,
            historyWindow: historyWindow
        )
    }
}

/// Swift Charts line/area chart specialized for Memory history.
public struct MemoryHistoryChartView: View {
    public let samples: [MetricSample]
    public let historyWindow: TimeInterval

    public init(samples: [MetricSample], historyWindow: TimeInterval = 60) {
        self.samples = samples
        self.historyWindow = historyWindow
    }

    public var body: some View {
        HistoryChartView(
            title: "Memory History",
            icon: "memorychip",
            tintColor: .purple,
            samples: samples,
            historyWindow: historyWindow
        )
    }
}
