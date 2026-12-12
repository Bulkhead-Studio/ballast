# Security & Privacy Policy (`Bulkhead Studio`)

Every app in `bulkhead-studio/ios` follows a watertight privacy-by-architecture ("Data Not Collected") posture:

- **Zero developer servers:** Bulkhead Studio operates no backend servers, analytics pipelines, crash collectors, or user accounts.
- **Least-privilege network isolation:** Local-only apps (`Tare`, `Gram`, `Messanen`) make zero network requests. Optional outbound webhooks (`Ballast`) send data strictly to user-configured endpoints with credentials stored exclusively in iOS Keychain; optional in-app Apple Intelligence Private Cloud Compute (`Ballast`, iOS 27+) is strictly opt-in and stateless.
- **Protected health data:** HealthKit data never leaves the user's Apple devices and private iCloud account unless explicitly routed to a user-configured private webhook. Locked-screen HealthKit writes use write-only `HKHealthStore.save(...)` without querying sealed databases.
- **Zero secrets in Git:** Signing configs (`LocalSigning.xcconfig`), Apple Team IDs, device UDIDs, API keys, and personal health exports must never be committed (enforced by `scripts/check-private.sh` and `scripts/check-invariants.py`).

## Private Telegraph

[Telegraph](tools/telegraph-mcp/README.md) keeps the complete catalogue on trusted local stdio. Its optional HTTP listener accepts loopback connections only. Use a separate bearer file and process for each private client. [Serve](https://tailscale.com/docs/features/tailscale-serve) provides tailnet reachability. The Mac checks the configured origin and credential before passing requests to the status-only dispatcher.

Only the managing iPhone can grant access through the app. A grant lasts 24 hours, requires the global Telegraph switch, and authorizes only the status of that agent’s proposals. Revocation depends on iCloud propagation. Deleting the local credential blocks the next request. The host, account and iCloud container remain trusted. Anyone holding a valid token can act as that client within its grant.

Keep this endpoint off the public internet and out of hosted model connectors. Even the timing of a training decision can be private. The endpoint omits HealthKit data, prescriptions, comments, receipts and calendar details. It cannot submit or approve changes.

Report security issues privately via GitHub Security Advisories on `bulkhead-studio/ios`.
