# Drydock

[deploy-wifi.sh](deploy-wifi.sh) generates the Xcode project, builds the selected scheme, installs it over Wi-Fi and launches it on a paired Developer Mode iPhone.

## Install Ballast

1. Use a Mac with Xcode, the iOS and watchOS SDKs, XcodeGen and Python 3. Run the commands below from the repository root.
2. For a first install, copy [the signing template](../../Config/LocalSigning.xcconfig.example) to `Config/LocalSigning.xcconfig` and set your development team and bundle prefix there. Linked worktrees can use the primary worktree’s file.
3. For an upgrade, keep the existing signing team, bundle prefix, [iCloud container and nutrition App Group](../../apps/ballast/Ballast.entitlements). Ensure the signing profiles cover the app, Watch companion and widget.

```sh
./infra/drydock/deploy-wifi.sh apps/ballast Ballast --release
```

`--release` uses an optimized build signed for development. Omit it for Debug. Drydock reads the bundle ID from the built app. It rejects fallback IDs and conflicting app names by default. If it reports a conflict, check the signing configuration before proceeding.

## External AI access

- **External agents (default)** — Use [Ballast MCP](../../tools/ballast-mcp/README.md) from a client you control (stdio or Tailscale Streamable HTTP). No ChatGPT app registration or Apple cloud model entitlement is required. In-app ChatGPT sign-in is hidden in the UI; optional build-time `BALLAST_CHATGPT_CLIENT_ID` / `BALLAST_CHATGPT_CALLBACK` keys remain documented in [Info.plist](../../apps/ballast/Resources/Info.plist).

## Verify the upgrade

Keep existing apps installed and stop using their widgets or Shortcuts during the transition. Follow the [migration steps](../../apps/ballast/README.md#moving-to-ballast).

- Open Ballast and check your program, recent sets and Health access. **Settings → Advanced & Diagnostics** shows whether the app found its private iCloud container.
- Select **Nutrition → Points**. Check a known meal, targets and reminders before resuming food logging. If the log is empty or unavailable, keep the old app and verify the App Group and signing prefix.
- Resolve held readings and disconnect the scale in the previous app. Pair it in Ballast, restore your settings and check that one new weigh-in produces one Health entry.
- Check selected Watch features and replace any previous food widget with the Ballast widget. Test one entry and confirm it appears once.

## Optional provisioning

For App Store Connect provisioning, set `ASC_OP_VAULT` and `ASC_OP_ITEM` for a 1Password item with a `.p8` attachment and `issuer-id` field. For headless runs (SSH or background agents), place a read-only 1Password Service Account token scoped to that vault at `~/.config/drydock/op-service-account-token` (`chmod 600`, overridable via `ASC_OP_TOKEN_FILE` or `OP_SERVICE_ACCOUNT_TOKEN`). Alternatively set `ASC_KEY_PATH`, `ASC_KEY_ID` and `ASC_ISSUER_ID`. Use the environment or ignored local signing file. Drydock scopes the token strictly to its `op` calls and removes temporary 1Password files on exit.
