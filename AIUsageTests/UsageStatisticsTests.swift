import Foundation
import XCTest
@testable import AIUsage

final class UsageStatisticsTests: XCTestCase {
    private let series = UsageSeries(provider: .claude, account: "claude", kind: .weekly)
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()
    /// Monday 2027-01-04 00:00 UTC.
    private let monday = Date(timeIntervalSince1970: 1_799_020_800)

    private func sample(_ hours: Double, _ used: Double, reset: Double? = nil) -> UsageSample {
        UsageSample(
            time: monday.addingTimeInterval(hours * 3_600),
            series: series,
            usedPercent: used,
            resetsAt: reset.map { monday.addingTimeInterval($0 * 3_600) }
        )
    }

    func testCyclesSplitOnResetChange() {
        let cycles = UsageStatistics.cycles([
            sample(0, 10, reset: 5), sample(1, 40, reset: 5), sample(4, 70, reset: 5),
            sample(6, 5, reset: 10), sample(7, 20, reset: 10)
        ])

        XCTAssertEqual(cycles.map(\.peak), [70, 20])
        XCTAssertEqual(cycles.map(\.resetsAt), [5, 10].map { monday.addingTimeInterval($0 * 3_600) })
    }

    func testResetJitterStaysInOneCycle() {
        let cycles = UsageStatistics.cycles([
            sample(0, 10, reset: 5), sample(1, 20, reset: 5.001)
        ])

        XCTAssertEqual(cycles.count, 1)
    }

    func testDropStartsCycleWithoutResetDate() {
        let cycles = UsageStatistics.cycles([
            sample(0, 50), sample(1, 60), sample(2, 58), sample(3, 2), sample(4, 9)
        ])

        XCTAssertEqual(cycles.map(\.peak), [60, 9])
    }

    func testTimesFullReportsFirstHit() {
        let full = UsageStatistics.timesFull([
            sample(0, 90, reset: 5), sample(1, 100, reset: 5), sample(2, 100, reset: 5),
            sample(6, 30, reset: 10)
        ])

        XCTAssertEqual(full.map(\.fullAt), [monday.addingTimeInterval(3_600)])
    }

    func testHourlyUsageAttributesIncreasesToLaterSample() {
        let usage = UsageStatistics.hourlyUsage(
            [sample(9, 10), sample(9.5, 14), sample(10.25, 20), sample(10.5, 20)],
            calendar: calendar
        )

        XCTAssertEqual(usage, [
            .init(weekday: 2, hour: 9): 4,
            .init(weekday: 2, hour: 10): 6
        ])
    }

    func testHourlyUsageSkipsLongGaps() {
        let usage = UsageStatistics.hourlyUsage(
            [sample(18, 10), sample(26, 30), sample(26.5, 35)],
            calendar: calendar
        )

        XCTAssertEqual(usage, [.init(weekday: 3, hour: 2): 5])
    }

    func testHourlyUsageSkipsResets() {
        let usage = UsageStatistics.hourlyUsage(
            [sample(1, 90, reset: 2), sample(2.5, 3, reset: 7), sample(3, 8, reset: 7)],
            calendar: calendar
        )

        XCTAssertEqual(usage, [.init(weekday: 2, hour: 3): 5])
    }
}
