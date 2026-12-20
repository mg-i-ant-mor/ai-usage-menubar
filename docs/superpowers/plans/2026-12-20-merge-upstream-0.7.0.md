# Merge upstream AI Usage 0.7.0 (issue #58)

Bring upstream 0.6.2 and 0.7.0 (`718a9c3..v0.7.0`, 8 commits) into the fork
without losing the fork's features: multiple Claude accounts, pace zones and
forecast, daily budget, usage history and Statistics, proxy bypass.

Release as fork version **0.7.0.1**, build **1010** (see `docs/releasing.md`).

## What upstream brings

1. **Antigravity CLI fallback (0.6.2)** — `AntigravityCLIClient` reads
   `agy usage --json` when Cloud Code and loopback are unavailable; Settings
   detects `~/.local/bin/agy`. The fork never touched Antigravity.
2. **Expired Claude login note (0.6.2)** — new text for
   `ClaudeProvider.waitingForRenewal`, pointing desktop-app users to run
   `claude` in Terminal.
3. **Reset warnings and renewal notifications (0.7.0)** —
   `UsageNotificationController`, `ResetWarningLeadTime`,
   `QuotaKind.renewalCategory`, red Resets row in `ProviderSectionView`, a
   Notifications section in Settings, three new preferences.

## Steps

### 1. Branch and merge

- Branch `claude/merge-upstream-0.7.0` from `main`.
- `git merge v0.7.0` (a real merge commit, like `338fb86` for 0.6.1).

### 2. Resolve the four conflicts

| File | Resolution |
|---|---|
| `AIUsage.xcodeproj/project.pbxproj` | Keep the fork's version scheme; set `MARKETING_VERSION = 0.7.0.1`, `CURRENT_PROJECT_VERSION = 1010` in the release step, not here (keep `0.6.1.1`/`1009` for now). |
| `appcast.xml` | Keep the fork's file unchanged. |
| `AIUsage/Views/ProviderSectionView.swift` | Keep both `accountName` and `resetWarningInterval` (property and init parameter, both with defaults). |
| `AIUsage/Views/DashboardView.swift` | Pass both `accountName:` and `resetWarningInterval: resetWarningLeadTime.interval`, for the primary account **and** for each `otherAccounts` row. |

Also check that `Info.plist` and `scripts/package_release.sh` still hold the
fork's values after the merge.

### 3. Make notifications aware of multiple Claude accounts

Upstream's notifier sees only `store.states[provider]`, so it would watch the
primary Claude account only, and keys (`WindowKey`, dedupe key, notification
identifier) are per provider, so two accounts would collide.

In `AIUsage/Services/UsageNotificationController.swift`:

- Evaluate every account: expand each `ProviderState` with `state.accounts`
  (the fork's existing helper) and loop over `ProviderAccountState`.
- Add the account id to `WindowKey`, to the expiring-reset dedupe key and to
  the renewal notification identifier. The primary account's id is the
  provider's raw value, so existing single-account keys stay the same.
- Prune and clear baselines by account id, not by provider.
- When there is more than one account, title notifications with
  `"Claude · <account name>"` (the same format as
  `MenuBarProviderReadings.title`).

Tests in `AIUsageTests/UsageNotificationTests.swift`: two Claude accounts
renew independently and give two notifications with distinct identifiers; a
single account keeps upstream's titles and keys.

### 4. Expired Claude login note

Take upstream's text. Check that `ClaudeProvider` (rewritten in the fork for
multiple accounts) still returns `waitingForRenewal` in the same cases, and
that `ProviderTests` lines 31, 61, 167–170 pass. Whether to renew the login
from the CLI stays in issue #57, out of scope here.

### 5. Build and test

- `xcodebuild` build and full test run, including `VisualSnapshotTests`
  (upstream added snapshots for the red Resets row; re-record only the ones
  the merge legitimately changes and look at each diff).
- Run the app: check the red Resets row, the Settings Notifications section,
  two Claude accounts in the panel, Statistics window.

### 6. Docs and PR

- `docs/releases/0.7.0.1.md` summarising 0.6.2 + 0.7.0 and the multi-account
  notifications.
- Add notifications to the fork README feature list if it lists them.
- PR to `main`, body says it closes #58. The release (`0.7.0.1`/`1010`,
  appcast) follows in separate PRs as for 0.6.1.1 (#54, #55).

## Risks

- Snapshot tests may shift on the fork's custom rows (pace tick, daily budget)
  now that the Resets row can turn red.
- Renewal notifications on launch: upstream already waits for a prior reading
  with usage; the per-account baseline must keep that true for secondary
  accounts.
- `notifiedResetExpirations.v1` keys change only for secondary accounts, so
  no migration is needed.
