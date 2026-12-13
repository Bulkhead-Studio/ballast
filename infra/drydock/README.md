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

The default build uses OpenAI’s [open-source ChatGPT sign-in flow](https://developers.openai.com/siwc/token-sharing-open-source/sign-in) with no bundled credentials. To use a pre-registered commercial OAuth client instead, set `BALLAST_CHATGPT_CLIENT_ID` and `BALLAST_CHATGPT_CALLBACK` (escaping `//` as `/$()/` in `.xcconfig`) for [Ballast’s plist](../../apps/ballast/Resources/Info.plist).

## Optional model access

- **ChatGPT** — Works out of the box via OpenAI’s open-source plan-usage registration (`dynamic_agent_client` + local `127.0.0.1` loopback callback). For a pre-registered Universal Link build per [OpenAI’s native mobile guide](https://developers.openai.com/siwc/native-mobile), set both plist inputs above, add `applinks:` and `webcredentials:` for the host to Associated Domains, and serve the matching Apple App Site Association file. Keep client secrets out of the app.
- **Apple Private Cloud Compute** — Request [Apple’s managed entitlement](https://developer.apple.com/private-cloud-compute/) if eligible. Sign an approved build with `com.apple.developer.private-cloud-compute`. The framework controls model availability. Ballast has no model tier selector for this provider.
- **External agents** — Use [Ballast MCP](../../tools/ballast-mcp/README.md) from a client you control. No ChatGPT app registration or Apple cloud model entitlement is required for this path.

## Verify the upgrade

Keep existing apps installed and stop using their widgets or Shortcuts during the transition. Follow the [migration steps](../../apps/ballast/README.md#moving-to-ballast).

- Open Ballast and check your programme, recent sets and Health access. **Settings → Automations and diagnostics** shows whether the app found its private iCloud container.
- Select **Nutrition → Points**. Check a known meal, targets and reminders before resuming food logging. If the log is empty or unavailable, keep the old app and verify the App Group and signing prefix.
- Resolve held readings and disconnect the scale in the previous app. Pair it in Ballast, restore your settings and check that one new weigh-in produces one Health entry.
- Check selected Watch features and replace any previous food widget with the Ballast widget. Test one entry and confirm it appears once.

## Optional provisioning

For App Store Connect provisioning, set `ASC_OP_VAULT` and `ASC_OP_ITEM` for a 1Password item with a `.p8` attachment and `issuer-id` field. For headless runs (SSH or background agents), place a read-only 1Password Service Account token scoped to that vault at `~/.config/drydock/op-service-account-token` (`chmod 600`, overridable via `ASC_OP_TOKEN_FILE` or `OP_SERVICE_ACCOUNT_TOKEN`). Alternatively set `ASC_KEY_PATH`, `ASC_KEY_ID` and `ASC_ISSUER_ID`. Use the environment or ignored local signing file. Drydock scopes the token strictly to its `op` calls and removes temporary 1Password files on exit.
