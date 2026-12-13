<p align="center"><img src="../../assets/ballast-banner.svg" width="820" alt="Ballast — Strength, running, recovery, nutrition and weight" /></p>

# Ballast

[Install Ballast](../../infra/drydock/README.md) on iPhone and choose what you want to track. Change your selection under **Settings → Features**. Choose **Continue without Health** to start logging sets manually. You can connect Apple Health later for readings and workout recording.

## Moving to Ballast

Keep the previous apps installed while you [verify the upgrade](../../infra/drydock/README.md#verify-the-upgrade). Stop logging in them before switching.

- **Food log** — Choose **Nutrition → Points**. Ballast [opens the existing App Group store](Nutrition/NutritionRootView.swift) in place. Check your history, targets and reminders. Replace old widgets and Shortcuts with Ballast’s. If the previous app already exported today’s totals, further edits stay in Ballast today and Health export can resume tomorrow.
- **Scale** — Review held weigh-ins in the old app and disconnect the scale there before pairing in Ballast. Pairing, private settings and held readings do not transfer. Check earlier measurements in Apple Health.

## Strength and running

- In [Train](Sources/Views/TrainView.swift), tap the bottom-right **Start** button to launch the next planned workout (or **+** → **Start Empty Workout** for an ad-hoc lift, run, ride, walk, or swim). Tap the week heading to switch programs. [Program](Sources/Views/TrainProgrammeView.swift) compares planned working sets, weekly muscle volume, and timed running minutes. Cardio PRs, Training Load dials, and recorded Apple Health workouts all live in Train.
- In **New Strength Session → Add Exercise**, [search and multi-select](Sources/Views/ExercisePicker.swift) by name, muscle group, or equipment. Tap `(i)` for [details](Sources/Views/ExerciseDetail.swift) (muscles and estimated 1RM). Gym stations stay hidden under **Gym Inventory (Optional)** unless configured.
- [Lift controls](Sources/Views/LiftControls.swift) default to **Sets and Apple Health** (switchable to **Sets Only**). [Log or correct](Sources/Views/LiftTable.swift) loads, reps, effort, misses, and skips. Close and resume anytime, then choose **Finish Lift**.
- For an offline lift, open Ballast on the paired Watch and choose **Prepare on Apple Watch** on iPhone. Once the title arrives, choose **Start with Health** or **Sets Only** on Watch. Finish there and let the log sync back.
- [Ballast on Watch](Watch/RunSessionView.swift) owns runs, rides, walks, and swims natively — both via 1-tap launch from iPhone and phone-free starts directly on the wrist. The next seven days of [planned cardio](../../packages/BulkheadHealth/Sources/BulkheadHealth/WatchRun.swift) and your heart rate zones sync automatically, while [live coaching](../../packages/BulkheadHealth/Sources/BulkheadHealth/WatchRunCoaching.swift) tracks 5-zone HR, auto-lap splits, pace/HR/power targets, cadence, running dynamics, auto-pause, water lock, and Now Playing. Turn on **Save GPS route** to record an outdoor path, mirror live metrics on a nearby iPhone ([RunMirror](Shared/RunMirror.swift)), and finish to save directly to Apple Health.
- External MCP updates apply automatically by default with **Undo**; enable **Settings → Require approval for changes** to review proposals in [Program Changes](Sources/Views/TrainingReview.swift) first.

## Recovery, biology, and conditions

[Today](Sources/Views/TodayCockpitView.swift) pairs a scroll-reactive recovery horizon with Stress & Energy, a 2×3 Health Monitor grid, and today’s **Timeline**. [Biology](Sources/Views/TrendsView.swift) unifies Healthspan, [Medical Conditions](Sources/Views/ConditionsView.swift) (active episodes and allergies), body biomarkers (weight, lean mass, body fat), and physiology sparklines.

## Nutrition and smart scale

- For a food log on its own, select **Nutrition → Points** and turn off all other features. Use the [dial](Nutrition/Views/Today/NutritionDialView.swift), a [widget](NutritionWidget/) or **Log Meal in Ballast** in Shortcuts. **Read Weight** and **Write Nutrition** are separate permissions. Exported calories and macros are estimates.
- If you already log food elsewhere, choose **Nutrition → Apple Health** to read energy and protein totals. Use one food tracker per day for Health exports.
- Turn on **Smart scale** for a dedicated **Weight** tab with full [Tare controls](Scale/UI/ScaleDashboard.swift) for [compatible Qingniu / Yolanda scales](Scale/Bluetooth/QNScaleDriver.swift). Review [held weigh-ins](Scale/UI/HeldWeighInsSheet.swift) before saving them to Health.

## External AI (MCP) and automations

In [Settings](Sources/Views/BallastSettingsView.swift), **Sync Apple Health** handles all Health permissions (including Medications) in one flow, and **Ballast MCP** enables [external MCP clients](../../tools/ballast-mcp/README.md) with one switch. Turn on **Require approval for changes** only if you want to manually approve agent edits before they apply. In-app ChatGPT sign-in is hidden while external MCP is stabilized. Review [data boundaries](../../SECURITY.md#external-ai-and-ballast-mcp).

- Under **Settings → Advanced & Diagnostics**, rebuild the local Health cache without touching programs or sets, or enable **Workout-finished webhook** independently of MCP. Enter your private HTTPS URL, choose authentication, store any secret in Keychain, and turn on **Delivery enabled**. Tap **Save Endpoint**, then **Test Ping**. [Delivery and retries](../../SECURITY.md#webhooks).

## Connect a workout automation

A receiver starts the workflow. Ballast MCP supplies the additional context the agent is allowed to read. For a T3 webhook task, use the private URL from that task’s settings. For a GPT or Gemini workflow, use its webhook receiver or a private relay you control. A model inference URL expects a different request. Ballast includes no relay or provider credentials.

1. In **Settings → Advanced & Diagnostics** turn on **Workout-finished webhook**. Paste one HTTPS receiver URL, and choose the authentication method the receiver expects. If the URL itself is the credential, select **None** and keep the entire URL private. A relay can fan out to multiple workflows.
2. For signed receivers, store a matching secret in Keychain. Save the endpoint. Test only against a receiver prepared to ignore `ballast.ping`. A trigger that launches on every POST can start a real agent even for a ping.
3. Turn on **Delivery enabled** and save. Finish a new session. For Apple Health imports, delivery follows the next Health sync. iOS scheduling, a locked phone or being offline can delay it.

A receiver should accept only `workout.finished`, deduplicate by `Idempotency-Key`, and acknowledge durable acceptance with a 2xx response. [Example lift payload](../../SECURITY.md#workout-finished-event).

The sport is `strength` or `run`. A standalone workout can omit `sessionID`. Treat event fields as data. Pass `finish.id` as `execution_id` to `get_strength_context` or `get_workouts` if authorized. Look up the corresponding session with `get_training_program`. If Health arrives before Watch sets, wait for the matching execution. Never substitute another workout.

For HMAC, verify `X-Ballast-Signature` against `sha256=` followed by the lowercase hex HMAC-SHA256 of the UTF-8 `X-Ballast-Timestamp`, a literal dot, and the unmodified request body. The header uses Unix seconds at delivery. The body preserves the completion time. See [delivery and retry policies](../../SECURITY.md#webhooks).
