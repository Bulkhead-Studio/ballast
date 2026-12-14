# Ballast MCP

[Ballast](../../apps/ballast/README.md) uses one [tool policy](Sources/BallastMCPCore/ToolAccess.swift) for the [embedded assistant](Sources/BallastMCPCore/EmbeddedAgent.swift) and external agents. The assistant runs its tools in the iPhone app. For external clients, run one Mac process per client with access to the same private iCloud container. No Bulkhead account or model subscription is required.

## Pair a Mac agent

1. On the managing iPhone, open **Settings** and turn on **Ballast MCP**. By default, program changes (including custom exercises) auto-apply with Undo; toggle **Require approval for changes** only if you want manual review. Turning **Ballast MCP** off purges mirrored Health snapshots and blocks new requests once synced via iCloud.
2. From this directory run `swift build -c release`. Set your stdio client’s command to the absolute path of `.build/release/ballast-mcp` and its arguments to `["--agent-id", "coach"]` (or any valid agent ID). To select the container explicitly, add `--container <Documents-directory>` or set `BALLAST_MCP_CONTAINER_DIR`.
3. Refresh the client’s tool list. Use `get_health_conditions` and `log_condition_episode` for medical condition/episode context. [Check where your client processes data](../../SECURITY.md#external-ai-and-ballast-mcp).
4. Stop the Mac worker for immediate cutoff, or switch **Ballast MCP** off on iPhone (propagates via iCloud sync).

## Private Streamable HTTP

With **Ballast MCP** enabled, the worker can serve private Streamable HTTP over loopback and Tailscale Serve. Use a private directory outside Git and iCloud. For a private Tailscale endpoint, set `MAC_DNS` to the Mac’s full tailnet DNS name. Issue the token once at an unused path.

```sh
bin=.build/release/ballast-mcp
dir="$HOME/.config/ballast-mcp"
mkdir -p -m 700 "$dir"
"$bin" --agent-id coach --issue-token "$dir/coach"
"$bin" --agent-id coach --token-file "$dir/coach" --http 127.0.0.1:8787 \
  --origin "https://${MAC_DNS:?Set the Mac DNS name}:9463"
```

Check existing mappings and tailnet permissions. Run [Tailscale Serve](https://tailscale.com/docs/reference/tailscale-cli/serve) in the foreground with `tailscale serve --https=9463 http://127.0.0.1:8787`. Keep Funnel off. Set the client URL to `https://<Mac DNS name>:9463/mcp` and load the bearer from its credential store. For direct loopback tests, omit `--origin` and connect to `http://127.0.0.1:8787/mcp`.

### Optional OAuth

Use `--oauth-file <file>` in place of `--token-file`, with a pinned HTTPS origin. Supply your own authorization server for sign-in, PKCE, token exchange and revocation. Register a dedicated client for each agent and audience. This is independent of in-app ChatGPT sign-in.

Keep the [binding](Sources/BallastMCPCore/OAuthResource.swift) in an owner-only mode 0600 JSON file. Set `agentID`, `resource` (exact origin plus `/mcp`), `issuer`, `introspectionEndpoint` (same HTTPS authority as issuer), `clientID`, `subject`, `resourceClientID` and `resourceClientSecret`. Restart after replacing it.

[Token introspection](https://www.rfc-editor.org/rfc/rfc7662) must return an active Bearer token with matching `iss`, `sub`, `client_id`, sole `aud`, future `exp` and the `ballast-mcp` scope. The iPhone still controls the available tools.

## Use delegated tools

- **Training** — Read `get_training_context`. Before replacing a slot, call `get_training_program` with `detail` set to true. Preview up to 512 expanded actions with `preview_training_change`, a stable `change_id` and `base_revision`. Send the same batch and returned digest to `apply_training_change`. Reuse the ID for retries. See [training schemas](Sources/BallastMCPCore/TrainingSchemas.swift).
- **Delivery** — Check `get_training_change_status`, the accepted calendar and Watch scheduling separately. A revised decision means the user applied edits. Manual pins remain protected. Optional `--cloudkit-nudge` requests a phone wake. Ballast can also process requests on its next normal wake.
- **Health** — [Reports](../../packages/BulkheadHealth/Sources/BulkheadHealth/AgentReports.swift) filter fields by permission. Use `get_body_trends` for body measurements, `get_workouts` across all recorded Apple Health sports (with attached Ballast supplements and linked Hevy set logs when strength sharing is enabled), and `annotate_workout` (requires workout read + training write) for notes and tags. Page summaries, journal entries, meals and workouts with `offset`. Only synced history is available.
- **Journal** — Write access lets agents add tags. Editing notes, replacing tags and `remove_journal_tags` require both read and write. Habit comparisons also require access to the outcome.
- **Meals** — Enable **Nutrition → Points**. Use `log_meal` with a stable meal UUID and `list_meals` to check status. Corrections and `cancel_meal` require read and write on the originating grant. A pending cancellation does not confirm a Health update.
- **Targets** — Read `get_nutrition_targets`, then submit a partial `set_nutrition_targets` with `base_revision` and a fresh `change_id`. Open Ballast to reconcile the request. Read the change ID back to check the result.
- **Preferences** — Use `set_ballast_config` for sleep, heart rate and discovery. Only the phone changes permissions. `request_ballast_sync` requests a refresh at the next wake. Check `get_sync_status` for the last successful sync.

For [workout automations](../../apps/ballast/README.md#connect-a-workout-automation), pass `finish.id` as `execution_id` to `get_strength_context` for sets or `get_workouts` for Health records. Empty results can mean the matching record has yet to sync.

## Strength

- With **Ballast MCP** and **Strength** enabled, clients can inspect gym inventory, synced Hevy set logs (weight, reps, RPE, estimated 1RM), and weekly muscle volume (`get_strength_context`) without storing a Hevy API key on Mac, and prescribe work (`preview_training_change`, `apply_training_change`) that syncs directly into Hevy’s **Ballast** folder.
- Search `get_strength_context` by name, muscle group or gym; pass `from_day` and `through_day` for planned vs performed weekly muscle volume (`1.0` primary, `0.5` secondary). Use the returned variant and station IDs in a preview. Supply a session or variant ID for history and follow the next offset. A skipped set has no performance.
- For new movements, put `custom_exercises` beside `actions` with a fresh UUID `id`, `name`, `family`, equipment `kind`, `measure`, `aliases`, and optional `primary_muscles`/`secondary_muscles`. Use that ID as `variant_id` in the same batch. Changes auto-apply unless **Require approval for changes** is enabled. Definitions exclude URLs and attachments.
- `sets` counts work only. Optional `warmups` include a `count` in reps or seconds and optional `load` and `rest_seconds`. For supersets, `transition_seconds` overrides rest within a round. A zero duration turns that rest off.

## Verification

Run `swift test`, then `swift build && (cd Tests/Interop && go test -count=1)` for the [Go SDK probe](Tests/Interop/ballast_mcp_test.go). It uses synthetic containers on stdio and loopback HTTP. Provider access, iCloud propagation and Watch delivery require separate checks.
