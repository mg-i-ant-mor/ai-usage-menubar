import Charts
import SwiftUI

@MainActor
@Observable
final class StatisticsModel {
    private(set) var samples: [UsageSample] = []
    /// Every plan with history, in provider order, the default login first.
    /// Kept here so a redraw does not rescan every sample.
    private(set) var accounts: [UsageAccount] = []
    private(set) var hasLoaded = false
    @ObservationIgnored private let history: UsageHistory

    init(history: UsageHistory) {
        self.history = history
    }

    func reload(now: Date = Date()) async {
        samples = await history.samples(
            in: DateInterval(start: now.addingTimeInterval(-UsageHistory.retention), end: now)
        )
        accounts = Set(samples.map(\.series.usageAccount)).sorted { Self.sortKey($0) < Self.sortKey($1) }
        hasLoaded = true
    }

    static func sortKey(_ account: UsageAccount) -> String {
        let provider = ProviderID.allCases.firstIndex(of: account.provider) ?? 0
        let isOther = account.account == account.provider.rawValue ? 0 : 1
        return "\(provider)|\(isOther)|\(account.account)"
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

/// One account of one provider: a "plan" in the Statistics window.
struct UsageAccount: Hashable {
    let provider: ProviderID
    let account: String
}

extension UsageSeries {
    var usageAccount: UsageAccount { UsageAccount(provider: provider, account: account) }
}

struct StatisticsView: View {
    let model: StatisticsModel
    let store: UsageStore
    var calendar: Calendar = .current

    /// Plans the user turned off; new plans show by default.
    @State private var hiddenAccounts: Set<UsageAccount> = []
    @State private var period: StatisticsPeriod = .week
    @State private var heatmapKind: QuotaKind?
    /// The zoomed part of the period, as fractions of it.
    @State private var visibleRange: ClosedRange<Double> = 0...1

    private static let palette: [Color] = [
        .blue, .orange, .green, .purple, .pink, .teal, .yellow, .red, .indigo, .mint
    ]
    /// Quotas listed first; the rest follow by title.
    private static let kindOrder: [QuotaKind] = [.session, .weekly, .daily, .sonnet, .fable]

    var body: some View {
        Group {
            if !model.hasLoaded {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.samples.isEmpty {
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

    private var accounts: [UsageAccount] { model.accounts }

    private var selectedAccounts: [UsageAccount] {
        accounts.filter { !hiddenAccounts.contains($0) }
    }

    /// The zoomed part of the period that every chart shows.
    private func visibleInterval(now: Date) -> DateInterval {
        let start = now.addingTimeInterval(-period.duration)
        return DateInterval(
            start: start.addingTimeInterval(visibleRange.lowerBound * period.duration),
            end: start.addingTimeInterval(visibleRange.upperBound * period.duration)
        )
    }

    /// Samples of the selected plans in the whole period, by series. Each
    /// series is cut to `visible`, starting from the last reading before it so
    /// its line reaches the left edge even across a gap.
    private func seriesSamples(now: Date, visible: DateInterval) -> [UsageSeries: [UsageSample]] {
        let periodStart = now.addingTimeInterval(-period.duration)
        let selected = Set(selectedAccounts)
        let inPeriod = model.samples.filter {
            $0.time >= periodStart && selected.contains($0.series.usageAccount)
        }
        return Dictionary(grouping: inPeriod, by: \.series).mapValues { samples in
            Self.cut(samples, to: visible)
        }
    }

    nonisolated static func cut(_ samples: [UsageSample], to interval: DateInterval) -> [UsageSample] {
        var result = samples.filter { interval.contains($0.time) }
        if let before = samples.last(where: { $0.time < interval.start }) {
            result.insert(
                UsageSample(
                    time: interval.start,
                    series: before.series,
                    usedPercent: before.usedPercent,
                    resetsAt: before.resetsAt
                ),
                at: 0
            )
        }
        return result
    }

    /// The samples a step line needs: each change and the last reading.
    /// Repeated readings in between draw nothing new.
    nonisolated static func stepPoints(_ samples: [UsageSample]) -> [UsageSample] {
        samples.indices.filter { index in
            index == 0 || index == samples.count - 1
                || samples[index].usedPercent != samples[index - 1].usedPercent
        }
        .map { samples[$0] }
    }

    private static func sortedKinds(_ kinds: Set<QuotaKind>) -> [QuotaKind] {
        kinds.sorted {
            let lhs = kindOrder.firstIndex(of: $0) ?? kindOrder.count
            let rhs = kindOrder.firstIndex(of: $1) ?? kindOrder.count
            return lhs != rhs ? lhs < rhs : $0.title < $1.title
        }
    }

    private func title(for account: UsageAccount) -> String {
        let accountState = store.states[account.provider]?.accounts.first { $0.id == account.account }
        let isDefault = account.account == account.provider.rawValue
        let name = accountState?.name
            ?? (isDefault ? nil : URL(fileURLWithPath: account.account).lastPathComponent)
        return [account.provider.displayName, name].compactMap(\.self).joined(separator: " · ")
    }

    private func color(for account: UsageAccount) -> Color {
        Self.palette[(accounts.firstIndex(of: account) ?? 0) % Self.palette.count]
    }

    // MARK: - Layout

    private var content: some View {
        let now = Date()
        let interval = visibleInterval(now: now)
        // Sections come from the whole period, so zooming into a gap keeps them.
        let bySeries = seriesSamples(now: now, visible: interval)
        let kinds = Self.sortedKinds(Set(bySeries.keys.map(\.kind)))

        return ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                filters
                zoomBar(interval)
                if kinds.isEmpty {
                    Text(selectedAccounts.isEmpty ? "Select at least one plan." : "No readings in this period.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(kinds, id: \.self) { kind in
                        kindSection(kind, series: bySeries.filter { $0.key.kind == kind }, interval: interval)
                    }
                    fullSection(bySeries)
                    heatmapSection(bySeries, kinds: kinds)
                }
            }
            .padding(20)
        }
        .onChange(of: period) { visibleRange = 0...1 }
    }

    private func zoomBar(_ interval: DateInterval) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Button {
                    visibleRange = 0...1
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                }
                .buttonStyle(.borderless)
                .disabled(visibleRange == 0...1)
                .help("Show the whole period")
                .accessibilityLabel("Reset zoom")

                TimeRangeSlider(range: $visibleRange)
                    // Wheel zooms around the pointer, horizontal scroll pans.
                    .background(ScrollWheelReader { event, x, width in
                        if abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) {
                            visibleRange = visibleRange.zoomed(by: event.zoomFactor, around: x / width)
                        } else {
                            visibleRange = visibleRange.panned(by: event.panPoints / width)
                        }
                        return true
                    })
            }
            Text("\(interval.start, format: .dateTime.day().month().hour().minute()) – \(interval.end, format: .dateTime.day().month().hour().minute())")
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .padding(.leading, 28)
        }
    }

    private var filters: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Plans")
                    .font(.headline)
                Spacer()
                Picker("Period", selection: $period) {
                    ForEach(StatisticsPeriod.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 220)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(accounts, id: \.self) { account in
                        Toggle(isOn: Binding(
                            get: { !hiddenAccounts.contains(account) },
                            set: { isOn in
                                if isOn { hiddenAccounts.remove(account) } else { hiddenAccounts.insert(account) }
                            }
                        )) {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(color(for: account))
                                    .frame(width: 8, height: 8)
                                Text(title(for: account))
                            }
                        }
                        .toggleStyle(.button)
                    }
                }
            }
        }
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.headline)
            content()
        }
    }

    // MARK: - One quota kind

    private func kindSection(
        _ kind: QuotaKind,
        series: [UsageSeries: [UsageSample]],
        interval: DateInterval
    ) -> some View {
        let plans = series.keys.map(\.usageAccount).sorted {
            StatisticsModel.sortKey($0) < StatisticsModel.sortKey($1)
        }

        return section(kind.title) {
            Chart {
                ForEach(plans, id: \.self) { account in
                    let samples = series[UsageSeries(provider: account.provider, account: account.account, kind: kind)] ?? []
                    let title = title(for: account)
                    let color = color(for: account)
                    ForEach(Self.stepPoints(samples), id: \.time) { sample in
                        LineMark(
                            x: .value("Time", sample.time),
                            y: .value("Used", sample.usedPercent),
                            series: .value("Plan", title)
                        )
                        .interpolationMethod(.stepEnd)
                        .foregroundStyle(color)
                    }
                }
            }
            .chartXScale(domain: interval.start...interval.end)
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    Color.clear.background(ScrollWheelReader { event, x, _ in
                        chartScroll(event, x: x, proxy: proxy, geometry: geometry)
                    })
                }
            }
            .chartYScale(domain: 0...100)
            .chartYAxis {
                AxisMarks(values: [0, 25, 50, 75, 100]) { value in
                    AxisGridLine()
                    AxisValueLabel { Text("\(value.as(Int.self) ?? 0)%") }
                }
            }
            .frame(height: 180)

            summaryGrid(plans: plans, kind: kind, series: series)
        }
    }

    /// Horizontal scroll pans; ⌘ + wheel zooms around the pointer. A plain
    /// wheel is left to scroll the page.
    private func chartScroll(
        _ event: NSEvent,
        x: CGFloat,
        proxy: ChartProxy,
        geometry: GeometryProxy
    ) -> Bool {
        guard let plotFrame = proxy.plotFrame else { return false }
        let plot = geometry[plotFrame]
        let span = visibleRange.upperBound - visibleRange.lowerBound
        if abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) {
            visibleRange = visibleRange.panned(by: event.panPoints / plot.width * span)
            return true
        }
        guard event.modifierFlags.contains(.command) else { return false }
        let anchor = visibleRange.lowerBound + span * min(max((x - plot.minX) / plot.width, 0), 1)
        visibleRange = visibleRange.zoomed(by: event.zoomFactor, around: anchor)
        return true
    }

    private func summaryGrid(
        plans: [UsageAccount],
        kind: QuotaKind,
        series: [UsageSeries: [UsageSample]]
    ) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 4) {
            GridRow {
                Text("Plan")
                Text("Peak").gridColumnAlignment(.trailing)
                Text("Avg peak / cycle").gridColumnAlignment(.trailing)
                Text("Times at 100%").gridColumnAlignment(.trailing)
                Text("Cycles").gridColumnAlignment(.trailing)
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            ForEach(plans, id: \.self) { account in
                let samples = series[UsageSeries(provider: account.provider, account: account.account, kind: kind)] ?? []
                let cycles = UsageStatistics.cycles(samples)
                let peaks = cycles.map(\.peak)
                GridRow {
                    HStack(spacing: 5) {
                        Circle().fill(color(for: account)).frame(width: 8, height: 8)
                        Text(title(for: account))
                    }
                    Text(Self.percent(peaks.max()))
                    Text(Self.percent(peaks.isEmpty ? nil : peaks.reduce(0, +) / Double(peaks.count)))
                    Text("\(cycles.filter { $0.fullAt != nil }.count)")
                    Text("\(cycles.count)")
                }
                .monospacedDigit()
            }
        }
    }

    private static func percent(_ value: Double?) -> String {
        value.map { "\(Int($0.rounded()))%" } ?? "–"
    }

    // MARK: - Across kinds

    private func fullSection(_ bySeries: [UsageSeries: [UsageSample]]) -> some View {
        let hits = bySeries.flatMap { series, samples in
            UsageStatistics.timesFull(samples).compactMap { cycle in
                cycle.fullAt.map { (series: series, at: $0) }
            }
        }
        .sorted { $0.at > $1.at }

        return section("Times at 100%") {
            if hits.isEmpty {
                Text("Never full in this period.")
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    // Plans read in one refresh share a time, so it is not unique.
                    ForEach(Array(hits.enumerated()), id: \.offset) { _, hit in
                        HStack(spacing: 5) {
                            Circle().fill(color(for: hit.series.usageAccount)).frame(width: 8, height: 8)
                            Text("\(title(for: hit.series.usageAccount)) · \(hit.series.kind.title)")
                            Text(hit.at, format: .dateTime.weekday(.abbreviated).day().month().hour().minute())
                                .foregroundStyle(.secondary)
                        }
                        .monospacedDigit()
                    }
                }
            }
        }
    }

    private func heatmapSection(_ bySeries: [UsageSeries: [UsageSample]], kinds: [QuotaKind]) -> some View {
        let kind = heatmapKind.flatMap { kinds.contains($0) ? $0 : nil } ?? kinds[0]
        // Summed over the selected plans; one quota at a time, since 5h and
        // weekly percentages do not add up.
        var usage: [UsageStatistics.HourCell: Double] = [:]
        for (series, samples) in bySeries where series.kind == kind {
            usage.merge(UsageStatistics.hourlyUsage(samples, calendar: calendar), uniquingKeysWith: +)
        }

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Usage by hour")
                    .font(.headline)
                Spacer()
                Picker("Quota", selection: Binding(get: { kind }, set: { heatmapKind = $0 })) {
                    ForEach(kinds, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .frame(width: 180)
            }
            heatmap(usage)
        }
    }

    private func heatmap(_ usage: [UsageStatistics.HourCell: Double]) -> some View {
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
