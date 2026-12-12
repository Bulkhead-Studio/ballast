# Bulkhead Studio iOS

[Ballast](apps/ballast/README.md) owns training, recovery, nutrition and smart scales on iPhone, with a Watch companion and nutrition widget. [Ballast MCP](tools/ballast-mcp/README.md) provides one tool implementation for the embedded assistant and Mac clients. [Messanen](apps/messanen/README.md) remains a separate app. Use the [shared packages](packages/) and [Drydock](infra/drydock/README.md).

## Commands

```sh
./scripts/check-invariants.py && ./scripts/check-invariants.py --self-test
./scripts/check-docs.sh && ./scripts/check-private.sh
for pkg in packages/BulkheadCore packages/BulkheadUI packages/BulkheadHealth tools/ballast-mcp; do (cd "$pkg" && swift test) || exit 1; done
./infra/drydock/deploy-wifi.sh apps/ballast Ballast --release
```

## Studio invariants

- **Apple Health** is the source of truth for health samples. Never duplicate them into proprietary cloud databases. Persist only details HealthKit cannot represent, such as structured set logs, in the private iCloud container. Link recorded workouts 1:1 through `HKMetadataKeyExternalUUID`.
- **Preserve data on upgrade.** Keep the Ballast bundle, iCloud container and existing nutrition App Group. Open the food log in place. Never reset an unreadable store. Verify the upgrade on device before removing any previous app.
- **Privacy** requires zero third-party SDKs, analytics, studio backends or bundled model subscriptions. Keep Messanen, Scale, Nutrition and NutritionWidget free of network calls. Route optional AI and webhook traffic through Ballast’s [explicit settings](SECURITY.md). Apply grants at tool discovery and execution.
- **Signing** uses `Config/Base.xcconfig` and gitignored `Config/LocalSigning.xcconfig`. Never commit Team IDs, identities, UDIDs, personal bundle prefixes, credentials, health exports, `.mobileprovision`, `.p12` or `.p8` files.
- **Native apps** use Swift 6 strict concurrency, SwiftUI, `@Observable` and iOS 26/27 Liquid Glass APIs verified in installed SDK interfaces. Use OS callbacks for Bluetooth, HealthKit and WorkoutKit. Never use polling timers.
- **Code and tests** define behavior. Keep entry module ownership headers to 3–8 lines, preserve `INVARIANT:` and `WHY:` tags, record consequential choices and rejected options in [DECISIONS.md](DECISIONS.md) and limit nested READMEs to 60 lines.
