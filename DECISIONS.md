# Ballast decisions

Older pre-split decisions (2026-12-09 through 2026-12-15, through combined-app commit `dc15b1b`) are archived verbatim in [DECISIONS-ARCHIVE.md](DECISIONS-ARCHIVE.md).

## 2026-12-25 · Default-on Mac login item

- [LoginItem](apps/ballast-mac/Sources/LoginItem.swift) registers `SMAppService.mainApp` automatically once paired for copies installed in `/Applications` or `~/Applications`, while honoring explicit opt-out in Settings and surfacing off, `requiresApproval`, or non-Applications states across the menu bar popover, onboarding, Settings, and Connectors. Because [RippleIPC](tools/ballast-mcp/Sources/BallastMCPCore/RippleIPC.swift) intentionally fails closed with an empty tool list when the menu-bar app is closed, leaving login launch buried as an opt-in toggle silently broke scheduled agents after a Mac reboot. *Rejected:* leaving launch-at-login opt-in only, relaxing `RippleIPC` fail-closed behavior, or auto-registering ephemeral DerivedData/Downloads builds into Background Task Management.

## 2026-12-16 · Seven MCP tools

- [Discovery and execution](tools/ballast-mcp/Sources/BallastMCPCore/ToolAccess.swift) share the phone’s current grant and scoped schemas. Keep recorded workouts, status and sync distinct. Consolidate [Health queries](tools/ballast-mcp/Sources/BallastMCPCore/HealthRead.swift) and [calendar reads](tools/ballast-mcp/Sources/BallastMCPCore/TrainingTools.swift) by view. Named tools per report duplicated choices and an unrestricted query language would weaken permission checks. Agents interpret the measured values and baselines.
- Use one preview and apply flow for single sessions, cancellations and programs. The menu holds [short-lived drafts](tools/ballast-mcp/Sources/BallastMCPCore/TrainingDrafts.swift) across worker calls so agents never retype a validated prescription. Saving drafts in each worker would lose them on reconnect. The iPhone still decides changes, and retries use the durable change ID.

## 2026-12-16 · Mac setup

- [First launch](apps/ballast-mac/Sources/PairingSetup.swift) checks Ballast’s iCloud Drive folder and browses its Bonjour service before showing a code. macOS asks for access on use. An installer cannot grant it. Only a previously confirmed peer skips setup.
- [Observe folder replacements](apps/ballast-mac/Sources/BridgePresenter.swift) alongside coordinated file changes. Polling wastes idle work and a file callback alone can miss an iCloud replacement. [Cancel](packages/BulkheadHealth/Sources/BulkheadHealth/RippleLink.swift) targets the displayed pending invitation, keeping unpairing a separate explicit action.

## 2026-12-15 · Ripple

- The [menu-bar app](apps/ballast-mac/Sources/MacBridge.swift) owns pairing, the Health cache and access for every [MCP transport](tools/ballast-mcp/Sources/BallastMCPCore/RippleIPC.swift). Standalone workers with independent stores would keep serving after Pause or Quit. Bundle the worker and link the skill so updates replace both together.
- Use [direct transfer](packages/BulkheadHealth/Sources/BulkheadHealth/RippleLinkTransport.swift) and a seven-day encrypted Mac snapshot. An iCloud Health mirror would persist sensitive data away from both devices. Live-only reads would fail whenever the phone was locked or asleep. Keep iCloud for keys, permissions, requests and the calendar.
- Offer [After a run](apps/ballast-mac/Sources/AfterRun.swift) through a selected local CLI. A user-managed HTTPS receiver adds unnecessary setup for a personal recap. Keep it under Advanced for custom workflows. Require separate opt-in because automatic model calls may incur cost and disclose workout data.

## 2026-12-15 · Open water

- [Ballast’s home](apps/ballast/Sources/Views/BridgeView.swift) gives the last Health read and the next [Watch action](apps/ballast/Sources/Views/WatchCard.swift) the screen. Settings keeps the full schedule, Activity keeps undo, and the MCP status opens agent access. Keeping a permanent list of all connections would crowd the action that needs attention.
- The [water](apps/ballast/Sources/Views/OpenWater.swift) moves briefly after a successful sync. A gauge or continuous animation would suggest measured progress or a live agent connection. The workout strip uses the actual WorkoutKit steps, with text alone when the plan or space cannot support it.

## 2026-12-15 · Restore Tare’s standalone interface

- The [Scale dial](apps/tare/Sources/UI/ScaleDashboard.swift), [Trends](apps/tare/Sources/UI/MetricTrendsSheet.swift) and [History](apps/tare/Sources/UI/ScaleHistorySheet.swift) follow standalone Tare 0.6.3 from `ad4c13b`. Reusing Ballast’s Weight cards had lost the dial and the one-tap trend strip. Keep Tare’s original accent colors local so restoring them leaves Gram and Ballast unchanged.
- Preserve the split’s [handoff](apps/tare/Sources/TareMigration.swift) and archive loading, plus the selected range’s smoothing and weight precision. Hide the strip until there is a goal, change, pace or sparkline to show.

## 2026-12-15 · Three apps with separate responsibilities

- [Ballast](apps/ballast/Sources/Views/BridgeView.swift) manages Health sync, named agents and WorkoutKit delivery. Apple Health and Fitness own dashboards and history. Agents plan through [MCP](tools/ballast-mcp/README.md). Keeping a second set of dashboards, a Hevy writer or an embedded model would duplicate those interfaces and their permissions.
- [Gram](apps/gram/Gram/GramApp.swift) and [Tare](apps/tare/Sources/TareApp.swift) keep their original identities and launch directly into their own workflows. The three apps share [native components](packages/BulkheadUI/Sources/BulkheadUI/) and build tooling. Separate repositories would add version coordination without improving isolation.
- Open the original food log in place and protect days previously exported to Health. Keep the App Group entitlement during the upgrade so the log survives any install order. Only Gram and its widget use that group at runtime. A [device-only Keychain handoff](packages/BulkheadCore/Sources/BulkheadCore/TareHandoff.swift) moves an allowlist of scale preferences and held readings. Sharing the food store with Tare or replaying Health writes would cross ownership boundaries.
- [Prepare explicit grants](packages/BulkheadHealth/Sources/BulkheadHealth/TrainingCoordinator.swift) before publishing the new configuration. Remove the global grant fallback and preserve the earlier effective access ceiling. A client ID alone confers no rights. Pending edits require the original grant and revision. [WorkoutKit readback](packages/BulkheadHealth/Sources/BulkheadHealth/TrainingWindow.swift) is separate from calendar acceptance.
- [Pause earlier webhook delivery](apps/ballast/Sources/BallastAppState.swift) and preserve any pause on Watch scheduling. A running-only endpoint never opted into a full Health feed. [Compare calendar bytes](packages/BulkheadHealth/Sources/BulkheadHealth/TrainingStore.swift) before saving across a suspension. Checking only the plan revision misses grant changes and could restore a revoked client.
