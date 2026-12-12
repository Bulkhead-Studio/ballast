# Security & Privacy Policy (`Bulkhead Studio`)

Every app in `bulkhead-studio/ios` follows a watertight privacy-by-architecture ("Data Not Collected") posture:

- **Zero developer servers:** Bulkhead Studio operates no backend servers, analytics pipelines, crash collectors, or user accounts.
- **Least-privilege network isolation:** Local-only apps (`Tare`, `Gram`, `Messanen`) make zero network requests. Optional outbound webhooks (`Ballast`) send data strictly to user-configured endpoints with credentials stored exclusively in iOS Keychain; optional in-app Apple Intelligence Private Cloud Compute (`Ballast`, iOS 27+) is strictly opt-in and stateless.
- **Protected health data:** HealthKit data never leaves the user's Apple devices and private iCloud account unless explicitly routed to a user-configured private webhook. Locked-screen HealthKit writes use write-only `HKHealthStore.save(...)` without querying sealed databases.
- **Zero secrets in Git:** Signing configs (`LocalSigning.xcconfig`), Apple Team IDs, device UDIDs, API keys, and personal health exports must never be committed (enforced by `scripts/check-private.sh` and `scripts/check-invariants.py`).

## Private Telegraph

[Telegraph](tools/telegraph-mcp/README.md) runs one Mac worker per client. The managing iPhone grants individual data categories and commands until the selected expiry or revocation. Both stdio and HTTP recheck the [same policy](tools/telegraph-mcp/Sources/TelegraphMCPCore/ToolAccess.swift) for discovery and invocation. Permission changes invalidate queued grant-bound requests when the writing app checks them. Calendar transfer clears the grants. The global switch pauses access. Turning it back on restores unexpired grants.

Private HTTP binds only to loopback. [Serve](https://tailscale.com/docs/features/tailscale-serve) can provide private HTTPS. Each worker requires a dedicated bearer file or [OAuth binding](tools/telegraph-mcp/Sources/TelegraphMCPCore/OAuthResource.swift). Introspection sends the access token to the configured authorization server, without tool arguments or results. A notes grant carries no Telegraph rights. Change Status Access remains a separate 24-hour permission to check existing proposals.

The Mac account, launcher, iCloud container and client remain trusted. Anyone holding the credential can act within the grant. Stop the process or remove its local credential file for immediate cutoff of new HTTP requests. Revoking on the phone depends on iCloud propagation. Already returned results cannot be recalled. Recent Actions retains up to 24 command names, timestamps and opaque IDs per grant in the private container. It omits tool inputs, outputs and reads.

Only use personal health data with local processing on your own Apple devices. A local client can still send results to a cloud model. Keep real endpoints off the public internet and out of hosted connectors. The operator must verify the client and its processing destination. Test other clients against isolated synthetic containers only.

Before App Store distribution, review the existing app-managed health snapshots against [App Review Guidelines 5.1.3](https://developer.apple.com/app-store/review/guidelines/#health-and-health-research). Any third-party disclosure requires a separate decision under [Apple’s HealthKit privacy requirements](https://developer.apple.com/documentation/healthkit/protecting-user-privacy) and the explicit consent rules in section 5.1.2.

Report security issues privately via GitHub Security Advisories on `bulkhead-studio/ios`.
