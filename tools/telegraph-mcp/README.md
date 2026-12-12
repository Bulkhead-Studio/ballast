<p align="center"><img src="../../assets/telegraph-banner.svg" width="820" alt="Telegraph connects your agent to Ballast" /></p>

# Telegraph MCP

A local Swift server connects your agent to Ballast over the private iCloud container. Run from this directory on macOS with access to the same iCloud account as your iPhone.

```sh
swift test
swift run telegraph-mcp --agent-id coach
```

Use stdio by default, or add `--http 127.0.0.1:8787` for the local `/mcp` endpoint. Set `--container <dir>` to choose the Documents directory explicitly. `--cloudkit-nudge` requests a private CloudKit wake after queueing.

Give each agent its own server and fixed `--agent-id` (default `local`). Clients sharing a process share its identity. The iPhone controls Telegraph access and programme grants.

## Plan a training block

1. Call `get_training_context` for the calendar revision, capabilities, grant, recent outcomes and Watch capacity.
2. Read `get_training_program` with optional `program_id`, `session_id`, `from_day`, `through_day` and `detail`. Follow `next_offset` for more results. Use `detail: true` before replacing a prescription.
3. Call `preview_training_change` with a new `change_id` UUID, `base_revision` and `actions`. A batch supports up to 512 expanded actions. Use `program`, `put`, `move`, `skip` or `cancel`. A `put` replaces one complete slot. The first week counts toward `repeat_weeks`.
4. Review the diff. Send the same arguments plus the returned `digest` to `apply_training_change`. Retry unchanged with the same change ID. If the revision changed, refresh and preview a new batch.
5. A queued change waits for the phone. Read its receipt via `get_training_program` with `change_id` alone. A `revised` receipt keeps the original `digest` and identifies the user’s version with `applied_digest`. Read the updated sessions before planning again. Check delivery and completion separately. Only timed cardio can sync to WorkoutKit.

[Mixed programme tests](Tests/TelegraphMCPTests/TrainingToolsTests.swift) exercise the actual JSON-RPC requests, approval and readback. [Tool schemas](Sources/TelegraphMCPCore/TrainingSchemas.swift) specify fields and units. Structured results include a JSON text fallback.

## Strength

- Enable **Share Strength Log & Gyms** in Ballast’s Agent Bridge settings. With it off, ordinary training plans remain available. Gym identities and actual sets stay private.
- Call **get_strength_context** with a search query and optional gym. Use the returned variant and station IDs in the existing preview flow. Supply a session or variant ID for history and follow the next offset. A skip has no performance. Compare planned targets with the segments and effort on the actual row.
- [Exercise fields](Sources/TelegraphMCPCore/TrainingSchemas.swift) include seconds, RIR, pair total and a progression policy. Dumbbell inventory uses individual weights. Each plate entry represents one available pair. Agent changes can prescribe work but cannot log a result. [Permission and replay tests](Tests/TelegraphMCPTests/TrainingToolsTests.swift) cover the boundary.

- For a new movement, put `custom_exercises` beside `actions` with a fresh UUID `id`, `name`, `family`, equipment `kind`, `measure` and `aliases` (an empty array is fine). Use the same ID as `variant_id` in a strength session in this batch. Strength sharing and explicit approval are required. Definitions contain no URLs or attachments.
- `sets` counts work only. Optional `warmups` each carry a `count` in reps or seconds, optional `load` in the exercise’s units and optional `rest_seconds`. For supersets, `transition_seconds` overrides rest between movements in the same round. A zero duration turns that rest off. History marks a skipped warm-up with both `skipped` and `warmup`.

## Measurement trends

- Read the two modes with `get_ballast_config`. Patch `body_outlier_discovery` and `vitals_outlier_discovery` independently with `set_ballast_config`. They default to false.
- `get_cockpit_snapshot` keeps the latest measured value separate from the trend. `get_trends` returns a bounded series with coverage and generation time. `explain_recovery` includes withheld counts when enabled.
- `get_journal_impacts` defaults to recovery. Pass `outcome: "weight"` for next-day weight differences and temporary spike rates. The minimum is three usable pairs per group. Restore disabled Journal or Healthspan access in Ballast.

## Other tools

- `schedule_watch_workout` and `cancel_planned_workout` queue one standalone session change for review. Editing or cancelling requires its ID and current `base_revision`. Supply `scheduled_for` as an ISO 8601 timestamp. Without a timestamp, the server uses 08:00 tomorrow in the Mac’s time zone. `list_planned_workouts` keeps the existing text array format.
- Use [health, configuration, journal and nutrition tools](Sources/TelegraphMCPCore/TelegraphMCPServer.swift) for metrics, laps, preferences, habits and Gram handoffs.
