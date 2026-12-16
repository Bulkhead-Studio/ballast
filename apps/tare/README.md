# Tare

Tare connects compatible Qingniu and Yolanda Bluetooth scales directly to Apple Health. It works offline and has no account or cloud container.

- **Scale** shows live weight on the dial. Tap the dial or the strip below it to open weight trends. Tap a body measurement to open its chart. Use **+** for manual entries. For pairing, disconnect other scale apps first, allow Bluetooth, choose Health categories and step on the scale.
- **Trends** compares weight, body fat, lean mass, BMI and waist. Set goals and adjust outlier handling in Settings. Open a specific view with `tare://trends/weight`, `bodyfat`, `leanmass`, `bmi` or `waist` after the same prefix.
- **History** opens held weigh-ins for review. Confirm a reading to write it to Health or choose **Not Me**. Tare can only delete Health records it wrote.

## Returning from Ballast

Update and open Ballast once, then open Tare. A [device-only Keychain transfer](../../packages/BulkheadCore/Sources/BulkheadCore/TareHandoff.swift) carries pairing, calibration, profile, goal, guard settings, baseline, trend preferences, recent reading details for duplicate detection and held readings.

Existing Tare preferences and pairings take precedence. Tare combines held readings by ID and retains its normal expiration rules. When the queue is full, review pending readings and reopen Tare. Pending Health writes, deletion requests and undo receipts stay with their original app.

Review Health and Bluetooth permissions separately. Pair again if the previous scale cannot be found. Older measurements from Ballast remain in Health under their original source.

## Build and verify

Run from the repository root.

```sh
(cd apps/tare && xcodegen generate)
xcodebuild test -project apps/tare/Tare.xcodeproj -scheme Tare \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro'
./infra/drydock/deploy-wifi.sh apps/tare Tare --release
```

[App entry](Sources/TareApp.swift) · [Migration](Sources/TareMigration.swift) · [Bluetooth](Sources/Bluetooth/ScaleEngine.swift) · [Health ownership](Sources/Health/HealthRepository.swift) · [Tests](Tests/TareTests/)
