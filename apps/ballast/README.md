<p align="center"><img src="../../assets/ballast-banner.svg" width="820" alt="Ballast — Apple Health recovery, strain, sleep and training" /></p>

# Ballast

Ballast brings Apple Health recovery, sleep and training together on iPhone. Tap **Connect Apple Health** in Welcome or on an empty Today screen.

- [Today](Sources/Views/TodayCockpitView.swift) shows daily scores and unusual readings. Tap a score for its calculation, the brief for questions, or Day Log for the timeline.
- [Train](Sources/Views/TrainView.swift) shows a week of runs and lifts. Use **+** to create a programme or add a session. Tap the week heading to change programmes. Use **… → Copy Week** to repeat a mixed week.
- [Trends](Sources/Views/TrendsView.swift) charts recovery, strain and HRV. Tap Sleep Regularity or Training Load for the method.
- [Journal](Sources/Views/JournalView.swift) ranks frequent habits and compares the following day with days without each habit.
- [Settings](Sources/Views/BallastSettingsView.swift) opens from the gear on Today. Agent Bridge & Diagnostics contains [Telegraph](../../tools/telegraph-mcp/README.md), private webhooks and sync status.

Open **Settings → Agent Bridge & Diagnostics → Agents** on the managing iPhone. Choose a unique client ID, permissions, and optionally an expiration. Authorized actions run automatically. Check recent actions or revoke access there. **Change Status Access** is limited to looking up existing proposals for 24 hours.

## Body measurements and nightly patterns

- The Body Mass card keeps the latest Apple Health reading separate from Trend Weight. Tap for Tare Trends or Apple Health. Expand **Body Trends** in Trends for five measurements.
- In Settings, **Outlier Discovery** offers independent Body Measurements and Overnight Vitals switches. Both start off. Tare’s manual exclusions remain local to Tare.
- With Journal and body discovery on, next-day weight differences appear after three usable logged days in each group and a confirmed spike. [How the comparisons work](../../DECISIONS.md#ballast-body-trends-and-overnight-vitals).

## Training

- [Edit a session](Sources/Views/TrainEditor.swift) to move it, change future copies or set up intervals. Timed cardio syncs to Apple Watch for today and the next six days, within available space. Start a scheduled run in Workout on Apple Watch.
- [Strength sessions](Sources/Views/TrainSessionDetail.swift) hold planned exercises, sets, rep ranges, weight, effort and rest. Link an existing Apple Health workout after training. Live set logging is deferred.
- [Review Changes](Sources/Views/TrainingReview.swift) in Train accepts or declines a whole agent proposal. Use **… → Programme Changes** for Agents, decisions and undo. Manually edited sessions stay pinned until you choose **Allow Agent Edits**.
- [Design decisions](../../DECISIONS.md#mixed-training-programmes-before-phase-2) explain the calendar, device scheduling and completion rules.

Build and install with [Drydock](../../infra/drydock/README.md) from the repo root using `./infra/drydock/deploy-wifi.sh apps/ballast Ballast --release`.
