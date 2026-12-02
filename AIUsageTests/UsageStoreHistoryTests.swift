import XCTest
@testable import AIUsage

@MainActor
final class UsageStoreHistoryTests: XCTestCase {
    // XCTest makes one instance per test, so each test gets its own directory.
    private let directory = FileManager.default.temporaryDirectory
        .appending(path: "UsageStoreHistoryTests-\(UUID().uuidString)")

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private let everything = DateInterval(start: .distantPast, end: .distantFuture)

    private func store(
        _ results: [Result<ProviderSnapshot, ProviderFailure>],
        records: Bool
    ) -> (UsageStore, UsageHistory) {
        let history = UsageHistory(databaseURL: directory.appending(path: "history.sqlite"))
        let store = UsageStore(
            providers: [SequencedProvider(id: .claude, results: results)],
            availabilityChecker: FixedProviderAvailabilityChecker(installed: [.claude]),
            usageHistory: history,
            recordsUsageHistory: records
        )
        return (store, history)
    }

    private func snapshot(weekly: Double, other: Double? = nil) -> ProviderSnapshot {
        var snapshot = ProviderSnapshot(
            provider: .claude,
            planName: "Team",
            windows: [
                QuotaWindow(kind: .session, usedPercent: 15, resetsAt: nil),
                QuotaWindow(kind: .weekly, usedPercent: weekly, resetsAt: nil)
            ],
            fetchedAt: Date(timeIntervalSince1970: 1_800_000_000)
        )
        if let other {
            snapshot.otherAccounts = [ProviderAccount(
                id: "/Users/me/.claude-personale",
                name: "me@example.com",
                snapshot: ProviderSnapshot(
                    provider: .claude,
                    planName: "Pro",
                    windows: [QuotaWindow(kind: .weekly, usedPercent: other, resetsAt: nil)],
                    fetchedAt: Date(timeIntervalSince1970: 1_800_000_000)
                )
            )]
        }
        return snapshot
    }

    func testSuccessfulRefreshRecordsEveryWindow() async {
        let (store, history) = store([.success(snapshot(weekly: 82))], records: true)
        await store.refresh()

        let samples = await history.samples(in: everything)
        XCTAssertEqual(
            Set(samples.map { "\($0.series.account).\($0.series.kind.rawValue)=\($0.usedPercent)" }),
            ["claude.session=15.0", "claude.weekly=82.0"]
        )
    }

    func testOtherAccountsRecordedAsOwnSeries() async {
        let (store, history) = store([.success(snapshot(weekly: 82, other: 43))], records: true)
        await store.refresh()

        let weekly = await history.samples(in: everything).filter { $0.series.kind == .weekly }
        XCTAssertEqual(
            Dictionary(uniqueKeysWithValues: weekly.map { ($0.series.account, $0.usedPercent) }),
            ["claude": 82, "/Users/me/.claude-personale": 43]
        )
    }

    func testFailureRecordsNothing() async {
        let (store, history) = store([.failure(ProviderFailure(.transient, "Offline"))], records: true)
        await store.refresh()

        let samples = await history.samples(in: everything)
        XCTAssertEqual(samples, [])
    }

    func testNothingRecordedWhenHistoryOff() async {
        let (store, _) = store([.success(snapshot(weekly: 82))], records: false)
        await store.refresh()

        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }

    func testDeleteUsageHistoryRemovesSamples() async {
        let (store, history) = store([.success(snapshot(weekly: 82))], records: true)
        await store.refresh()
        await store.deleteUsageHistory()

        let samples = await history.samples(in: everything)
        XCTAssertEqual(samples, [])
    }
}
