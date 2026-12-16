# Drydock

[deploy-wifi.sh](deploy-wifi.sh) generates the selected Xcode project, builds an iPhone app and installs it in place over Wi-Fi. It checks the bundle ID and refuses conflicting app names by default.

Use Xcode, XcodeGen and Python 3 on a Mac with a paired Developer Mode iPhone. Copy the [signing template](../../Config/LocalSigning.xcconfig.example) to the ignored local signing file. Keep the existing team and bundle prefix for upgrades.

## Upgrade the combined app

Do not uninstall Ballast or reset a store. Pause food logging and scale use during the handoff. Confirm the provisioning profiles include the original nutrition App Group for Gram, GramWidget and Ballast, the private iCloud container for Ballast, and the dedicated Keychain group for Ballast and Tare.

```sh
./infra/drydock/deploy-wifi.sh apps/gram Gram --release
./infra/drydock/deploy-wifi.sh apps/ballast Ballast --release
./infra/drydock/deploy-wifi.sh apps/tare Tare --release
```

Open Ballast before Tare. If the phone was locked, unlock it and reopen both. Install [Ballast for Mac](../../apps/ballast-mac/README.md), pair the phone and refresh the client tool list.

## Verify the upgrade

- [Gram](../../apps/gram/README.md) opens the existing log. Check history, targets, reminders and permissions. Replace old widgets and meal Shortcuts. A day previously exported by Ballast stays protected from duplicate writes.
- [Ballast](../../apps/ballast/README.md) retains its private container and compatible named agent grants. Verify a Health read, a scheduled workout in Workout on Apple Watch and a subsequent completion in Health.
- [Tare](../../apps/tare/README.md) restores settings and merges pending reviews. Check Bluetooth and Health permissions. Pair again if the scale is unavailable and verify one measurement creates one Health record.

## Provisioning

Use the same signing configuration for all three apps. The optional App Store Connect variables and local 1Password support are described in [the signing template](../../Config/LocalSigning.xcconfig.example). Never commit signing files or credentials. The release flag builds an optimized development-signed app and does not publish it.
