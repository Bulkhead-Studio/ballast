<p align="center"><img src="../../assets/ballast-banner.svg" width="820" alt="Ballast — Strength, running, recovery, nutrition and weight" /></p>

# Ballast

[Install Ballast](../../infra/drydock/README.md) on iPhone and choose what you want to track. Change your selection under **Settings → Features**. Choose **Continue without Health** to start logging sets manually. You can connect Apple Health later for readings and workout recording.

## Moving to Ballast

Keep the previous apps installed while you [verify the upgrade](../../infra/drydock/README.md#verify-the-upgrade). Stop logging in them before switching.

- **Food log** — Choose **Nutrition → Points**. Ballast [opens the existing App Group store](Nutrition/NutritionRootView.swift) in place. Check your history, targets and reminders. Replace old widgets and Shortcuts with Ballast’s. If the previous app already exported today’s totals, further edits stay in Ballast today and Health export can resume tomorrow.
- **Scale** — Review held weigh-ins in the old app and disconnect the scale there before pairing in Ballast. Pairing, private settings and held readings do not transfer. Check earlier measurements in Apple Health.

## Strength and running

- In [Train](Sources/Views/TrainView.swift), tap any day on the 7-day strip to focus on that day’s sessions, tap the clock icon for dedicated [Workout History](Sources/Views/WorkoutHistoryView.swift) (with Hevy sets, Apple Watch cardio splits, and swipe-to-delete), or switch to [Program](Sources/Views/TrainProgrammeView.swift) for weekly muscle volume and running minutes.
- **Strength via Hevy** — Connect your Hevy Pro API key in [Settings](Sources/Views/BallastSettingsView.swift) (stored strictly in Keychain). Ballast pushes your next seven days of strength routines (with top sets and backoff sets merged cleanly into one exercise card) into a dedicated **Ballast** folder in Hevy and opens them with 1 tap via [TrainSessionDetail](Sources/Views/TrainSessionDetail.swift). When you finish in Hevy, Apple Health wakes Ballast in the background to pull full set-by-set logs, RPE, tonnage, and muscle volume via `GET /v1/workouts/events` with zero proxy server.
- **Cardio via Apple Watch Workout** — Planned runs, rides, walks, and swims sync to Apple’s native Watch Workout app via [WorkoutKit](../../packages/BulkheadHealth/Sources/BulkheadHealth/WorkoutKitSchedulerService.swift) (7-day sliding window) with native iOS Workout Preview sheets.
- In **New Strength Session → Add Exercise**, [search and multi-select](Sources/Views/ExercisePicker.swift) by name, muscle group, or equipment. Tap `(i)` for [details](Sources/Views/ExerciseDetail.swift) (muscles and estimated 1RM).
- External MCP updates apply automatically by default with **Undo**; enable **Settings → Require approval for changes** to review proposals in [Program Changes](Sources/Views/TrainingReview.swift) first.

## Recovery, biology, and conditions

[Today](Sources/Views/TodayCockpitView.swift) pairs a scroll-reactive recovery horizon with Stress & Energy, a 2×3 Health Monitor grid, and today’s **Timeline**. [Biology](Sources/Views/TrendsView.swift) unifies Healthspan, [Medical Conditions](Sources/Views/ConditionsView.swift) (active episodes and allergies), body biomarkers (weight, lean mass, body fat), and physiology sparklines.

## Nutrition and smart scale

- For a food log on its own, select **Nutrition → Points** and turn off all other features. Use the [dial](Nutrition/Views/Today/NutritionDialView.swift), a [widget](NutritionWidget/) or **Log Meal in Ballast** in Shortcuts. **Read Weight** and **Write Nutrition** are separate permissions. Exported calories and macros are estimates.
- If you already log food elsewhere, choose **Nutrition → Apple Health** to read energy and protein totals. Use one food tracker per day for Health exports.
- Turn on **Smart scale** for a dedicated **Weight** tab with full [Tare controls](Scale/UI/ScaleDashboard.swift) for [compatible Qingniu / Yolanda scales](Scale/Bluetooth/QNScaleDriver.swift). Review [held weigh-ins](Scale/UI/HeldWeighInsSheet.swift) before saving them to Health.

## External AI (MCP) and automations

In [Settings](Sources/Views/BallastSettingsView.swift) (opened from the top-right gear on every tab), **Connections** manages Apple Health, Hevy, Apple Watch WorkoutKit, and Smart Scale; **Ballast MCP** enables [external MCP clients](../../tools/ballast-mcp/README.md) with one switch; and **Post-Workout AI Wake** configures signed `workout.finished` webhooks. Review [data boundaries](../../SECURITY.md#external-ai-and-ballast-mcp).

## Connect a workout automation

A receiver starts the workflow. Ballast MCP supplies the full context (including synced Hevy sets, RPE, tonnage, and Apple Health telemetry) the agent is allowed to read. For a T3 Code webhook task or private relay, paste its HTTPS URL under **Settings → Post-Workout AI Wake**.

1. Turn on **Post-Workout AI Wake**, paste one HTTPS receiver URL, and choose the authentication method the receiver expects. If the URL itself is the credential, select **None** and keep it private.
2. For signed receivers, store a matching secret in Keychain and tap **Save Endpoint**. Test only against a receiver prepared to ignore `ballast.ping`.
3. Turn on **Delivery enabled** and save. When you finish in Hevy or Apple Watch Workout, Apple Health wakes Ballast in the background, pulls new Hevy sets, and posts `workout.finished`.

A receiver should accept only `workout.finished`, deduplicate by `Idempotency-Key`, and acknowledge durable acceptance with a 2xx response. [Example payload](../../SECURITY.md#workout-finished-event).

Pass `finish.id` as `execution_id` to `get_workouts` or `get_strength_context` to inspect the full Hevy set log and Apple Health record together. For HMAC, verify `X-Ballast-Signature` against `sha256=` followed by lowercase hex HMAC-SHA256 of UTF-8 `X-Ballast-Timestamp`, a literal dot, and the unmodified request body. See [delivery and retry policies](../../SECURITY.md#webhooks).
