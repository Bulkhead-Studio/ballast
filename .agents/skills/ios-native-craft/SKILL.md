---
name: ios-native-craft
description: "Build and ship native Swift/SwiftUI iOS & watchOS apps (monorepo packages/, apps/, Config/Base.xcconfig): iOS 26/27 Liquid Glass, Dynamic Island, Widgets, Control Center, App Intents, Apple Watch, Apple Health kernel, zero-telemetry privacy, 0%-idle OS handoffs, xcodegen, and Wi-Fi devicectl -> TestFlight -> App Store."
---

# Native iOS & watchOS Craft

Build Apple-native apps that feel unmistakably like first-party iOS—sharper, faster, and strictly private. Default to the latest installed Apple SDK capabilities, 0%-idle OS handoffs, and rapid on-device Wi-Fi iteration.

## 1. Pure Native, Apple Health Kernel & Zero Data Collection
- **First-party Apple stack only:** Swift + SwiftUI + Apple frameworks (`Observation`, `SwiftData`, `HealthKit`, `WorkoutKit`, `CoreBluetooth`, `ActivityKit`, `WidgetKit`, `WatchConnectivity`, `AppIntents`, `UserNotifications`). No React Native, Flutter, Capacitor, WebView shells, third-party analytics, ad SDKs, crash telemetry, or tracking pixels.
- **Apple Health is the kernel:** Never duplicate Apple Health into proprietary cloud DBs; link structured data Apple Health cannot store natively (e.g., strength sets) 1:1 via `HKMetadataKeyExternalUUID`.
- **Watertight privacy ("Data Not Collected"):** Zero developer servers, zero analytics, zero built-in LLM wrappers/subscriptions. Local-only apps make **zero network calls**—omit network entitlements and `NSAppTransportSecurity` exceptions, require no account/login unless an external API strictly demands auth, and target App Store Connect's **"Data Not Collected"** label.
- **Agentic-first via open MCP + private webhooks:** Integrate external LLMs/harnesses via a signed local Mac companion MCP worker or Keychain-authenticated user webhooks—never bundle vendor AI backends.
- **Explicit usage strings:** Every `NS*UsageDescription` states the exact local purpose concisely.

## 2. Apple Monorepo Conventions
- **Standalone Apple monorepo layout:** Consolidate standalone native apps and shared local Swift 6 SPM kits in one repo (zero cross-repo SPM tag churn; independent App Store `.ipa` targets):
  - `packages/` (`SharedCore`, `SharedUI`, `SharedHealth`) — local path SPM deps.
  - `apps/<app>/` (`project.yml`, `Sources/`, `README.md`) — standalone iOS/watchOS apps consuming `../../Config/Base.xcconfig`.
  - `tools/` — shared companion tool sources (e.g., local MCP workers bundled inside signed macOS companions).
  - `infra/` — shared XcodeGen + Wi-Fi `devicectl` + TestFlight pipeline script (`./infra/deploy-wifi.sh <app-dir> <scheme> [bundle-id] [--release] [--console] [--replace-duplicate]`).
  - `Config/Base.xcconfig` — shared Swift 6 / deployment / strict-concurrency defaults with `#include? "LocalSigning.xcconfig"` placed **last** (after any default `*_BUNDLE_ID_PREFIX` so local overrides win, while staying optional for CI/fresh clones), paired with gitignored `Config/LocalSigning.xcconfig` (`Config/LocalSigning.xcconfig.example` template only).
- **Repo boundary:** Full-stack or multi-language appliances with tightly coupled daemons or incompatible licenses (e.g., GPL-3.0 + Rust daemon + companion iOS app) stay in their own repository—never merge them into a pure Apple monorepo.

## 3. Visual & UX Craft ("Native as Hell — Feels Like iOS, Only Special")
- **Minimalist & icon-first:** Lead with SF Symbols, typographic hierarchy, tint, and motion. Cut walls of prose, onboarding carousels, marketing copy, and redundant banners—if an icon + metric communicates it, delete the prose.
- **Full Liquid Glass (iOS 26/27):**
  - Wrap sibling glass controls in `GlassEffectContainer(spacing:)` so surfaces morph cleanly and share sampling.
  - Apply `.glassEffect(_:in:)` (`Glass.regular`, `.clear`, `.identity`, `.tint(_:)`, `.interactive()`) to chrome, floating bars, and hero controls—never stack glass onto every scrolling list cell.
  - Morph stateful chrome with `@Namespace` + `.glassEffectID(_:in:)`, `.glassEffectUnion(id:namespace:)`, and `.glassEffectTransition(_:)`.
  - Use `.buttonStyle(.glass)` and `.buttonStyle(.glassProminent)` for native tactile chrome.
  - **SDK-truth invariant:** Never guess iOS 26/27 signatures—verify against the installed SDK `.swiftinterface` first:
    ```bash
    SDK=$(xcrun --sdk iphoneos --show-sdk-path)
    rg -n "GlassEffectContainer|func glassEffect\(|glassProminent" \
      "$SDK"/System/Library/Frameworks/SwiftUI*.framework/Modules/*.swiftmodule/*.swiftinterface
    ```
- **Motion, haptics & appearances:** Use fluid springs (`.spring(duration:bounce:)`, `.snappy`, `.bouncy`), `.symbolEffect(...)`, `.contentTransition(.numericText())` on live metrics, and `.sensoryFeedback(...)` on real state transitions. Polish **Dark** and **Light** modes with semantic colors, vibrancy, and Dynamic Type.

## 4. Native Apple Surfaces (Ship Every Surface That Fits)
- **Dynamic Island & Live Activities (`ActivityKit`):** Surface live progress/hardware sessions on Lock Screen and Compact/Minimal/Expanded Island; end cleanly via `Activity.end(..., dismissalPolicy:)`.
- **Apple Watch:** Send scannable local `UNNotification` payloads (concise metric + action buttons + haptic—zero prose walls). Add a `watchOS` companion and `WidgetKit` Watch complications / Smart Stack widgets when wrist glanceability or quick control adds value.
- **Widgets & Control Center (`WidgetKit`):** Ship Home/Lock Screen accessories (`.accessoryCircular`, `.accessoryRectangular`, `.accessoryInline`) and `ControlWidget` toggles/triggers for Control Center and the Action Button.
- **App Intents (`AppIntents`):** Expose core actions to Siri, Spotlight, Control Center, Action Button, and Shortcuts (`openAppWhenRun = false` for silent background actions; see [apple-shortcuts](../apple-shortcuts/SKILL.md) for `.shortcut` plist composition).

## 5. Black-Magic Speed & Zero Battery Hit
- **Event-driven OS handoffs—never poll:** Ban background timers, busy loops, continuous background BLE scans, and unnecessary wake-locks. Hand waiting to OS daemons so the app stays suspended/terminated at **0% CPU** between events.
- **CoreBluetooth restoration:** Declare `UIBackgroundModes: [bluetooth-central]`, pass `CBCentralManagerOptionRestoreIdentifierKey`, persist the paired peripheral `UUID`, and keep a pending `centralManager.connect(peripheral)` inside `bluetoothd` (no timeout; wakes app on reconnect, runs handshake, re-arms `connect()`, returns to 0%). Platform boundaries: force-swiping the app in App Switcher cancels restoration; one launch after reboot re-arms `connect()`.
- **Locked-screen HealthKit writes:** HealthKit encrypts under `NSFileProtectionComplete` (~10s after lock), so `HKQuery` reads fail with `Code=6` (`errorDatabaseInaccessible`). **Never query `HKHealthStore` before writing during a locked/background wake**—deduplicate via a local ring buffer (`UserDefaults` / App Group file with `completeUntilFirstUserAuthentication`) and call write-only `HKHealthStore.save(...)`, which commits through Apple's encrypted journal on unlock.
- **Instant launch & 120 Hz pacing:** Keep `App.init` and first-frame work under `<16 ms` on `MainActor`, push HealthKit joins/parsing/analytics off-main (`Task.detached`), scope `@Observable` state tightly (`archiveVersion` instead of deep array equality), and enforce SwiftUI/Charts hygiene: never attach root `.animation(...)` above a Swift `Chart`, draw mini sparklines via `.equatable()` pure `Canvas` + `Path` (`.accessibilityHidden(true)`) instead of mini Swift `Chart` views, and use `RadialGradient` instead of `radius: 95+` Gaussian blurs behind Liquid Glass.

## 6. Rapid Wi-Fi Beta → TestFlight → App Store Workflow
- **Declarative project & clean signing:** Author `project.yml` (consuming `Config/Base.xcconfig`) and regenerate with `xcodegen generate` (never hand-edit `.xcodeproj/project.pbxproj`). Use automatic signing (`CODE_SIGN_STYLE: Automatic`) via an Apple Developer account.
- **Zero signing/device PII in Git:** Never commit Team IDs (`DEVELOPMENT_TEAM`), personal bundle prefixes, signing emails/identities, device UDIDs, `.mobileprovision`, `.p12`, `.p8`, or `LocalSigning.xcconfig`. Keep `Config/LocalSigning.xcconfig` gitignored (or pass `DEVELOPMENT_TEAM="${APPLE_TEAM_ID}"` via CLI) and discover the paired iPhone dynamically.
- **Single canonical Bundle ID — zero duplicate installs (all apps):** Every iOS app keeps **one** canonical `CFBundleIdentifier` across Wi-Fi `devicectl`, TestFlight, and App Store so every reinstall upgrades the same app in place (preserving data containers, HealthKit/BLE state, widgets, and icon slot). Never install side-by-side `.dev` or fallback (`com.example.*`) copies onto a physical iPhone:
  - Always place `#include? "LocalSigning.xcconfig"` **last** in `Base.xcconfig` (after default `*_BUNDLE_ID_PREFIX`).
  - Because `LocalSigning.xcconfig` is gitignored, linked git worktrees don't have it—resolve it from `git rev-parse --path-format=absolute --git-common-dir` (`../Config/LocalSigning.xcconfig`) and pass `-xcconfig "$LOCAL_SIGNING"` to `xcodebuild`.
  - Before `devicectl device install app`, read `CFBundleIdentifier` + `CFBundleDisplayName` directly from the built `.app/Info.plist`, refuse fallback prefixes (`com.example.*` / `*.dev.*`), and inspect `xcrun devicectl device info apps --device "$DEV" --json-output ...`—fail closed if another bundle ID with the same display name is installed (require explicit `--replace-duplicate` to uninstall a stale developer-built copy first; never auto-uninstall App Store apps).
- **Headless macOS / iOS signing & Wi-Fi deploy:**
  - **Run inside an unlocked macOS GUI session (not raw headless SSH):** A GUI-session daemon/agent can unlock `Apple Development` in `login.keychain-db`, whereas non-GUI SSH fails `codesign` with `errSecInternalComponent`.
  - **Scoped headless secret-manager provisioning:** Keep any read-only secret-manager service-account token strictly on the macOS build host at a `chmod 600` path scoped to a dedicated signing vault (never store on Linux or export in shell rc files). Scope the env var strictly to the secret-fetch command and wipe temporary `.p8` files on exit.
  - **One-time Apple API exception:** App Store Connect API `.p8` keys auto-provision profiles and capabilities headlessly except linking an App Group (`group.*`) or iCloud container (`iCloud.*`) to a Bundle ID—check new containers once in Apple Developer Portal → Identifiers (or signed-in Xcode); every subsequent deploy stays 100% headless.
  - **Stage 1 — Rapid Wi-Fi Beta (default iteration loop on Developer Mode iPhone):**
    ```bash
    xcodegen generate
    xcodebuild -scheme "$SCHEME" -configuration Debug \
      -destination 'generic/platform=iOS' -derivedDataPath .build/ios \
      -allowProvisioningUpdates ${LOCAL_SIGNING:+-xcconfig "$LOCAL_SIGNING"} build
    BUNDLE_ID=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" ".build/ios/Build/Products/Debug-iphoneos/${SCHEME}.app/Info.plist")
    DEV=$(xcrun devicectl list devices \
      --filter "properties.hardware.reality == 'physical' AND properties.hardware.deviceType == 'iPhone'" \
      --columns "CoreDevice ID" --hide-default-columns --hide-headers | head -n1 | xargs)
    # Check `xcrun devicectl device info apps --device "$DEV" --json-output ...` for duplicate display names first.
    xcrun devicectl device install app --device "$DEV" ".build/ios/Build/Products/Debug-iphoneos/${SCHEME}.app"
    xcrun devicectl device process launch --device "$DEV" --terminate-existing "$BUNDLE_ID" # add --console for live logs
    ```
- **Stage 2 — TestFlight (when stable):** Bump `CFBundleVersion`, `xcodebuild archive` (`Release`), upload to App Store Connect, and soak across days to verify Release performance, background wakes, notifications/Watch, Widgets, and Battery Settings footprint.
- **Stage 3 — App Store Release (explicit go/no-go):** Only after TestFlight soak and explicit user approval—finalize "Data Not Collected" disclosures, assets, and App Review metadata.

## 7. Pre-Ship Verification Gate
1. **SDK & build truth:** Verified iOS 26/27 signatures in installed `.swiftinterface`; clean `xcodegen generate` + `xcodebuild` (and `swift test` across touched `packages/`).
2. **Real-device Wi-Fi proof:** Installed and launched via `devicectl` on a physical iPhone (Simulator never proves BLE restoration, locked HealthKit writes, haptics, Dynamic Island, Watch handoff, or real Liquid Glass pacing).
3. **Visual & privacy audit:** Verified Dark + Light modes (icon-first, zero prose clutter), zero network/telemetry on local-only builds, and zero Team IDs, personal bundle prefixes, signing identities, certs/profiles, or UDIDs in tracked files.

## 8. Verified Apple Platform Landmines
- **SwiftData + `CloudDocuments` entitlement (`NSCocoaErrorDomain Code=134060`):** Adding `com.apple.developer.icloud-services: [CloudDocuments]` causes SwiftData's default `ModelConfiguration` to attempt automatic CloudKit mirroring; pass `cloudKitDatabase: .none` explicitly whenever SwiftData stays local alongside iCloud Documents.
- **ASC API container-binding boundary:** Headless `xcodebuild -allowProvisioningUpdates -authenticationKeyPath ...` refreshes profiles and HealthKit capabilities, but Apple's App Store Connect API has no endpoint to create or bind **App Groups** (`group.*`) or **iCloud Containers** (`iCloud.*`) — bind them once per new App ID in Xcode GUI (Apple ID) or `developer.apple.com`, after which headless ASC deploys work indefinitely.
- **Apple Silicon AMFI `exit=137` on binary installs:** Never overwrite a running/cached macOS arm64 binary in place with `cp -f` (triggers `SIGKILL` code-signature invalidation); always install via temp-file atomic rename (`cp bin dst.new && mv -f dst.new dst` or `install`).
- **CLI `xcrun xctrace` Simulator teardown hang:** `xcrun xctrace record --attach` against iOS Simulator can hang past `--time-limit` on disconnect; never `wait` unbounded on `xctrace` in scripts—always bound it with a hard watchdog timeout and clean up `.trace` bundles.
- **`AVAudioEngine` + iPhone Pro VPIO (`setVoiceProcessingEnabled(true)`) silent mic drop & earpiece routing:** On iPhone Pro hardware, enabling VPIO exposes multi-channel (2–9 ch) 48 kHz Float32 on `inputNode.outputFormat(forBus: 0)` where `AVAudioConverter(..., 16kHz Int16)` can return `nil` or stall on `.noDataNow`, and `.voiceChat` can route quietly to the earpiece. Connect `playerNode` → `mainMixerNode` *before* enabling VPIO, use `installTap(..., format: nil)` with a pure-Swift mono resampler on `floatChannelData[0]` (testing 48k/44.1k/24k/16k/8k), and call `overrideOutputAudioPort(.speaker)` whenever no external headset is connected.
- **iOS 26/27 `List`-row `Label` buttons & `ToolbarItem` double-chrome:** Placing a raw `Label("...", systemImage:)` inside a `Button` in a `List` row stretches/clips under `List`'s row label style (use explicit `HStack` or move top-level destinations into a root floating Liquid Glass `TabView`); and `ToolbarItem` on iOS 26+ already wraps content in a Liquid Glass capsule—omit inner `.background`/`.strokeBorder` under `if #available(iOS 26.0, *)` to avoid box-inside-pill double chrome.
