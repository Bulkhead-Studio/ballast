# Security and privacy

Bulkhead Studio runs no backend, account service, analytics pipeline or crash collector. Gram, GramWidget and Tare have no network client. Ballast can share data through your private Apple account, a Mac MCP client and an optional HTTPS receiver.

## Storage and access

- Apple Health holds measurements and workouts. Ballast uses a rebuildable local Health cache and keeps the training calendar, agent permissions and requests in its [private iCloud container](packages/BulkheadHealth/Sources/BulkheadHealth/ContainerFileStore.swift). Earlier supplemental records stay there. Review each app’s Health permissions in Apple Health.
- [Gram](apps/gram/README.md) and its widget use the existing local nutrition App Group. Ballast retains that entitlement for continuity during the upgrade. Gram alone manages the food log and optional dietary export.
- [Tare](apps/tare/README.md) communicates with the scale over Bluetooth. A dedicated [device-only Keychain group](packages/BulkheadCore/Sources/BulkheadCore/TareHandoff.swift) transfers selected settings and held readings from Ballast to Tare. Health permissions and pending write or deletion requests stay with their original app.

## Ballast MCP

MCP starts off. Pairing uses your private iCloud container for public keys and a short confirmation code derived on both devices. Approved Health snapshots travel [directly over the local network](packages/BulkheadHealth/Sources/BulkheadHealth/RippleLinkTransport.swift). The Mac uses a [locally encrypted snapshot](packages/BulkheadHealth/Sources/BulkheadHealth/RippleSnapshot.swift) for up to seven days after the last successful read. **Agent access** controls each named client’s reads, ability to schedule workouts and private HTTP use. The [tool policy](tools/ballast-mcp/Sources/BallastMCPCore/ToolAccess.swift) checks permissions on discovery and execution. An agent ID alone grants no access. Clients that previously had access to a subset of sports need a new grant to read all recorded workouts.

Authorized changes apply automatically unless **Require approval for changes** is on. Review requests and eligible undo actions on the managing iPhone. [Recent activity](packages/BulkheadHealth/Sources/BulkheadHealth/AgentActivity.swift) keeps up to 24 command names, timestamps and opaque IDs per client. It omits reads and payloads.

Turning off MCP stops new transfers. When the Mac receives the change through iCloud, it withdraws access and removes its cached snapshot. Individual grant changes also take effect when received. Pause or quit Ballast on the Mac for immediate cutoff. An agent may already have forwarded results to its model provider. Trust the Mac account, launcher and client, and use synthetic data for testing.

[Mac setup](tools/ballast-mcp/README.md) uses one worker per client. Private HTTP binds to loopback and requires a dedicated bearer token or OAuth binding. Token introspection sends the token to the configured authorization server without tool arguments or results. Anyone with the credential can act within the grant. Keep real endpoints private.

## After a run

**Workout notifications** offers a paired Mac first. You must opt in separately on the Mac with an eligible read-only agent. A new run can start a local CLI and send duration, distance and pace to the client’s model provider. Check provider history and pricing before enabling. [Run review](apps/ballast-mac/Sources/AfterRun.swift) skips old runs and repeated deliveries. Pausing cancels queued work. Data already sent cannot be recalled.

## Advanced HTTPS webhooks

**Settings → Workout notifications → Advanced → HTTPS webhooks** stores the endpoint and authentication secret in Keychain. The upgrade pauses existing deliveries because the selection of Health categories changed. Review the payload, enable delivery and save to resume. **Test Ping** sends `ballast.ping`.

- **Workout finished** sends [`workout.finished`](packages/BulkheadHealth/Sources/BulkheadHealth/WorkoutFinish.swift) for new runs after opt-in. It includes the workout ID, sport, completion time and optional session ID and title. It excludes vitals, GPS routes and raw Health samples.
- **Full Health deltas** sends workout records across sports and daily summaries through `workout.synced` and `daily.updated`. This can include sensitive recovery and dietary totals.

The [dispatcher](packages/BulkheadHealth/Sources/BulkheadHealth/WebhookDispatcher.swift) queues failed deliveries locally and retries due events with backoff. The default queue holds 200 deliveries with up to eight attempts each. Receivers should deduplicate `Idempotency-Key` and return a 2xx response. **Flush** retries due items. Changing the endpoint or event mode clears pending deliveries.

### Workout finished event

The following run is synthetic.

```json
{
  "schemaVersion": 1,
  "vessel": "ballast",
  "event": "workout.finished",
  "deliveryID": "00000000-0000-4000-8000-000000000001",
  "timestamp": "2026-12-12T13:20:00Z",
  "finish": {
    "id": "00000000-0000-4000-8000-000000000001",
    "sport": "run",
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
