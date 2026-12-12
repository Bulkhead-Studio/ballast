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
5. A queued change waits for the phone. Read its receipt via `get_training_program` with `change_id` alone. Check each session’s delivery and completion separately. Only timed cardio can sync to WorkoutKit.

[Mixed programme tests](Tests/TelegraphMCPTests/TrainingToolsTests.swift) exercise the actual JSON-RPC requests, approval and readback. [Tool schemas](Sources/TelegraphMCPCore/TrainingSchemas.swift) specify fields and units. Structured results include a JSON text fallback.

## Measurement trends

- Read the two modes with `get_ballast_config`. Patch `body_outlier_discovery` and `vitals_outlier_discovery` independently with `set_ballast_config`. They default to false.
- `get_cockpit_snapshot` keeps the latest measured value separate from the trend. `get_trends` returns a bounded series with coverage and generation time. `explain_recovery` includes withheld counts when enabled.
- `get_journal_impacts` defaults to recovery. Pass `outcome: "weight"` for next-day weight differences and temporary spike rates. The minimum is three usable pairs per group. Restore disabled Journal or Healthspan access in Ballast.

## Other tools

- `schedule_watch_workout` and `cancel_planned_workout` queue one standalone session change for review. Editing or cancelling requires its ID and current `base_revision`. Supply `scheduled_for` as an ISO 8601 timestamp. Without a timestamp, the server uses 08:00 tomorrow in the Mac’s time zone. `list_planned_workouts` keeps the existing text array format.
- Use [health, configuration, journal and nutrition tools](Sources/TelegraphMCPCore/TelegraphMCPServer.swift) for metrics, laps, preferences, habits and Gram handoffs.
