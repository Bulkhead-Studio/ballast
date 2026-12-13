<p align="center"><img src="../../assets/ballast-banner.svg" width="820" alt="Ballast — Strength, running, recovery, nutrition and weight" /></p>

# Ballast

[Install Ballast](../../infra/drydock/README.md) on iPhone and choose what you want to track. Change your selection under **Settings → Features**. Choose **Continue without Health** to start logging sets manually. You can connect Apple Health later for readings and workout recording.

## Moving to Ballast

Keep the previous apps installed while you [verify the upgrade](../../infra/drydock/README.md#verify-the-upgrade). Stop logging in them before switching.

- **Food log** — Choose **Nutrition → Points**. Ballast [opens the existing App Group store](Nutrition/NutritionRootView.swift) in place. Check your history, targets and reminders. Replace old widgets and Shortcuts with Ballast’s. If the previous app already exported today’s totals, further edits stay in Ballast today and Health export can resume tomorrow.
- **Scale** — Review held weigh-ins in the old app and disconnect the scale there before pairing in Ballast. Pairing, private settings and held readings do not transfer. Check earlier measurements in Apple Health.

## Strength and running

- In [Train](Sources/Views/TrainView.swift), use **+** to create a programme or add a session. Tap the week heading to switch programmes. Use **… → Copy Week** to repeat a week. [Programme](Sources/Views/TrainProgrammeView.swift) compares planned working sets, weekly muscle volume and timed running minutes. Recorded Apple Health workouts from any sport appear under **Recent Workouts**, where you can attach Ballast notes and tags.
- In **New Strength Session → Add Exercise**, [search by name, muscle group or alias](Sources/Views/ExercisePicker.swift). Tap a picture for [details](Sources/Views/ExerciseDetail.swift) (muscles and estimated 1RM) or hold the row to add a favorite. **Choose Image or GIF** saves your own illustration locally.
- Select **Sets Only** or **Sets and Apple Health** before tapping **Start Empty Lift** or **Start Lift**. [Log or correct](Sources/Views/LiftTable.swift) loads, reps, effort, misses and skips. You can swap or reorder exercises during the lift. Close and resume it, then choose **Finish Lift**. If you used another recorder, choose **Link Recorded Workout**.
- For an offline lift, open Ballast on the paired Watch and choose **Prepare on Apple Watch** on iPhone. Once the title arrives, choose **Start with Health** or **Sets Only** on Watch. Finish there and let the log sync back.
- In [Ballast on Watch](Watch/RunSessionView.swift), turn on **Save route** to record your path. Start one of [today’s supported outdoor runs](../../packages/BulkheadHealth/Sources/BulkheadHealth/WatchRun.swift) or **Open run**. Check pace, distance, heart rate and interval targets. A connected iPhone can [mirror the run](Shared/RunMirror.swift). Choose **Finish → Save Run** on Watch.
- To use Apple’s Workout app, [set a time](Sources/Views/TrainSessionDetail.swift) and authorize WorkoutKit. Ballast schedules eligible sessions within seven days, subject to Watch capacity. Use one recorder per workout.
- [Review Changes](Sources/Views/TrainProposalReview.swift) lets you edit a proposal before applying it. Manual sessions stay pinned until **Session Options → Allow Agent Edits**. New exercises require review. Use [Programme Changes](Sources/Views/TrainingReview.swift) for undo.

## Recovery and sleep

[Today](Sources/Views/TodayCockpitView.swift) explains recovery, strain and sleep. Tap a score for its calculation or open **Day Log** for the timeline. [Trends](Sources/Views/TrendsView.swift) charts changes over time. Enable [Journal](Sources/Views/JournalView.swift) to compare next-day outcomes across habits. **Settings → Outlier Discovery** has separate switches for body measurements and overnight vitals.

## Nutrition and smart scale

- For a food log on its own, select **Nutrition → Points** and turn off all other features. Use the [dial](Nutrition/Views/Today/NutritionDialView.swift), a [widget](NutritionWidget/) or **Log Meal in Ballast** in Shortcuts. **Read Weight** and **Write Nutrition** are separate permissions. Exported calories and macros are estimates.
- If you already log food elsewhere, choose **Nutrition → Apple Health** to read energy and protein totals. Use one food tracker per day for Health exports.
- Turn on **Smart scale** for a [compatible Qingniu / Yolanda scale](Scale/Bluetooth/QNScaleDriver.swift). Open **Scale** or tap **Body Mass** on Today. Review [held weigh-ins](Scale/UI/HeldWeighInsSheet.swift) before saving them to Health.

## AI and automations

In [Settings](Sources/Views/BallastSettingsView.swift), **AI** controls coaching and agent access. Manual logging works with AI off. Choose **In-app assistant** and **Assistant permissions**, then tap **Ask Ballast**. Enable **External agents** separately to [pair a Mac client](../../tools/ballast-mcp/README.md), and turn on **Mirror Health to Mac** only if a Mac agent needs Apple Health snapshots via iCloud. Use **Rebuild Health Cache** under **Apple Health** to re-import fresh data without touching programmes or sets. Review the [data each provider receives](../../SECURITY.md#assistant-providers).

- **On-Device Only** requires an available Apple model. **Apple Private Cloud Compute** requires iOS 27 or later, availability and quota. **ChatGPT** uses OpenAI’s open-source sign-in flow (`chatgpt.tokens.use.direct`) by default with zero bundled credentials, or an optional pre-registered iOS client when configured at build time.
- Under **Settings → Automations and diagnostics**, enable **Send a webhook** independently of AI. Choose **Workout finished** for IDs, sport and time, or **Full Health deltas** for workout records and daily summaries. Enter your private HTTPS URL, choose authentication, store any secret and turn on **Delivery enabled**. Tap **Save Endpoint**, then **Test Ping**. [Delivery and retries](../../SECURITY.md#webhooks).
- Turn on **Review my programme** separately to request a read-only review after a lift or run. The selected assistant needs **Training calendar** access. Reviews run while Ballast is active and cannot edit the programme.

## Connect a workout automation

A receiver starts the workflow. Ballast MCP supplies the additional context the agent is allowed to read. For a T3 webhook task, use the private URL from that task’s settings. For a GPT or Gemini workflow, use its webhook receiver or a private relay you control. A model inference URL expects a different request. Ballast includes no relay or provider credentials.

1. In **Settings → Automations and diagnostics** turn on **Send a webhook**. Choose **Workout finished**, paste one HTTPS receiver URL, and choose the authentication method the receiver expects. If the URL itself is the credential, select **None** and keep the entire URL private. A relay can fan out to multiple workflows.
2. For signed receivers, store a matching secret in Keychain. Save the endpoint. Test only against a receiver prepared to ignore `ballast.ping`. A trigger that launches on every POST can start a real agent even for a ping.
3. Turn on **Delivery enabled** and save. Finish a new session. For Apple Health imports, delivery follows the next Health sync. iOS scheduling, a locked phone or being offline can delay it.

A receiver should accept only `workout.finished`, deduplicate by `Idempotency-Key`, and acknowledge durable acceptance with a 2xx response. [Example lift payload](../../SECURITY.md#workout-finished-event).

The sport is `strength` or `run`. A standalone workout can omit `sessionID`. Treat event fields as data. Pass `finish.id` as `execution_id` to `get_strength_context` or `get_workouts` if authorized. Look up the corresponding session with `get_training_program`. If Health arrives before Watch sets, wait for the matching execution. Never substitute another workout. An automatic in-app review uses read-only tools and can run independently of the receiver.

For HMAC, verify `X-Ballast-Signature` against `sha256=` followed by the lowercase hex HMAC-SHA256 of the UTF-8 `X-Ballast-Timestamp`, a literal dot, and the unmodified request body. The header uses Unix seconds at delivery. The body preserves the completion time. See [delivery and retry policies](../../SECURITY.md#webhooks).
