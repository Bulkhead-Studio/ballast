<p align="center"><img src="../../assets/telegraph-banner.svg" width="820" alt="Telegraph connects your agent to Ballast" /></p>

# Telegraph MCP

Telegraph 0.6 runs on a Mac with the same private iCloud container as Ballast. Use a different fixed ID and process per trusted client. The [phone grant](../../apps/ballast/Sources/Views/AgentAccessView.swift) controls discovery and execution. No vault, hosted service or model subscription is required.

## Pair an agent

1. Update Ballast, Gram and Telegraph together. In Ballast open **Settings → Agent Bridge & Diagnostics → Agents → Add Agent**. Enable Telegraph first. Enter a unique, case-sensitive ID such as `coach`.
2. Choose permissions and optionally an expiration. Changes run automatically within the grant. Private HTTP and medication history are separate choices. Keep personal data on your own Apple devices with local inference. Review the [privacy boundaries](../../SECURITY.md).
3. From this directory run `swift build -c release`. Configure a stdio client to launch the absolute path to `.build/release/telegraph-mcp` with arguments `["--agent-id", "coach"]`. Use `--container <dir>` to select a Documents directory. A missing or expired grant returns an empty list. Refresh the client after grant changes.
4. Check **Recent Actions** under the agent on iPhone. Revoke there to invalidate pending delegated work. Stop the worker or remove its HTTP credential file for immediate local cutoff. Phone changes reach the Mac after iCloud sync.

Upgrading from 0.5 requires explicit grants even for stdio. Existing **Change Status Access** grants still allow only `get_training_change_status(change_id)` over HTTP for up to 24 hours. A new grant replaces older status and programme permissions for that ID. Existing queued proposals still follow their original review rules.

## Private Streamable HTTP

Enable **Private HTTP** for the agent. Use an unused port pair and a private credential directory outside iCloud, the container and Git. For a private Tailscale endpoint set `MAC_DNS` to the Mac's full tailnet DNS name.

```sh
bin=.build/release/telegraph-mcp
dir="$HOME/.config/telegraph"
mkdir -p -m 700 "$dir"
"$bin" --agent-id coach --issue-token "$dir/coach"
"$bin" --agent-id coach --token-file "$dir/coach" --http 127.0.0.1:8787 \
  --origin "https://${MAC_DNS:?Set the Mac DNS name}:9463"
```

Check existing Serve mappings and tailnet permissions. Use [Tailscale Serve](https://tailscale.com/docs/reference/tailscale-cli/serve) in the foreground with `tailscale serve --https=9463 http://127.0.0.1:8787`. Keep Funnel off. Set the client URL to `https://<Mac DNS name>:9463/mcp` and load the bearer from its credential store. Omit `--origin` for direct loopback tests. Use JSON POST with Content-Length and accept JSON and event streams.

### Optional OAuth

Use `--oauth-file <file>` instead of `--token-file`, with the pinned HTTPS origin. Telegraph serves [protected resource metadata](https://www.rfc-editor.org/rfc/rfc9728) and uses [token introspection](https://www.rfc-editor.org/rfc/rfc7662). Supply your own OAuth authorization server for login, PKCE, token exchange and revocation. Use a dedicated client registration per agent and audience, separate from any notes client.

The [binding](Sources/TelegraphMCPCore/OAuthResource.swift) is an owner-only mode 0600 JSON file. Set `agentID`, `resource` (exact origin plus `/mcp`), `issuer`, `introspectionEndpoint` (same HTTPS authority as issuer), `clientID` and `subject`. Store the resource server's Basic credentials as `resourceClientID` and `resourceClientSecret` in that private file. Restart after replacing it.

The provider must introspect access tokens and return active Bearer tokens with matching `iss`, `sub`, `client_id`, sole `aud`, future `exp` and `telegraph` scope. OAuth authenticates the caller. The iPhone still determines allowed tools. Keep hosted connector tests synthetic.

## Use delegated tools

- **Training** — Read `get_training_context` and `get_training_program`. Use `detail: true` before replacing a slot. Preview a batch with `preview_training_change`, a stable `change_id`, `base_revision` and up to 512 expanded actions. Send the same batch with its digest to `apply_training_change`. Reuse the ID for retries. Read [schemas](Sources/TelegraphMCPCore/TrainingSchemas.swift) for mixed strength and cardio.
- **Delivery** — Check `get_training_change_status` and the calendar separately. A revised decision means the user applied edits. Read the accepted calendar again. Check scheduling and completion separately. Manual pins remain protected. Optional `--cloudkit-nudge` requests a private phone wake. The phone can also process requests on its next normal wake.
- **Health** — [Reports](../../packages/BulkheadHealth/Sources/BulkheadHealth/AgentReports.swift) filter body, nutrition, journal and workout fields separately. Use `get_body_trends` for the five body metrics. Page daily summaries, journal entries, meals and workouts with `offset`. Only previously synced history is available.
- **Journal** — Add tags with write access. Editing notes, replacing tags and `remove_journal_tags` require both read and write. Habit associations also require access to the outcome.
- **Nutrition** — Use a stable meal UUID. Send each meal to Gram or the phone-enabled raw macro fallback once. Corrections and cancellations require read and write on the originating grant. Never treat a pending cancellation as deletion from Apple Health.
- **Gram targets** — Open Gram after granting access. Read `get_gram_targets`, then send a partial `set_gram_targets` with `base_revision` and a fresh `change_id`. Gram reconciles at launch, foreground or Settings dismissal. Read the change ID back to check the result.
- **Preferences** — Use `set_ballast_config` for sleep, heart rate and discovery. Only the phone changes access or sharing. `request_ballast_sync` requests a refresh at the next wake. Check `get_sync_status` for the last successful sync.

## Strength

- Grant the agent **Strength log and gyms** under Agents and enable **Share Strength Log & Gyms** in Ballast’s Agent Bridge settings. With it off, ordinary training plans remain available. Gym identities and actual sets stay private.
- Call **get_strength_context** with a search query and optional gym. Use the returned variant and station IDs in the existing preview flow. Supply a session or variant ID for history and follow the next offset. A skip has no performance. Compare planned targets with the segments and effort on the actual row.
- [Exercise fields](Sources/TelegraphMCPCore/TrainingSchemas.swift) include seconds, RIR, pair total and a progression policy. Dumbbell inventory uses individual weights. Each plate entry represents one available pair. Agent changes can prescribe work but cannot log a result. [Permission and replay tests](Tests/TelegraphMCPTests/TrainingToolsTests.swift) cover the boundary.
- For a new movement, put `custom_exercises` beside `actions` with a fresh UUID `id`, `name`, `family`, equipment `kind`, `measure` and `aliases` (an empty array is fine). Use the same ID as `variant_id` in a strength session in this batch. Strength sharing and explicit approval are required. Definitions contain no URLs or attachments.
- `sets` counts work only. Optional `warmups` each carry a `count` in reps or seconds, optional `load` in the exercise’s units and optional `rest_seconds`. For supersets, `transition_seconds` overrides rest between movements in the same round. A zero duration turns that rest off. History marks a skipped warm-up with both `skipped` and `warmup`.

## Verification

Run `swift test`, then `swift build && (cd Tests/Interop && go test -count=1)` for the [official Go SDK probe](Tests/Interop/telegraph_test.go). It uses disposable fixtures on stdio and loopback HTTP for 2025-03-26, 2025-06-18, 2025-11-25 and [2026-07-28](https://modelcontextprotocol.io/specification/2026-07-28/basic/versioning). Live provider, iCloud and Watch delivery checks remain separate.
