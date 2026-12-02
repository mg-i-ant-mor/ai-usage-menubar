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

    /// Every plan with history, in provider order, the default login first.
    private var accounts: [UsageAccount] {
        Set(model.samples.map(\.series.usageAccount)).sorted { Self.sortKey($0) < Self.sortKey($1) }
    }

    private static func sortKey(_ account: UsageAccount) -> String {
        let provider = ProviderID.allCases.firstIndex(of: account.provider) ?? 0
        let isOther = account.account == account.provider.rawValue ? 0 : 1
        return "\(provider)|\(isOther)|\(account.account)"
    }

    private var selectedAccounts: [UsageAccount] {
        accounts.filter { !hiddenAccounts.contains($0) }
    }

    /// Samples of the selected plans within the period.
    private var periodSamples: [UsageSample] {
        let start = Date().addingTimeInterval(-period.duration)
        let selected = Set(selectedAccounts)
        return model.samples.filter { $0.time >= start && selected.contains($0.series.usageAccount) }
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
        let samples = periodSamples
        let bySeries = Dictionary(grouping: samples, by: \.series)
        let kinds = Self.sortedKinds(Set(bySeries.keys.map(\.kind)))

        return ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                filters
                if kinds.isEmpty {
                    Text(selectedAccounts.isEmpty ? "Select at least one plan." : "No readings in this period.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(kinds, id: \.self) { kind in
                        kindSection(kind, series: bySeries.filter { $0.key.kind == kind })
                    }
                    fullSection(bySeries)
                    heatmapSection(bySeries, kinds: kinds)
                }
            }
            .padding(20)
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

    private func kindSection(_ kind: QuotaKind, series: [UsageSeries: [UsageSample]]) -> some View {
        let plans = series.keys.map(\.usageAccount).sorted { Self.sortKey($0) < Self.sortKey($1) }

        return section(kind.title) {
            Chart {
                ForEach(plans, id: \.self) { account in
                    let samples = series[UsageSeries(provider: account.provider, account: account.account, kind: kind)] ?? []
                    ForEach(samples, id: \.time) { sample in
                        LineMark(
                            x: .value("Time", sample.time),
                            y: .value("Used", sample.usedPercent),
                            series: .value("Plan", title(for: account))
                        )
                        .interpolationMethod(.stepEnd)
                        .foregroundStyle(color(for: account))
                    }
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
