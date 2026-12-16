# Ballast MCP

[Ballast](../../apps/ballast/README.md) sends permitted Health snapshots directly to [Ballast for Mac](../../apps/ballast-mac/README.md). Private iCloud syncs the workout calendar, grants and requests. The [same permissions](Sources/BallastMCPCore/ToolAccess.swift) control tool discovery and execution over stdio and private HTTP.

## Pair a Mac agent

1. In Ballast on the managing iPhone, authorize the Apple Health data you want to share. Tap the MCP status under **Ballast** to open **Agent access** and enable **Ballast MCP**.
2. Choose **Add agent** and enter the exact ID your Mac uses. For an existing `--agent-id coach` client, use `coach`. Edit the existing entry if listed. Choose permissions and save. New clients start read-only. Scheduling needs **Schedule workouts** and iPhone authorization for WorkoutKit. Enable **Require approval for changes** to review requests before they apply.
3. Pair the Mac and connect your client from **Agent access → Connect an agent**. For manual stdio setup, use the executable below with arguments `["--agent-id", "coach"]`. Give each client its own grant.
4. Keep Ballast running in the menu bar. Refresh the client’s tools after pairing and the first sync. For an empty list, check Pause, the ID, grant, expiry and iCloud account. [Check where your client processes health data](../../SECURITY.md).

Upgrades preserve existing explicit grants within their previous limits. An older global switch alone gives no access. Re-enable **Recorded workouts** explicitly if the old permission covered only some sports. A changed grant invalidates previous previews and pending edits. Revocation reaches the Mac through iCloud. Pause Ballast on the Mac for immediate cutoff.

## Private Streamable HTTP

Enable **Private HTTP** for this agent on iPhone to serve Streamable HTTP over loopback or Tailscale Serve. Use a private directory outside Git and iCloud. For a private Tailscale endpoint, set `MAC_DNS` to the Mac’s full tailnet DNS name. Issue the token once at an unused path.

```sh
bin=/Applications/Ballast.app/Contents/MacOS/ballast-mcp
dir="$HOME/.config/ballast-mcp"
mkdir -p -m 700 "$dir"
"$bin" --agent-id coach --issue-token "$dir/coach"
"$bin" --agent-id coach --token-file "$dir/coach" --http 127.0.0.1:8787 \
  --origin "https://${MAC_DNS:?Set the Mac DNS name}:9463"
```

Check existing mappings and tailnet permissions. Run [Tailscale Serve](https://tailscale.com/docs/reference/tailscale-cli/serve) in the foreground with `tailscale serve --https=9463 http://127.0.0.1:8787`. Keep Funnel off. Set the client URL to `https://<Mac DNS name>:9463/mcp` and load the bearer from its credential store. For direct loopback tests, omit `--origin` and connect to `http://127.0.0.1:8787/mcp`.

### Optional OAuth

Use `--oauth-file <file>` in place of `--token-file`, with a pinned HTTPS origin. Supply your own authorization server for sign-in, PKCE, token exchange and revocation. Register a dedicated client for each agent and audience.

Keep the [binding](Sources/BallastMCPCore/OAuthResource.swift) in an owner-only mode 0600 JSON file. Set `agentID`, `resource` (exact origin plus `/mcp`), `issuer`, `introspectionEndpoint` (same HTTPS authority as issuer), `clientID`, `subject`, `resourceClientID` and `resourceClientSecret`. Restart after replacing it.

[Token introspection](https://www.rfc-editor.org/rfc/rfc7662) must return an active Bearer token with matching `iss`, `sub`, `client_id`, sole `aud`, future `exp` and the `ballast-mcp` scope. The iPhone still controls the available tools.

## Read Apple Health

- Use [`read_health`](Sources/BallastMCPCore/HealthSchemas.swift) with a permitted view. Daily summaries support individual metrics and preceding baselines. Other views return a timeline, recovery drivers, trends, body measurements or explicitly requested medications. See [examples](../../apps/ballast-mac/Resources/AgentSkills/ballast/SKILL.md).
- Use `get_workouts` for recorded sports including strength, or pass a workout automation’s `finish.id` as `execution_id`. Hevy owns strength programming and sets. Ballast shares only the associated Health workout.
- Use `request_ballast_sync` with a stable `change_id` for a refresh on the phone’s next wake. Check `get_sync_status` for snapshot availability and the last successful read. Set `include_config` for preferences.

## Schedule Apple Watch workouts

- `read_training` provides context, accepted sessions and delivery (program), Watch plans including queued requests (pending), or the caller’s phone decision (status).
- For one workout or a program, use `preview_training_change` with a stable `change_id`, current `base_revision` and [actions](Sources/BallastMCPCore/TrainingSchemas.swift). Only timed slots sync to Watch.
- Submit only the returned `draft_id` to `apply_training_change`. [Drafts](Sources/BallastMCPCore/TrainingDrafts.swift) expire within ten minutes. Check the original `change_id` after a restart or lost response. Verify the phone’s decision and Watch delivery separately.

## Verification

Run `swift test`, then `swift build && (cd Tests/Interop && go test -count=1)` for the [Go SDK probe](Tests/Interop/ballast_mcp_test.go). It uses synthetic containers on stdio and loopback HTTP. Provider access, iCloud propagation and Watch delivery require separate checks.
