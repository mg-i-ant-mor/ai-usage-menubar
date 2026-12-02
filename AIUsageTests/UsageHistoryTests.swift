import Foundation
import SQLite3
import XCTest
@testable import AIUsage

final class UsageHistoryTests: XCTestCase {
    private var directory: URL!
    private var databaseURL: URL!
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appending(path: "UsageHistoryTests-\(UUID().uuidString)")
        databaseURL = directory.appending(path: "history.sqlite")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private let weekly = UsageSeries(provider: .claude, account: "claude", kind: .weekly)

    private func sample(
        _ minutes: Double,
        _ used: Double,
        series: UsageSeries? = nil,
        reset: Date? = nil
    ) -> UsageSample {
        UsageSample(
            time: start.addingTimeInterval(minutes * 60),
            series: series ?? weekly,
            usedPercent: used,
            resetsAt: reset
        )
    }

    private var everything: DateInterval {
        DateInterval(start: .distantPast, end: .distantFuture)
    }

    func testRoundTripKeepsEveryField() async {
        let history = UsageHistory(databaseURL: databaseURL, now: { [start] in start })
        let reset = start.addingTimeInterval(86_400)
        let other = UsageSeries(provider: .codex, account: "/Users/me/.codex-work", kind: .session)
        await history.record([sample(0, 12.5, reset: reset), sample(0, 40, series: other)])

        let samples = await history.samples(in: everything)
        XCTAssertEqual(Set(samples.map(\.series)), [weekly, other])
        XCTAssertEqual(samples.first { $0.series == weekly }, sample(0, 12.5, reset: reset))
        XCTAssertEqual(samples.first { $0.series == other }?.resetsAt, nil)
    }

    func testDedupWritesOnlyOnChangeOrInterval() async {
        let history = UsageHistory(databaseURL: databaseURL, now: { [start] in start })
        // Refreshed every minute for an hour with flat usage, one change at 20.
        for minute in 0...60 {
            await history.record([sample(Double(minute), minute >= 20 ? 11 : 10)])
        }

        let times = await history.samples(in: everything).map {
            Int($0.time.timeIntervalSince(start) / 60)
        }
        XCTAssertEqual(times, [0, 15, 20, 35, 50])
    }

    func testResetJitterDoesNotDefeatDedup() async {
        let history = UsageHistory(databaseURL: databaseURL, now: { [start] in start })
        let reset = start.addingTimeInterval(3_600)
        await history.record([sample(0, 10, reset: reset)])
        await history.record([sample(1, 10, reset: reset.addingTimeInterval(2))])
        await history.record([sample(2, 10, reset: reset.addingTimeInterval(5 * 3_600))])

        let count = await history.samples(in: everything).count
        XCTAssertEqual(count, 2)
    }

    func testDedupSurvivesRelaunch() async {
        await UsageHistory(databaseURL: databaseURL).record([sample(0, 10)])
        let relaunched = UsageHistory(databaseURL: databaseURL, now: { [start] in start })
        await relaunched.record([sample(1, 10)])

        let count = await relaunched.samples(in: everything).count
        XCTAssertEqual(count, 1)
    }

    func testPrunesSamplesOlderThanRetention() async {
        let later = start.addingTimeInterval(UsageHistory.retention + 3_600)
        await UsageHistory(databaseURL: databaseURL, now: { [start] in start })
            .record([sample(0, 10)])
        let history = UsageHistory(databaseURL: databaseURL, now: { later })
        await history.record([sample(UsageHistory.retention / 60 + 60, 20)])

        let used = await history.samples(in: everything).map(\.usedPercent)
        XCTAssertEqual(used, [20])
    }

    func testNoDatabaseUntilFirstRecord() async {
        let history = UsageHistory(databaseURL: databaseURL)
        let samples = await history.samples(in: everything)
        await history.prune()
        await history.record([])

        XCTAssertEqual(samples, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: databaseURL.path))
    }

    func testDeleteAllRemovesFiles() async {
        let history = UsageHistory(databaseURL: databaseURL)
        await history.record([sample(0, 10)])
        XCTAssertTrue(FileManager.default.fileExists(atPath: databaseURL.path))

        await history.deleteAll()

        let remaining = try? FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertEqual(remaining, [])
        let samples = await history.samples(in: everything)
        XCTAssertEqual(samples, [])
    }

    func testCorruptDatabaseDoesNotBreakRecording() async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(repeating: 0x42, count: 4_096).write(to: databaseURL)
        let history = UsageHistory(databaseURL: databaseURL)

        await history.record([sample(0, 10)])
        let samples = await history.samples(in: everything)

        XCTAssertEqual(samples, [])
    }

    func testUnknownRowValuesAreSkipped() async throws {
        let history = UsageHistory(databaseURL: databaseURL)
        await history.record([sample(0, 10)])
        try insertRaw(provider: "futureProvider", kind: "weekly")
        try insertRaw(provider: "claude", kind: "futureKind")

        let samples = await history.samples(in: everything)
        XCTAssertEqual(samples, [sample(0, 10)])
    }

    private func insertRaw(provider: String, kind: String) throws {
        var database: OpaquePointer?
        XCTAssertEqual(sqlite3_open(databaseURL.path, &database), SQLITE_OK)
        defer { sqlite3_close(database) }
        let sql = "INSERT INTO sample VALUES (\(start.timeIntervalSince1970 + 60), '\(provider)', 'x', '\(kind)', 5, NULL)"
        XCTAssertEqual(sqlite3_exec(database, sql, nil, nil, nil), SQLITE_OK)
    }
}
