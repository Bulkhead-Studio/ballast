<p align="center"><img src="../../assets/ballast-banner.svg" width="820" alt="Ballast — Apple Health recovery, strain, sleep and training" /></p>

# Ballast

Ballast brings Apple Health recovery, sleep and training together on iPhone. For first setup, tap **Connect Apple Health** in Welcome or Today. If setup is complete and Today has no readings, Ballast checks recent days automatically. Use **Open Health** to review access.

- [Today](Sources/Views/TodayCockpitView.swift) shows daily scores and unusual readings. Tap a score for its calculation, the brief for questions, or Day Log for the timeline.
- [Train](Sources/Views/TrainView.swift) shows a week of runs and lifts. Use **+** to create a programme or add a session. Tap the week heading to change programmes. Use **… → Copy Week** to repeat a mixed week.
- [Trends](Sources/Views/TrendsView.swift) charts recovery, strain and HRV. Tap Sleep Regularity or Training Load for the method.
- [Journal](Sources/Views/JournalView.swift) ranks frequent habits and compares the following day with days without each habit.
- [Settings](Sources/Views/BallastSettingsView.swift) opens from the gear on Today. Agent Bridge & Diagnostics contains [Telegraph](../../tools/telegraph-mcp/README.md), private webhooks and sync status.

Open **Settings → Agent Bridge & Diagnostics → Agents** on the managing iPhone. Choose a unique client ID, permissions, and optionally an expiration. Authorized actions run automatically except for new exercise definitions, which require review. To share actual sets, enable **Share Strength Log & Gyms** and grant **Strength log and gyms** to the specific agent. Check recent actions or revoke access there. **Change Status Access** is limited to looking up existing proposals for 24 hours.

## Body measurements and nightly patterns

- The Body Mass card keeps the latest Apple Health reading separate from Trend Weight. Tap for Tare Trends or Apple Health. Expand **Body Trends** in Trends for five measurements.
- In Settings, **Outlier Discovery** offers independent Body Measurements and Overnight Vitals switches. Both start off. Tare’s manual exclusions remain local to Tare.
- With Journal and body discovery on, next-day weight differences appear after three usable logged days in each group and a confirmed spike. [How the comparisons work](../../DECISIONS.md#ballast-body-trends-and-overnight-vitals).

## Training

- Switch from Week to [Programme](Sources/Views/TrainProgrammeView.swift) in Train. Tap a week to compare planned working sets and timed running minutes. By lift opens the targets for an exercise at one station. Tap an occurrence for the session.
- [Edit a session](Sources/Views/TrainEditor.swift) to move it, change future copies or set up intervals. Timed cardio syncs to Apple Watch for today and the next six days, within available space. Start a scheduled run in Workout on Apple Watch.
- Choose **+ → New Strength Session → Add Exercise**. [Search](Sources/Views/ExercisePicker.swift) by name or alias. Tap a picture for [details](Sources/Views/ExerciseDetail.swift), a name to add it, or hold for favorites. Tap the chosen row to set targets, add gym equipment or adjust progression. Save the session to keep library changes.
- Tap **Start Lift**. Check a matching set once or [tap the values](Sources/Views/LiftTable.swift) to enter effort, warm-ups, misses, partials and drops. Tap a logged row to correct it. Close and resume to continue later. **Finish Lift** saves the set log. Link a recorded Apple Health workout separately.
- **Move Session** previews a new date and optional changes to later unpinned lifts. **Skip Session** can be restored. **Session Options → Ask My Agent to Revise Week** opens the share sheet. [Strength decisions and Watch plan](../../DECISIONS.md#ballast-strength-in-train).
- Add warm-ups in the exercise editor. **Set number → Skip Set** leaves the template alone. Tap a skipped row during the lift to restore it while its exercise is still active. Enter missed reps for a failed attempt.
- In exercise details, use **… → Choose Image or GIF** to preview and save your own illustration locally. The [built-in art](Resources/ExerciseArt/Credits.txt) and your overrides are separate from exercise definitions and Telegraph.
- Open Ballast on the paired Watch first. Choose **Prepare on Apple Watch** in a planned lift. Once the title appears, the Watch can record offline. Choose **Start with Health** or **Sets Only**. Finish on Watch or return an empty lift from there. The phone shows confirmed sets and cannot take over during a disconnect.
- [Review Changes](Sources/Views/TrainProposalReview.swift) shows the proposed sessions. Tap a target, return to review and choose **Apply My Version**. Changed occurrences are pinned. Use **… → Programme Changes** for [delegation and undo](Sources/Views/TrainingReview.swift). Manual sessions stay pinned until you choose **Session Options → Allow Agent Edits**.
- [Design decisions](../../DECISIONS.md#mixed-training-programmes-before-phase-2) explain the calendar, device scheduling and completion rules.

Build and install with [Drydock](../../infra/drydock/README.md) from the repo root using `./infra/drydock/deploy-wifi.sh apps/ballast Ballast --release`.
