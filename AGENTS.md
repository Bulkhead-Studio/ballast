# Ballast

[Ballast](apps/ballast/README.md) owns strength planning (with Hevy sync), running (via Apple WorkoutKit), recovery, nutrition, and smart scales on iPhone, plus a nutrition widget. [Ballast MCP](tools/ballast-mcp/README.md) provides one tool implementation for the embedded assistant and Mac clients. Shared logic lives in [packages/](packages/) and deployment scripts in [Drydock](infra/drydock/README.md).

## Commands

```sh
./scripts/check-invariants.py && ./scripts/check-invariants.py --self-test
./scripts/check-docs.sh && ./scripts/check-private.sh
for pkg in packages/BulkheadCore packages/BulkheadUI packages/BulkheadHealth tools/ballast-mcp; do (cd "$pkg" && swift test) || exit 1; done
./infra/drydock/deploy-wifi.sh apps/ballast Ballast --release
```

## Invariants

- **Apple Health** is the source of truth for health samples. Never duplicate them into proprietary cloud databases. Persist only details HealthKit cannot represent (such as structured set logs and supplements) in the private iCloud container, linked 1:1 through `HKMetadataKeyExternalUUID`.
- **Preserve data on upgrade.** Keep the Ballast bundle ID, private iCloud container, and existing nutrition App Group (`group.<prefix>.gram`). Open the food log in place and never reset an unreadable store. Verify upgrades on device before removing older standalone apps.
- **Privacy** requires zero third-party SDKs, analytics, studio backends, or bundled model subscriptions. Keep Scale, Nutrition, and NutritionWidget strictly zero-network. Route optional AI and webhook traffic through Ballast’s [explicit settings](SECURITY.md), enforcing grants on both discovery and execution.
- **Signing** uses [Config/Base.xcconfig](Config/Base.xcconfig) and gitignored `Config/LocalSigning.xcconfig` included last. Never commit Team IDs, identities, UDIDs, personal bundle prefixes, credentials, health exports, `.mobileprovision`, `.p12`, or `.p8` files.
- **Native apps** use Swift 6 strict concurrency, SwiftUI, `@Observable`, and iOS 26/27 Liquid Glass APIs verified in installed SDK interfaces. Use OS callbacks for Bluetooth, HealthKit, and WorkoutKit; never use polling timers.
- **Code and tests** define behavior. Keep entry module ownership headers to 3–8 lines, preserve `INVARIANT:` and `WHY:` tags, record consequential choices and rejected options in [DECISIONS.md](DECISIONS.md), and limit nested READMEs to 60 lines.
