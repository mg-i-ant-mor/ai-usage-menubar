# Usage History & Statistics — Design

## Goal

Keep a local history of every quota window the app reads and show it in a
separate Statistics window, opened from a new button in the dashboard footer
next to Settings. Nothing changes in the dashboard itself.

## Decisions

- **Where:** a separate, resizable macOS window (not a panel route). One
  instance; the button brings it to front if already open.
- **Retention:** 90 days.
- **v1 content:** usage % over time, peak per reset cycle, times at 100%,
  usage by hour / weekday.
- **Charts:** Swift Charts (system framework, no dependency).
- **Opt-in, off by default:** Settings toggle "Record usage history".
  - Off: nothing is recorded, no file is created, the footer button is hidden.
  - Turning it off asks "Keep" / "Delete history"; Delete removes the file.
  - History starts when the toggle is turned on; the empty state says so.

## Recording

Providers only return the current state, so history starts at install and is
built by sampling.

**When.** In `UsageStore.applyFetchResults`, after a successful snapshot (both
the default account and each `otherAccounts` entry with a snapshot). Failures
record nothing: a gap is better than a fake value.

**What.** One sample per quota window:

```
t (fetchedAt, epoch s) · provider ("claude") · account (id, '' = default login)
kind ("weekly") · used (82.0) · resets_at (epoch s or NULL)
```

Series key = provider + account + quota kind. Billing/spend and resets are out
of v1 (not percentages).

**Deduplication.** Refresh can be every minute; a sample is written only if,
for that series, `u` changed, `r` changed, or ≥ 15 min passed since the last
written sample. A flat line stays cheap but still shows the app was running.

**Storage.** SQLite via the system `SQLite3` module (libsqlite3 ships with
every macOS install; nothing is bundled or installed):
`~/Library/Application Support/AI Usage/usage-history.sqlite`.
- One table `sample`, index on (provider, account, kind, t); schema version in
  `PRAGMA user_version` for future migrations; WAL journal.
- Created lazily on the first sample, so nothing exists while the toggle is off.
- Each refresh writes its samples in one transaction.
- Retention: `DELETE WHERE t < now − 90 d` on launch and once a day; no file
  rewrite. Longer retention later is a constant change.
- Reads for the window are indexed queries by series and period.
- All database work off the main actor; any error is logged and ignored
  (history is best-effort, never breaks refresh).
- Size estimate: ~10 series × 96 samples/day × 90 days ≈ 86k rows ≈ 5 MB
  worst case; in practice far less thanks to dedup.

**Account privacy.** Account ids are already local identifiers; the file stays
in the user's Library and is never sent anywhere.

## Derived statistics (pure functions, tested)

- **Cycle:** consecutive samples of a series with the same `r`; a new cycle
  also starts when `u` drops by ≥ 5 points with `r` unknown.
- **Peak per cycle:** max `u` in the cycle, with the cycle's reset date.
- **Times at 100%:** cycles whose max `u` ≥ 100, with the first time it hit.
- **Usage by hour / weekday:** for consecutive samples in the same cycle,
  `max(0, u₂ − u₁)` is attributed to the hour (local time) of the later sample.
  Gaps longer than 2 h are skipped (app closed: unknown where the usage fell).

## Statistics window

- Toolbar filters: provider/account picker, quota kind picker (only kinds that
  have data), period 24h / 7d / 30d / 90d.
- Sections: line chart of `u` over time (reset as vertical rule marks), peak
  per cycle bar chart, "Times at 100%" count + list, hour × weekday heatmap.
- Empty state: "No history yet. AI Usage records usage while it runs."

## Out of scope (v1)

Export CSV, spend/billing history, forecasting from history, iCloud sync,
settings for retention.
