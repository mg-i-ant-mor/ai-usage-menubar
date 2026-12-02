import Charts
import SwiftUI

@MainActor
@Observable
final class StatisticsModel {
    private(set) var samples: [UsageSample] = []
    private(set) var hasLoaded = false
    @ObservationIgnored private let history: UsageHistory

    init(history: UsageHistory) {
        self.history = history
    }

    func reload(now: Date = Date()) async {
        samples = await history.samples(
            in: DateInterval(start: now.addingTimeInterval(-UsageHistory.retention), end: now)
        )
        hasLoaded = true
    }
}

enum StatisticsPeriod: String, CaseIterable, Identifiable {
    case day, week, month, quarter

    var id: Self { self }

    var title: String {
        switch self {
        case .day: "24h"
        case .week: "7d"
        case .month: "30d"
        case .quarter: "90d"
        }
    }

    var duration: TimeInterval {
        switch self {
        case .day: 86_400
        case .week: 7 * 86_400
        case .month: 30 * 86_400
        case .quarter: UsageHistory.retention
        }
    }
}

struct StatisticsView: View {
    let model: StatisticsModel
    let store: UsageStore
    var calendar: Calendar = .current

    @State private var selection: UsageSeries?
    @State private var period: StatisticsPeriod = .week

    var body: some View {
        Group {
            if !model.hasLoaded {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if allSeries.isEmpty {
                ContentUnavailableView(
                    "No History Yet",
                    systemImage: "chart.xyaxis.line",
                    description: Text("AI Usage records usage while it runs, from when history is turned on in Settings.")
                )
            } else {
                content
            }
        }
        .frame(minWidth: 640, minHeight: 480)
    }

    // MARK: - Data

    private var allSeries: [UsageSeries] {
        Set(model.samples.map(\.series)).sorted { Self.sortKey($0) < Self.sortKey($1) }
    }

    /// Provider order, then the default login first, then account and quota.
    private static func sortKey(_ series: UsageSeries) -> String {
        let provider = ProviderID.allCases.firstIndex(of: series.provider) ?? 0
        let isOther = series.account == series.provider.rawValue ? 0 : 1
        return "\(provider)|\(isOther)|\(series.account)|\(series.kind.title)"
    }

    private var series: UsageSeries? {
        selection.flatMap { allSeries.contains($0) ? $0 : nil } ?? allSeries.first
    }

    private var samples: [UsageSample] {
        guard let series else { return [] }
        let start = Date().addingTimeInterval(-period.duration)
        return model.samples.filter { $0.series == series && $0.time >= start }
    }

    private func title(for series: UsageSeries) -> String {
        var parts = [series.provider.displayName]
        if series.account != series.provider.rawValue {
            let name = store.states[series.provider]?.accounts.first { $0.id == series.account }?.name
            parts.append(name ?? URL(fileURLWithPath: series.account).lastPathComponent)
        }
        parts.append(series.kind.title)
        return parts.joined(separator: " · ")
    }

    // MARK: - Layout

    private var content: some View {
        let samples = self.samples
        let cycles = UsageStatistics.cycles(samples)
        let full = cycles.filter { $0.fullAt != nil }

        return ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                filters
                summary(samples: samples, cycles: cycles, full: full)
                if samples.isEmpty {
                    Text("No readings in this period.")
                        .foregroundStyle(.secondary)
                } else {
                    section("Usage over time") { usageChart(samples: samples, cycles: cycles) }
                    section("Peak per reset cycle") { peakChart(cycles: cycles) }
                    section("Times at 100%") { fullList(full) }
                    section("Usage by hour") { heatmap(samples: samples) }
                }
            }
            .padding(20)
        }
    }

    private var filters: some View {
        HStack {
            Picker("Quota", selection: Binding(get: { series }, set: { selection = $0 })) {
                ForEach(allSeries, id: \.self) { series in
                    Text(title(for: series)).tag(Optional(series))
                }
            }
            .frame(maxWidth: 360)

            Spacer()

            Picker("Period", selection: $period) {
                ForEach(StatisticsPeriod.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 220)
        }
    }

    private func summary(
        samples: [UsageSample],
        cycles: [UsageStatistics.Cycle],
        full: [UsageStatistics.Cycle]
    ) -> some View {
        HStack(spacing: 12) {
            tile("Peak", samples.map(\.usedPercent).max().map { "\(Int($0.rounded()))%" } ?? "–")
            tile("Times at 100%", "\(full.count)")
            tile("Reset cycles", "\(cycles.count)")
            tile("Readings", "\(samples.count)")
        }
    }

    private func tile(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title2.weight(.semibold).monospacedDigit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 10))
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.headline)
            content()
        }
    }

    // MARK: - Charts

    private func usageChart(samples: [UsageSample], cycles: [UsageStatistics.Cycle]) -> some View {
        Chart {
            ForEach(cycles.dropFirst()) { cycle in
                RuleMark(x: .value("Reset", cycle.start))
                    .foregroundStyle(.secondary.opacity(0.5))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
            ForEach(samples, id: \.time) { sample in
                LineMark(x: .value("Time", sample.time), y: .value("Used", sample.usedPercent))
                    .interpolationMethod(.stepEnd)
                    .foregroundStyle(UsagePalette.accent)
            }
        }
        .chartYScale(domain: 0...100)
        .chartYAxis {
            AxisMarks(values: [0, 25, 50, 75, 100]) { value in
                AxisGridLine()
                AxisValueLabel { Text("\(value.as(Int.self) ?? 0)%") }
            }
        }
        .frame(height: 200)
    }

    private func peakChart(cycles: [UsageStatistics.Cycle]) -> some View {
        Chart(cycles) { cycle in
            BarMark(
                // One evenly spaced bar per cycle, labelled by when it started.
                x: .value("Cycle", cycle.start.formatted(.dateTime.day().month(.abbreviated).hour())),
                y: .value("Peak", cycle.peak)
            )
            .foregroundStyle(cycle.peak >= 100 ? UsagePalette.critical : UsagePalette.accent)
        }
        .chartYScale(domain: 0...100)
        .frame(height: 160)
    }

    @ViewBuilder
    private func fullList(_ full: [UsageStatistics.Cycle]) -> some View {
        if full.isEmpty {
            Text("Never full in this period.")
                .foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(full) { cycle in
                    if let fullAt = cycle.fullAt {
                        HStack {
                            Text(fullAt, format: .dateTime.weekday(.abbreviated).day().month().hour().minute())
                            if let reset = cycle.resetsAt {
                                Text("· reset \(reset, format: .dateTime.weekday(.abbreviated).hour().minute())")
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .monospacedDigit()
                    }
                }
            }
        }
    }

    private func heatmap(samples: [UsageSample]) -> some View {
        let usage = UsageStatistics.hourlyUsage(samples, calendar: calendar)
        // Rows top to bottom from the calendar's first weekday; row 0 is the bottom.
        let weekdays = (0..<7).map { (calendar.firstWeekday - 1 + $0) % 7 + 1 }
        let names = calendar.shortWeekdaySymbols
        func row(_ index: Int) -> Int { 6 - index }

        return Chart {
            ForEach(Array(weekdays.enumerated()), id: \.offset) { index, weekday in
                ForEach(0..<24, id: \.self) { hour in
                    RectangleMark(
                        xStart: .value("Hour", hour),
                        xEnd: .value("Hour", hour + 1),
                        yStart: .value("Day", row(index)),
                        yEnd: .value("Day", row(index) + 1)
                    )
                    .foregroundStyle(by: .value("Used", usage[.init(weekday: weekday, hour: hour)] ?? 0))
                }
            }
        }
        // Fixed domain from 0: with no usage yet every cell stays empty, not full colour.
        .chartForegroundStyleScale(domain: 0...max(usage.values.max() ?? 0, 1), range: Gradient(colors: [
            Color.secondary.opacity(0.08), UsagePalette.accent
        ]))
        .chartXScale(domain: 0...24)
        .chartXAxis { AxisMarks(values: [0, 6, 12, 18, 24]) }
        .chartYScale(domain: 0...7)
        .chartYAxis {
            AxisMarks(position: .leading, values: (0..<7).map { Double($0) + 0.5 }) { value in
                AxisValueLabel {
                    if let position = value.as(Double.self) {
                        Text(names[weekdays[6 - Int(position)] - 1])
                    }
                }
            }
        }
        .chartLegend(.hidden)
        .frame(height: 200)
    }
}
