<p align="center"><img src="../../assets/gram-banner.svg" width="820" alt="Gram — Frictionless macro-point nutrition to Apple Health, zero network" /></p>

# Gram (`apps/gram`)

Frictionless native iOS 26/27 macro-point nutrition tracker (`(P × 200) + (C × 200) + (F × 120) + (A × 200) + (X × 200)` kcal) built with `BulkheadCore`, `BulkheadUI`, Liquid Glass, SwiftData, and WidgetKit.

## Architecture

- **Apple Health kernel:** Writes daily totals directly to `DietaryEnergyConsumed`, `DietaryProtein`, `DietaryCarbohydrates`, `DietaryFatTotal`, plus optional `DietaryFiber` and `DietaryWater` via `HKMetadataKeySyncIdentifier` + monotonic `HKMetadataKeySyncVersion` ([`HealthKitNutritionSync.swift`](Gram/Services/HealthKitNutritionSync.swift)) — zero duplicate samples, lock-screen safe, and automatically readable by `tools/telegraph-mcp`.
- **Zero duplicate weight DB:** Reads `bodyMass` live from Apple Health (written by `Tare` or scales) for 10-day EMA trend charts ([`HealthKitService.swift`](Gram/Services/HealthKitService.swift)).
- **Privacy:** Zero network calls, zero network entitlements, zero telemetry ("Data Not Collected").

## Telegraph

Enable nutrition access for an agent in Ballast and open Gram. The [inbox](Gram/Services/GramInboxIngestor.swift) handles that agent’s meals and publishes point targets. Agents with nutrition read and write access can update targets by revision, including weekday assignments and training, rest and social profiles. Manual changes take precedence over an older request. Body profile fields stay local.

## Build & Test

```sh
cd apps/gram && xcodegen generate
xcodebuild -project Gram.xcodeproj -scheme Gram -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```
