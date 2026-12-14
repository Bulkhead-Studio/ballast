# Security and privacy

Bulkhead Studio operates no app backend, user accounts, analytics pipeline, or crash collector. Ballast can share data through Apple services, an opt-in direct Hevy API connection, a trusted Mac MCP client, or a user-configured webhook; each connection has its own explicit controls.

## Storage and access

- Apple Health holds authorized measurements, workouts, and medications. On iPhone, Ballast keeps Health mirrors (`workouts/`, `daily/`, `derived/`, `medications/`) in a rebuildable device-local cache and stores only Ballast-owned training semantics (`config/`, `training/`, workout supplements, `conditions/`, `journal/`, `inbox/`) in the [private iCloud container](packages/BulkheadHealth/Sources/BulkheadHealth/ContainerFileStore.swift). Apple Health deletions purge matching cached workouts before the sync anchor advances; revoking HealthKit medication access purges cached and mirrored medication snapshots on the next sync. Turning on **Settings → Ballast MCP** mirrors Health snapshots into your private iCloud container for a paired Mac client; turning it off purges mirrored Health files from iCloud. Check **Settings → Advanced & Diagnostics** before relying on Mac sync.
- The [food log](apps/ballast/Nutrition/NutritionRootView.swift) lives in the local App Group shared with the widget. Health export, agent meal requests and target changes are separate paths. [Scale](apps/ballast/Scale/) pairs over Bluetooth and keeps held readings and settings on the phone.
- Changing [features](packages/BulkheadHealth/Sources/BulkheadHealth/BallastFeatures.swift) narrows available tools and keeps saved history. Review Health permissions separately in Apple Health.

## External AI and Ballast MCP

**Ballast MCP** starts off. Turning it on enables external MCP clients over your private iCloud container (and optional Tailscale Streamable HTTP worker) for the features currently enabled in Ballast. In-app ChatGPT sign-in is disabled in the UI so AI coaching stays external through MCP; the underlying [tool policy](tools/ballast-mcp/Sources/BallastMCPCore/ToolAccess.swift) enforces feature scopes and capability checks on both discovery and invocation.

By default, external program changes (including custom exercise definitions) auto-apply with Undo on the managing iPhone; toggle **Require approval for changes** in **Settings** if you want manual proposal review. Turning **Ballast MCP** off immediately blocks new tool calls once the updated config reaches the Mac via iCloud sync and purges mirrored Health snapshots. [Recent Actions](packages/BulkheadHealth/Sources/BulkheadHealth/AgentActivity.swift) retains up to 24 command names, timestamps and opaque IDs per client and omits reads and payloads.

[Mac setup](tools/ballast-mcp/README.md) uses a separate worker per client. Private HTTP binds to loopback (`127.0.0.1`) for Tailscale Serve and requires a dedicated bearer token or OAuth binding. Token introspection sends the access token to the configured authorization server; tool arguments and results stay out of that exchange. Anyone with the credential can act within the grant.

Trust the Mac account, launcher, container and client. A local client can forward results to a remote model. Use local processing on your own Apple devices for personal Health data. Keep real endpoints off the public internet and hosted connectors. Test other clients with isolated synthetic data. To cut off new requests immediately, stop the worker. Phone revocation propagates over iCloud sync and cannot recall results already returned.

## Hevy integration (opt-in)

Connecting [Hevy](packages/BulkheadHealth/Sources/BulkheadHealth/HevyClient.swift) is strictly optional and starts off. Your Hevy Pro API key is stored exclusively in the iPhone Keychain (never in `UserDefaults`, iCloud, logs, or Mac `ballast-mcp`). Ballast communicates directly over HTTPS to `api.hevyapp.com/v1` with zero proxy server, writes planned strength routines only inside a dedicated **Ballast** folder (never modifying routines outside it), and saves synced set-by-set workout history into Ballast’s private iCloud semantic container so Mac `ballast-mcp` can read strength volume without holding a Hevy credential.

## Webhooks

Configure an HTTPS receiver you control under **Settings → Post-Workout AI Wake**. Ballast stores the endpoint and authentication secret in Keychain. **Test Ping** sends `ballast.ping`. Choose the payload before enabling delivery.

- **Workout finished** sends [`workout.finished`](packages/BulkheadHealth/Sources/BulkheadHealth/WorkoutFinish.swift) for new lifts and runs after opt-in. The event identifies the workout, optional planned session, sport, completion time, and optional Hevy summary counts (working sets, tonnage). It excludes vitals, GPS routes, and raw Health samples.
- **Full Health deltas** shares workout records and daily summaries through `workout.synced` and `daily.updated`. This mode can disclose sensitive Health fields to the receiver.

The [dispatcher](packages/BulkheadHealth/Sources/BulkheadHealth/WebhookDispatcher.swift) queues failed deliveries locally and retries due events with backoff. The default queue holds 200 deliveries with up to eight attempts each. Receivers should deduplicate `Idempotency-Key` and return a 2xx response. **Flush** retries due items. Changing the endpoint or event mode clears pending deliveries.

### Workout finished event

The following lift is synthetic.

```json
{
  "schemaVersion": 1,
  "vessel": "ballast",
  "event": "workout.finished",
  "deliveryID": "00000000-0000-4000-8000-000000000001",
  "timestamp": "2026-12-12T13:20:00Z",
  "finish": {
    "id": "00000000-0000-4000-8000-000000000001",
    "sport": "strength",
    "finishedAt": "2026-12-12T13:20:00Z",
    "sessionID": "00000000-0000-4000-8000-000000000002"
  }
}
```

## Distribution

Keep signing identities, credentials, device identifiers and health exports out of Git and public logs. Run [the privacy checks](scripts/check-private.sh) before submitting changes.

Before App Store distribution, review app-managed health snapshots and third-party disclosures against [App Review Guidelines 5.1](https://developer.apple.com/app-store/review/guidelines/#privacy) and [HealthKit privacy guidance](https://developer.apple.com/documentation/healthkit/protecting-user-privacy).

## Reporting

Report security issues privately through GitHub Security Advisories for `Bulkhead-Studio/ballast`. Use synthetic examples and remove identifying data.
