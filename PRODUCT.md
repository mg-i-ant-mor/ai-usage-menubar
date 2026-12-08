# Product

<!-- impeccable:product-schema 1 -->

## Platform

adaptive

<!--
Impeccable 4.0.2 has no macOS platform token. `adaptive` is used only to route
future work through native guidance instead of web guidance. AI Usage is a
native macOS-only product; this is not a cross-platform commitment.
-->

## Users

AI Usage is for macOS developers who use Claude Code, Codex, or another
supported coding agent locally and want to check their remaining session or
weekly allowance without opening a CLI, visiting a provider dashboard, or
leaving their current coding workflow.

## Product Purpose

AI Usage keeps the limits that affect an active coding session visible at a
glance from the macOS menu bar. It should make an accurate answer available in
one click, then get out of the user's way. Success means the user can understand
their current allowance and reset timing immediately while the app remains
stable and nearly idle in the background.

## Positioning

AI Usage is a focused native utility, not an analytics dashboard. It reuses the
local sign-ins already created by the supported tools and requests quota data
directly from each provider's first-party endpoint. It
requires no AI Usage account, API key, local server, telemetry, usage-history
database, or background transcript scanning.

## Operating Context

- The app lives in the macOS menu bar without a Dock icon or persistent main
  window.
- At least one supported CLI is normally installed locally. A genuinely absent
  tool is hidden; an installed but signed-out or temporarily unavailable tool
  remains visible with its real status.
- Usage refreshes automatically at a user-selected interval and can be
  refreshed manually.
- Users can choose the provider, primary quota period, and whether percentages
  mean Left or Used. Left is the default.
- Launch at Login is enabled by default and remains user-controllable.
- Signed over-the-air updates are delivered through Sparkle, with a manual
  update action available in the panel.

## Capabilities and Constraints

- Supported providers are Claude Code, Codex, Cursor, Antigravity, GitHub
  Copilot, Devin, Grok, Kiro, Z.ai, Command Code, and Token Harbor. A provider
  is added only when AI Usage can reuse a sign-in or key another local tool
  already holds.
- Claude Code surfaces session, weekly, Sonnet, and Fable quota windows.
- Codex surfaces session, weekly, Spark, and Spark Weekly quota windows.
- Claude Code and Codex also surface banked usage-limit resets and their
  expirations, read-only.
- A quota window with a known start shows when it will fill at its average
  pace since it started, only when that comes before its reset. The pace is
  weighted by how much of the window has passed, so it counts from the first
  minute with no initial wait. The window is at risk, and marked with an
  hourglass in the panel and the menu bar, from 5 weighted points ahead of pace
  (early in a window it takes more than 5 raw points); it clears 5 weighted
  points lower than it set, so it doesn't flicker. In the panel the
  hourglass is orange when ahead and red when far ahead; a full window is red,
  not at risk.
  The projection is computed from the current reading, and the app keeps only
  each window's zone in memory between refreshes while it runs; no usage
  history is stored. When at risk, the tooltip also says when the window will
  be back on pace if usage pauses, and a stale reading keeps that forecast
  after "Not updated". An optional working-hours setting (off by default)
  measures windows longer than a day in working time, so nights and days off
  neither slow the pace nor count as time left.
- A quota window with a known start and reset shows an on-pace mark on its
  bar: the share of the window that has passed, which is where usage would be
  to reach 100% exactly at the reset. The mark takes the bar's color.
  Windows of a day or less use
  calendar time; longer windows use working time when the working-hours
  setting is on. VoiceOver reads it in the tile's Left or Used mode.
- Orange from 60% used and red from 85% fade toward the normal color as
  usage falls below pace (from 100% of pace down to 70%), and are full strength
  when it is at or over pace. At 100% a window is always red. The tooltip icons switch rather than fade.
- When Claude flags a window as high usage, the tile shows an information icon
  and the tooltip a "Claude: high usage" line. It never changes the risk or
  the colors.
- A quota window of a day or longer shows a daily budget: the percent left
  divided by the days until its reset, on its card's reset line and to
  VoiceOver. It is plain arithmetic on the current
  reading, the same in Left and Used mode, with no color, history, alerts, or
  settings. It is hidden within 24 hours of the reset, without a future reset,
  and once the window is used up. When the window is on pace to run out
  first, the card keeps its shorter risk line and only VoiceOver adds the
  budget.
- Automatic menu-bar selection compares the selected primary period across
  available providers. A pinned provider may fall back to its other primary
  period when the selected one is absent, but never to a Spark-specific quota.
- Provider percentages are displayed as reported. Progress-bar drawing is
  bounded to a valid visual range, and calculated remaining percentages are
  bounded to `0...100`.
- Credentials are discovered locally and used only with the corresponding
  first-party provider. Secrets must never be printed, logged, or sent to any
  other service.
- AI Usage creates no usage cache or history of its own. Provider credential
  rotations may be written back to the existing local credential store when
  required to keep the user's CLI session valid.
- One opt-in exception: with Share with other apps on, the latest reading is
  written to `~/Library/Application Support/AI Usage/Shared/usage.json`
  (`0600`, no secrets) for other apps on the Mac, and removed when sharing is
  turned off or the app quits. Its format is a public contract, documented in
  `docs/sharing.md`.
- macOS 26 or newer is required. The app is implemented natively with SwiftUI
  and AppKit and distributed as a universal `arm64`/`x86_64` application.
- Low idle CPU use, small memory footprint, fast startup, stability, and a
  compact non-scrolling primary experience are binding quality requirements.
- OpenUsage is the technical authority for current provider authentication and
  usage contracts. The older KDE widget is only a reference for product
  simplicity, not provider implementation.

## Brand Commitments

- The product name is **AI Usage**.
- The interface must feel native to contemporary macOS and preserve its clean,
  compact Liquid Glass identity in light and dark appearances.
- Claude Code and Codex use recognizable monochrome provider marks in the menu
  bar and panel.
- Product language stays concise, factual, and unobtrusive.
- The project is open source under the MIT License. Provider trademarks identify
  their respective services and do not imply endorsement.

## Evidence on Hand

- Product positioning, installation, behavior, and privacy claims:
  `README.md`
- Current product images, rendered from the real views with made-up data by
  `scripts/render_readme_images.sh`: `docs/images/hero-dark.png`,
  `docs/images/hero-light.png`, and the other README images beside them
- App and provider identity assets:
  `AIUsage/Assets.xcassets/`
- Researched provider behavior and limitations:
  `docs/provider-contracts.md`
- Native implementation:
  `AIUsage/AIUsageApp.swift`, `AIUsage/Views/`, and `AIUsage/Providers/`
- Automated behavior, visual sizing, theme, provider-state, and accessibility
  coverage: `AIUsageTests/`
- Release and OTA process: `docs/releasing.md`, `docs/releases/`, and
  `appcast.xml`

No customer testimonials, usage benchmarks, pricing, enterprise claims, or
third-party endorsements are established. Future product work must not invent
them.

## Product Principles

1. **Glance, understand, return to work.** Every interaction should minimize
   time and attention away from the user's coding task.
2. **Show provider truth.** Prefer current first-party contracts and explicit
   states over inferred usage, fabricated estimates, or stale technical
   assumptions.
3. **Privacy is architectural.** Reuse local sessions, communicate only with the
   relevant provider, and collect nothing.
4. **Native efficiency is part of the product.** Visual polish cannot justify
   sustained idle work, instability, excess complexity, or resource waste.
5. **Absence and failure are different states.** Hide unsupported local tools,
   but explain sign-out, expiry, rate limits, stale data, and transient failures
   honestly.

## Accessibility & Inclusion

Preserve native keyboard and assistive-technology behavior, meaningful
accessibility labels, semantic system colors, readable light and dark
appearances, and Reduce Transparency support. Status and meaning must never
depend on color alone.
