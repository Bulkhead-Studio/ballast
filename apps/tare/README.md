<p align="center"><img src="../../assets/tare-banner.svg" width="820" alt="Tare — BLE smart scales to Apple Health, zero network" /></p>

# Tare (`apps/tare`)

Native iOS 26/27 Liquid Glass Bluetooth scale bridge that syncs generic BLE body-composition scales straight into **Apple Health** at ~0% idle battery — zero accounts, zero network calls, zero vendor apps (**Data Not Collected**).

*Tare is not a health app — that's what Apple Health is for.* Tare writes and charts native Apple Health Body Measurements (Weight, Body Fat %, Lean Mass, BMI, Waist Circumference, Height) and seamlessly reads your existing Apple Health history from any prior scale app.

## Architecture
- **Entry & restoration:** [`Sources/TareApp.swift`](Sources/TareApp.swift) + [`Sources/Scale/ScaleEngine.swift`](Sources/Scale/ScaleEngine.swift) hand persistent pending `connect()` to `bluetoothd` via CoreBluetooth state restoration (`bluetooth-central`).
- **Scale drivers, guard & BIA:** [`Sources/Scale/ScaleDriver.swift`](Sources/Scale/ScaleDriver.swift) + [`Sources/Scale/QNScaleDriver.swift`](Sources/Scale/QNScaleDriver.swift) (Qingniu / Yolanda Type 1 `FFE0` & Type 2 `FFF0`, barefoot `>= 200 Ω` guard, on-device OLS baseline learning) + [`Sources/Scale/SmartBodyFat.swift`](Sources/Scale/SmartBodyFat.swift) (U.S. Navy + Apple Health RFM tape-anchored BIA) + [`Sources/Scale/WeighInGuard.swift`](Sources/Scale/WeighInGuard.swift) (3-zone locked-screen-safe guard: Weight + Impedance `Ω` + adaptive BLE RSSI, `>10%` silent ignore, 48 h hold expiry, and `Not Me · Remove` with deferred HealthKit deletion when locked).
- [HealthRepository](Sources/Health/HealthRepository.swift) owns Apple Health reads, writes and deletion. [BulkheadSignals](../../packages/BulkheadCore/Sources/BulkheadSignals) joins the archive and computes trends. Tare owns [presentation](Sources/Health/MetricTrendEngine.swift) and [goal progress](Sources/Health/WeightGoal.swift).
- **UI & Bulkhead Kits:** [`Sources/UI/ContentView.swift`](Sources/UI/ContentView.swift) (3-tab Liquid Glass `Scale` · `Trends` · `History` + Glance Strip), [`Sources/UI/MetricTrendsSheet.swift`](Sources/UI/MetricTrendsSheet.swift), [`Sources/UI/GoalEditorSheet.swift`](Sources/UI/GoalEditorSheet.swift), [`Sources/UI/HeldWeighInsSheet.swift`](Sources/UI/HeldWeighInsSheet.swift), [`Sources/UI/LogMeasurementSheet.swift`](Sources/UI/LogMeasurementSheet.swift), [`Sources/UI/HistorySheet.swift`](Sources/UI/HistorySheet.swift), [`Sources/UI/SettingsSheet.swift`](Sources/UI/SettingsSheet.swift) consuming [`BulkheadCore`](../../packages/BulkheadCore/) and [`BulkheadUI`](../../packages/BulkheadUI/).
- **Tests & decisions:** [`Tests/TareTests/`](Tests/TareTests/) and [`DECISIONS.md`](DECISIONS.md).

## Build, Test & Wi-Fi Deploy
Copy [`Config/LocalSigning.xcconfig.example`](../../Config/LocalSigning.xcconfig.example) to gitignored `Config/LocalSigning.xcconfig`, then run from the repo root:

```sh
./infra/drydock/deploy-wifi.sh apps/tare Tare
```

For local XcodeGen + unit tests:

```sh
(cd apps/tare && xcodegen generate)
xcodebuild test -project apps/tare/Tare.xcodeproj -scheme Tare \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro'
```
