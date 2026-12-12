<p align="center"><img src="../../assets/telegraph-banner.svg" width="820" alt="Telegraph connects your agent to Ballast" /></p>

# Telegraph MCP

A local Swift server connects your agent to Ballast over the private iCloud container. Run from this directory on macOS with access to the same iCloud account as your iPhone.

```sh
swift test
swift run telegraph-mcp --agent-id coach
```

The full tool set runs over local stdio. Set `--container <dir>` to select the Documents directory explicitly. Add `--cloudkit-nudge` to request a private CloudKit wake after queueing. Give each agent its own process and fixed `--agent-id`. The iPhone controls programme edits.

## Private change status over Tailscale

HTTP serves one read-only tool, `get_training_change_status(change_id)`. A client needs a change UUID from an existing proposal submitted via stdio under the same agent ID. It receives only `queued`, `accepted` or `rejected`. Approval says nothing about Watch delivery. The former full-access HTTP mode has been removed.

1. In Ballast on the managing iPhone, open **Settings → Agent Bridge & Diagnostics → Change Status Access**. Enable Telegraph, enter the exact case-sensitive agent ID and allow 24 hours. The tool list stays empty until the grant syncs.
2. On the Mac, set `MAC_DNS` to its full Tailscale DNS name. Choose an unused pair of ports per agent. Keep the credential in a private local directory outside iCloud, Git and the container. Run the following from this package.

```sh
swift build -c release
bin=.build/release/telegraph-mcp
dir="$HOME/.config/telegraph"
mkdir -p -m 700 "$dir"
"$bin" --agent-id coach --issue-token "$dir/coach"
"$bin" --agent-id coach --token-file "$dir/coach" --http 127.0.0.1:8787 \
  --origin "https://${MAC_DNS:?Set the Mac DNS name}:9463"
```

3. In a second terminal, check `tailscale serve status` and restrict access to the intended client in the tailnet policy. Run [Tailscale Serve](https://tailscale.com/docs/reference/tailscale-cli/serve) in the foreground with `tailscale serve --https=9463 http://127.0.0.1:8787`. Keep Funnel off. Stop Serve with Ctrl+C.
4. Configure the client for [Streamable HTTP](https://modelcontextprotocol.io/specification/2025-11-25/basic/transports) at `https://<Mac DNS name>:9463/mcp`. Use its secret store to set the bearer token from the file. Send JSON with a Content-Length and accept JSON and event streams. Omit `--origin` for direct loopback tests at `http://127.0.0.1:8787/mcp`.

Revoke on the iPhone to stop access after sync. For immediate revocation remove the token file on the Mac. To rotate, issue a fresh file at the same path and update the client. Each request rechecks the file. Keep tokens out of prompts and logs. See [privacy boundaries](../../SECURITY.md) and [transport tests](Tests/TelegraphMCPTests/PrivateTransportTests.swift).

## Local stdio tools

### Plan a training block

1. Call `get_training_context` for the calendar revision, capabilities, grant, recent outcomes and Watch capacity.
2. Read `get_training_program` with optional `program_id`, `session_id`, `from_day`, `through_day` and `detail`. Follow `next_offset` for more results. Use `detail: true` before replacing a prescription.
3. Call `preview_training_change` with a new `change_id` UUID, `base_revision` and `actions`. A batch supports up to 512 expanded actions. Use `program`, `put`, `move`, `skip` or `cancel`. A `put` replaces one complete slot. The first week counts toward `repeat_weeks`.
4. Review the diff. Send the same arguments plus the returned `digest` to `apply_training_change`. Retry unchanged with the same change ID. If the revision changed, refresh and preview a new batch.
5. A queued change waits for the phone. Read its receipt via `get_training_program` with `change_id` alone. Check each session’s delivery and completion separately. Only timed cardio can sync to WorkoutKit.

[Mixed programme tests](Tests/TelegraphMCPTests/TrainingToolsTests.swift) exercise the actual JSON-RPC requests, approval and readback. [Tool schemas](Sources/TelegraphMCPCore/TrainingSchemas.swift) specify fields and units. Structured results include a JSON text fallback.

### Measurement trends

- Read the two modes with `get_ballast_config`. Patch `body_outlier_discovery` and `vitals_outlier_discovery` independently with `set_ballast_config`. They default to false.
- `get_cockpit_snapshot` keeps the latest measured value separate from the trend. `get_trends` returns a bounded series with coverage and generation time. `explain_recovery` includes withheld counts when enabled.
- `get_journal_impacts` defaults to recovery. Pass `outcome: "weight"` for next-day weight differences and temporary spike rates. The minimum is three usable pairs per group. Restore disabled Journal or Healthspan access in Ballast.

### Other tools

- `schedule_watch_workout` and `cancel_planned_workout` queue one standalone session change for review. Editing or cancelling requires its ID and current `base_revision`. Supply `scheduled_for` as an ISO 8601 timestamp. Without a timestamp, the server uses 08:00 tomorrow in the Mac’s time zone. `list_planned_workouts` keeps the existing text array format.
- Use [health, configuration, journal and nutrition tools](Sources/TelegraphMCPCore/TelegraphMCPServer.swift) for metrics, laps, preferences, habits and Gram handoffs.
