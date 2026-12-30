# Ballast

[Ballast](apps/ballast/README.md) connects Apple Health and WorkoutKit to [Mac agents](tools/ballast-mcp/README.md) through [Ballast for Mac](apps/ballast-mac/README.md). [Gram](apps/gram/README.md) owns the food log and widget. [Tare](apps/tare/README.md) owns Bluetooth scales. Shared Swift packages live in [packages/](packages/). See [Drydock](infra/drydock/README.md) for upgrade order.

## Commands

```sh
./scripts/verify.sh                    # invariants, self-test, private, 4 SwiftPM suites (--sim adds iOS Simulator)
./infra/drydock/deploy-wifi.sh apps/gram Gram --release
./infra/drydock/deploy-wifi.sh apps/ballast Ballast --release
./infra/drydock/deploy-wifi.sh apps/tare Tare --release
```

## Invariants

- **Apple Health** is the source of truth for health samples. Never duplicate them into proprietary cloud databases. Persist only details HealthKit cannot represent (such as structured set logs and supplements) in the private iCloud container, linked 1:1 through `HKMetadataKeyExternalUUID`.
- **Preserve data on upgrade.** Keep the four iOS bundle IDs and Mac bundle ID, Ballast’s private iCloud container, and the existing nutrition App Group (`group.<prefix>.gram`). Open the food log in place and never reset an unreadable store. Use the device-only Tare handoff for scale settings and held readings. Verify upgrades in place on device.
- **Privacy** requires zero third-party SDKs, analytics, studio backends, or bundled model subscriptions. Keep Gram, GramWidget and Tare strictly zero-network. Route MCP and optional webhook access through Ballast’s [explicit settings](SECURITY.md), enforcing grants on both discovery and execution.
- **Signing** uses [Config/Base.xcconfig](Config/Base.xcconfig) and gitignored `Config/LocalSigning.xcconfig` included last. Never commit Team IDs, identities, UDIDs, personal bundle prefixes, credentials, health exports, `.mobileprovision`, `.p12`, or `.p8` files.
- **macOS & signing:** Build, test, and sign Apple targets on macOS with Xcode (signed deploys require an unlocked GUI Keychain session).
- **Methodology (BPINP):** Follow BPINP (Best Part Is No Part) — keep changes clean and minimal, and research SOTA / existing solutions outside the repo before reinventing the wheel.
- **Git:** Work directly on `main` with linear commits (no feature branches, worktrees, or PRs); run the fast gate before pushing.
- **Native apps** use Swift 6 strict concurrency, SwiftUI, `@Observable`, and iOS 26/27 Liquid Glass APIs verified in installed SDK interfaces (see [.agents/skills/ios-native-craft/SKILL.md](.agents/skills/ios-native-craft/SKILL.md)). Use OS callbacks for Bluetooth, HealthKit, and WorkoutKit; never use polling timers.
- **Code and tests** define behavior. Keep entry module ownership headers to 3–8 lines, preserve `INVARIANT:` and `WHY:` tags, record consequential choices and rejected options in [DECISIONS.md](DECISIONS.md), and limit nested READMEs to 60 lines.
