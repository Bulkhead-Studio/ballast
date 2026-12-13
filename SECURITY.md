# Security and privacy

Bulkhead Studio operates no app backend, user accounts, analytics pipeline or crash collector. Ballast can share data through Apple services, a chosen assistant, a trusted Mac client or a webhook. Each connection has its own controls. [Messanen](apps/messanen/README.md) filters messages on device.

## Storage and access

- Apple Health holds authorized measurements and workouts. On iPhone, Ballast keeps Health mirrors (`workouts/`, `daily/`, `derived/`, `medications/`) in a rebuildable device-local cache and stores only Ballast-owned training semantics (`config/`, `training/`, workout supplements, `journal/`, `inbox/`) in the [private iCloud container](packages/BulkheadHealth/Sources/BulkheadHealth/ContainerFileStore.swift). Apple Health deletions purge matching cached workouts before the sync anchor advances. Mirroring Health snapshots into iCloud for a paired Mac client requires turning on **Settings → AI → External agents → Mirror Health to Mac** (off by default); turning it off purges mirrored Health files from iCloud. Medication access is separate. Check **Settings → Automations and diagnostics** before relying on Mac sync.
- The [food log](apps/ballast/Nutrition/NutritionRootView.swift) lives in the local App Group shared with the widget. Health export, agent meal requests and target changes are separate paths. [Scale](apps/ballast/Scale/) pairs over Bluetooth and keeps held readings and settings on the phone.
- Changing [features](packages/BulkheadHealth/Sources/BulkheadHealth/BallastFeatures.swift) narrows available tools and keeps saved history. Review Health permissions separately in Apple Health.

## Assistant providers

**AI** starts off. Turning it off stops the in-app assistant and external agent access once the change reaches each device. Re-enabling a connection can restore unexpired grants. Revoke a grant to remove it. Webhooks have their own switch. The [assistant](apps/ballast/Sources/AI/AssistantSession.swift) reports provider errors without switching providers.

| Selection | Where requests go |
|---|---|
| On-Device Only | Apple’s local model must be available on the device. |
| Apple Private Cloud Compute | Apple processes requests remotely. Ballast checks for iOS 27 or later, model availability and remaining quota. |
| ChatGPT | OpenAI receives the prompt and permitted tool results. This may include typed meal descriptions, programme details and shared exercise logs. Eligible requests can use the connected account’s plan or credits. |

The default build ships without bundled ChatGPT credentials. [Sign-in](apps/ballast/Sources/AI/ChatGPTSignIn.swift) defaults to OpenAI’s open-source dynamic registration (`dynamic_agent_client`, an ephemeral `127.0.0.1` loopback listener that dismisses the browser without placing tokens in `ballast://`, and a device-local opaque `ext_agent_host_id` in Keychain), or uses an approved pre-registered public client and associated HTTPS callback when configured at build time. The [client](apps/ballast/Sources/AI/ChatGPTClient.swift) verifies RS256 OpenID identity claims, requires direct plan access (`chatgpt.tokens.use.direct`) and a usable model on `https://api.openai.com/v1`, and stores account tokens in Keychain. Use **Disconnect ChatGPT** to revoke and remove local credentials.

[Assistant permissions](tools/ballast-mcp/Sources/BallastMCPCore/EmbeddedAgent.swift) limit tool access. ChatGPT has a further restriction to programme and strength tools. Meal estimation has no tools. **Review my programme** is a separate opt-in that uses read-only access with the selected provider while Ballast is active.

## Ballast MCP

The managing iPhone grants each client specific reads and actions until expiry or revocation. The [tool policy](tools/ballast-mcp/Sources/BallastMCPCore/ToolAccess.swift) checks both discovery and invocation. Allowed writes can run automatically. New exercise definitions always require review. Editing a grant invalidates pending commands tied to its old ID when Ballast checks them. [Recent Actions](packages/BulkheadHealth/Sources/BulkheadHealth/AgentActivity.swift) retains up to 24 command names, timestamps and opaque IDs per grant. It omits reads and payloads.

[Mac setup](tools/ballast-mcp/README.md) uses a separate worker per client. Private HTTP binds to loopback and requires a dedicated credential or OAuth binding. Token introspection sends the access token to the configured authorization server. Tool arguments and results stay out of that exchange. Anyone with the credential can act within the grant.

Trust the Mac account, launcher, container and client. A local client can forward results to a remote model. Use local processing on your own Apple devices for personal Health data. Keep real endpoints off the public internet and hosted connectors. Test other clients with isolated synthetic data. To cut off new requests immediately, stop the worker. Phone revocation depends on iCloud sync and cannot recall results already returned.

## Webhooks

Configure an HTTPS receiver you control under **Settings → Automations and diagnostics**. Ballast stores the endpoint and authentication secret in Keychain. **Test Ping** sends `ballast.ping`. Choose the payload before enabling delivery.

- **Workout finished** sends [`workout.finished`](packages/BulkheadHealth/Sources/BulkheadHealth/WorkoutFinish.swift) for new lifts and runs after opt-in. The event identifies the workout, optional planned session, sport and completion time. It excludes sets, routes and vitals.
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

Report security issues privately through GitHub Security Advisories for `bulkhead-studio/ios`. Use synthetic examples and remove identifying data.
