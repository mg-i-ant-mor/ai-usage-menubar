# Usage History & Statistics Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans. Steps use checkbox (`- [ ]`) syntax.

**Goal:** Record quota samples locally (90 days) and show them in a separate Statistics window opened from the dashboard footer.

**Spec:** `docs/superpowers/specs/2026-12-02-usage-history-design.md`.

**Tech Stack:** Swift, SwiftUI + Swift Charts, AppKit (`NSWindow` + `NSHostingController`), XCTest. No new dependencies. Synchronized folders: new files under `AIUsage/` and `AIUsageTests/` need no project edits.

## Global Constraints

- Constants as `static let` on `UsageHistory`: `retention = 90 days`, `minInterval = 15 min`, `maxGap = 2 h`, `cycleDropThreshold = 5`.
- History is best-effort: no history error may fail or delay a refresh.
- Database: `~/Library/Application Support/AI Usage/usage-history.sqlite`, system `SQLite3` module (libsqlite3 ships with macOS, nothing bundled); tests use a temp directory injected via init. Follow the existing `sqlite3` usage in `AIUsage/Infrastructure/SystemAccess.swift` (open, prepare, bind, finalize, close).
- Test command: `xcodebuild test -project AIUsage.xcodeproj -scheme AIUsage -destination 'platform=macOS'`; one class with `-only-testing:AIUsageTests/<Class>`.
- Branch from fork `develop`; PR to `develop` on `mg-i-ant-mor/ai-usage-menubar`. No Claude attribution in commits, PR or issues.

## Review Focus

- **Refresh every minute with flat usage.** Expect one sample per 15 min per series. Pinned by `testDedupWritesOnlyOnChangeOrInterval`.
- **Corrupt or unreadable database.** Expect recording to stop silently (logged), refresh unaffected, Statistics shows the empty state. Pinned by `testCorruptDatabaseDoesNotBreakRecording`.
- **Unknown provider/kind string in a row (newer app version).** Expect the row skipped. Pinned by `testUnknownRowValuesAreSkipped`.
- **App closed overnight.** Expect no hourly usage attributed to the gap. Pinned by `testHourlyUsageSkipsLongGaps`.
- **Toggle off (default).** Expect no file created and no footer button. Pinned by `testNothingRecordedWhenHistoryOff`.
- **Second account.** Expect its own series, not merged with the default login. Pinned by `testOtherAccountsRecordedAsOwnSeries`.

---

### Task 1: `UsageSample` + `UsageHistory` storage

**Files:** create `AIUsage/Store/UsageHistory.swift`, `AIUsageTests/UsageHistoryTests.swift`.

- [ ] `struct UsageSample: Equatable, Sendable` (`time: Date`, `provider: ProviderID`, `account: String?`, `kind: QuotaKind`, `usedPercent: Double`, `resetsAt: Date?`) and `seriesKey`.
- [ ] Schema, created on first open (`PRAGMA user_version = 1`, WAL):
  `CREATE TABLE sample (t REAL NOT NULL, provider TEXT NOT NULL, account TEXT NOT NULL DEFAULT '', kind TEXT NOT NULL, used REAL NOT NULL, resets_at REAL)` + `CREATE INDEX sample_series_t ON sample(provider, account, kind, t)`.
- [ ] `actor UsageHistory` (`init(databaseURL:now:)`), database opened lazily on first `record` (so nothing is created while the toggle is off):
  - `record(_ samples: [UsageSample])`: one transaction; dedup against the last row per series (cached in memory after the first query).
  - `samples(in: DateInterval) -> [UsageSample]`: indexed query, rows with unknown provider/kind skipped.
  - `prune()`: `DELETE FROM sample WHERE t < ?` (now − retention), on launch and once a day.
  - `deleteAll()`: close and remove the database files (`.sqlite`, `-wal`, `-shm`).
- [ ] Tests: round-trip, dedup, pruning, unknown values skipped, missing database = empty, no file created before the first `record`, corrupt file handled.

### Task 2: Opt-in preference

**Files:** modify `AIUsage/Store/AppPreferences.swift`, `AIUsage/Views/SettingsView.swift`; tests in `AppPreferencesTests`.

- [ ] `recordsUsageHistory: Bool`, default `false`, persisted like the other preferences.
- [ ] Settings toggle "Record usage history" with a one-line footnote ("Stored only on this Mac, 90 days").
- [ ] Turning it off shows a confirmation: "Keep" / "Delete history" (Delete calls `UsageHistory.deleteAll()`).
- [ ] Tests: default off, persists.

### Task 3: Record from `UsageStore`

**Files:** modify `AIUsage/Store/UsageStore.swift`, `AIUsage/AppServices.swift`; tests in `UsageStoreTests`.

- [ ] Inject optional `UsageHistory` into `UsageStore` (nil in existing tests); record only while `recordsUsageHistory` is on (no file created while off).
- [ ] In `applyFetchResults`, on `.success`, map `snapshot.windows` (account `nil`) and each `otherAccounts` snapshot (account `id`) to samples; `Task { await history.record(...) }`.
- [ ] `AppServices` creates the history with the Application Support URL (not when running tests).
- [ ] Tests: success records, failure records nothing, other accounts are separate series.

### Task 4: Derived statistics

**Files:** create `AIUsage/Store/UsageStatistics.swift`, `AIUsageTests/UsageStatisticsTests.swift`.

- [ ] Pure functions over one series: `cycles`, `peaks`, `timesFull`, `hourlyUsage(calendar:) -> [weekday: [hour: Double]]` per spec rules.
- [ ] Tests for each rule, including reset with unknown `r` and the 2 h gap.

### Task 5: Statistics window

**Files:** create `AIUsage/Views/StatisticsView.swift`, `AIUsage/MenuBar/StatisticsWindowController.swift`.

- [ ] `StatisticsView`: filters (series picker, period 24h/7d/30d/90d), Swift Charts line chart with reset rule marks, peak bar chart, times-at-100% list, hour × weekday heatmap, empty state.
- [ ] Controller keeps one `NSWindow` (titled, closable, resizable, min 640×480), `show()` activates app and orders front; reloads samples on show.

### Task 6: Footer button

**Files:** modify `AIUsage/Views/DashboardView.swift`, `AIUsage/MenuBar/MenuBarController.swift`.

- [ ] Shown only when `recordsUsageHistory` is on. `openStatistics` closure next to `openSettings`; button with `chart.xyaxis.line`, help/accessibility label "Statistics", in the same glass capsule.
- [ ] `MenuBarController` closes the popover and calls the window controller.
- [ ] Update `VisualSnapshotTests` baseline for the footer if it changes.

### Task 7: Verify

- [ ] Full test suite green; run the app, refresh a few times, open Statistics, check file contents and charts.
