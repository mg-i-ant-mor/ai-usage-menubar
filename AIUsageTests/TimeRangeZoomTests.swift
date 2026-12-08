import XCTest
@testable import AIUsage

final class TimeRangeZoomTests: XCTestCase {
    func testZoomKeepsTheAnchorInPlace() {
        let zoomed = (0.0...1.0).zoomed(by: 0.5, around: 0.5)
        XCTAssertEqual(zoomed.lowerBound, 0.25, accuracy: 1e-9)
        XCTAssertEqual(zoomed.upperBound, 0.75, accuracy: 1e-9)
    }

    func testZoomStaysWithinBoundsAndMinimumSpan() {
        let outAtEdge = (0.8...1.0).zoomed(by: 3, around: 1)
        XCTAssertEqual(outAtEdge.upperBound, 1, accuracy: 1e-9)
        XCTAssertEqual(outAtEdge.lowerBound, 0.4, accuracy: 1e-9)
        XCTAssertEqual((0.0...1.0).zoomed(by: 10, around: 0.3), 0...1)
        let tiny = (0.5...0.52).zoomed(by: 0.1, around: 0.51)
        XCTAssertEqual(tiny.upperBound - tiny.lowerBound, 0.02, accuracy: 1e-9)
    }

    func testPanStopsAtTheEdges() {
        XCTAssertEqual((0.2...0.4).panned(by: -0.5), 0...0.2)
        let right = (0.2...0.4).panned(by: 0.9)
        XCTAssertEqual(right.lowerBound, 0.8, accuracy: 1e-9)
        XCTAssertEqual(right.upperBound, 1, accuracy: 1e-9)
    }
}

final class StatisticsCutTests: XCTestCase {
    private let series = UsageSeries(provider: .claude, account: "claude", kind: .weekly)

    private func sample(_ hours: Double, _ used: Double) -> UsageSample {
        UsageSample(
            time: Date(timeIntervalSince1970: hours * 3_600),
            series: series,
            usedPercent: used,
            resetsAt: nil
        )
    }

    private func interval(_ start: Double, _ end: Double) -> DateInterval {
        DateInterval(
            start: Date(timeIntervalSince1970: start * 3_600),
            end: Date(timeIntervalSince1970: end * 3_600)
        )
    }

    func testCutStartsFromTheLastReadingBeforeTheEdge() {
        let cut = StatisticsView.cut([sample(0, 10), sample(1, 20), sample(5, 40)], to: interval(2, 6))
        XCTAssertEqual(cut, [sample(2, 20), sample(5, 40)])
    }

    func testCutInsideAGapKeepsTheLastValue() {
        let cut = StatisticsView.cut([sample(0, 10), sample(10, 40)], to: interval(3, 4))
        XCTAssertEqual(cut, [sample(3, 10)])
    }

    func testCutBeforeAnyReadingIsEmpty() {
        XCTAssertEqual(StatisticsView.cut([sample(5, 10)], to: interval(0, 2)), [])
    }

    func testStepPointsKeepChangesAndTheLastReading() {
        let points = StatisticsView.stepPoints([
            sample(0, 10), sample(1, 10), sample(2, 10), sample(3, 30), sample(4, 30), sample(5, 30)
        ])
        XCTAssertEqual(points, [sample(0, 10), sample(3, 30), sample(5, 30)])
        XCTAssertEqual(StatisticsView.stepPoints([sample(0, 10)]), [sample(0, 10)])
        XCTAssertEqual(StatisticsView.stepPoints([]), [])
    }
}
