# Ballast for Mac

The wave in the menu bar runs the [MCP server](../../tools/ballast-mcp/README.md), receives local Health updates and shows when the phone last read Health. Requires macOS 26 or later and [Ballast on iPhone](../ballast/README.md).

## Pair

1. Use the same Apple Account, enable iCloud Drive and connect both devices to the same local network. Open Ballast on iPhone, then open **Agent access** and enable **Ballast MCP**.
2. Open Ballast on Mac and choose **Pair iPhone** in the setup window or the wave menu. Allow iCloud Drive and Local Network when macOS asks. If blocked, follow the instructions in the window and choose **Try again**.
3. On iPhone, choose **Pair a Mac**. Confirm **Codes match** only if you see the same code. Invitations last ten minutes. When the Mac shows **iPhone paired**, add or edit a named agent on iPhone. If the first transfer needs another attempt, tap **Sync now**.
4. Click **Agent access → Connect an agent** on Mac. Choose a client and its matching grant. Codex and Antigravity use their installed CLIs. For T3 Code, paste **Copy setup** into the agent. Restart the client to refresh its tools.

A locked or unreachable iPhone can delay an update. The Mac can answer from an encrypted snapshot for up to seven days. A refresh request leaves the last successful time intact. Pause blocks agent access locally. Quit stops the service. Copies in Applications enable Open at login once paired so MCP survives restarts; turn it off anytime in Settings or approve in System Settings → Login Items if blocked.

## After a run

On iPhone choose **Settings → Workout notifications → Add read-only agent**. On Mac choose **Settings → After a run**, select the installed client and confirm. Ballast can connect an unused client here. It preserves existing connections. You can turn off reviews without removing the grant.

When the phone delivers a new run from the last 24 hours, the agent gets duration and, when available, distance and pace. Reviews can incur model charges. See [privacy and limits](../../SECURITY.md#after-a-run). The review appears in the menu. A custom HTTPS destination remains available on iPhone under **Advanced**.

## Build

With XcodeGen, Xcode and the [shared signing settings](../../Config/Base.xcconfig), build from this directory.

```sh
xcodegen generate
xcodebuild -scheme BallastMac -configuration Release -derivedDataPath "$TMPDIR/BallastMac" build
```

Quit any previous copy, then install the resulting `Build/Products/Release/Ballast.app` in Applications. First launch links the [bundled skill](Resources/AgentSkills/ballast/SKILL.md) into the shared agents and Antigravity skill directories. Existing custom skills and registrations are preserved. Installing instructions grants no permissions.
